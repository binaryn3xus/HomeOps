#!/bin/bash
set -euo pipefail

# --- CONFIGURATION ---
DOTNET_VERSION="10.0"
HERMES_DATA="/opt/data"
DOTNET_ROOT="$HERMES_DATA/dotnet"
TOOLS_TOML="/tmp/tool-versions/tools.toml"
DOWNLOAD_DIR="$(mktemp -d)"

cleanup() {
    rm -rf "$DOWNLOAD_DIR"
}
trap cleanup EXIT

echo "🌿 Hermes Clean Setup Starting..."

# The version manifest is intentionally independent from this script. Renovate
# can update it without restarting Hermes; the changed tools install on the
# next deliberate Deployment rollout. Parse it once to keep setup simple and
# fail before downloading anything if the manifest is malformed.
declare -A TOOL_VERSIONS=()
while IFS='=' read -r tool_name tool_version_value; do
    TOOL_VERSIONS["$tool_name"]="$tool_version_value"
done < <(/opt/hermes/.venv/bin/python - "$TOOLS_TOML" <<'PY'
import sys
import tomllib

manifest = sys.argv[1]
with open(manifest, "rb") as handle:
    tools = tomllib.load(handle).get("tools", {})
if not isinstance(tools, dict) or not tools:
    raise SystemExit(f"Missing [tools] table in {manifest}")
for name, version in tools.items():
    if not isinstance(name, str) or not name.replace("_", "").isalnum() or not isinstance(version, str) or not version:
        raise SystemExit(f"Invalid tool entry {name!r} in {manifest}")
    print(f"{name}={version}")
PY
)

tool_version() {
    local tool_name="$1"
    if [[ ! -v "TOOL_VERSIONS[$tool_name]" ]]; then
        echo "Missing version for $tool_name in $TOOLS_TOML" >&2
        exit 1
    fi
    printf '%s\n' "${TOOL_VERSIONS[$tool_name]}"
}

case "$(uname -m)" in
    x86_64) ARCH="amd64" ;;
    *) echo "Unsupported Hermes bootstrap architecture: $(uname -m)" >&2; exit 1 ;;
esac

download() {
    local url="$1"
    local destination="$2"
    curl -fsSL --retry 3 --retry-all-errors -o "$destination" "$url"
}

install_binary() {
    local source="$1"
    local destination="$2"
    install -m 0755 "$source" "$destination"
}

# 1. Ensure directories exist
# Hermes owns config.yaml, SOUL.md, active_profile, skills/ and memories/ on the PVC
# (backed up by Kopiur); this script only provides infrastructure plumbing.
mkdir -p "$DOTNET_ROOT"
mkdir -p "$HERMES_DATA/bin"

# Git uses GIT_ASKPASS for HTTPS credentials. The helper reads the token only
# at invocation time, so credentials are not written to git config, remotes,
# or the persistent volume.
install -m 0700 /tmp/scripts/git-askpass.sh "$HERMES_DATA/bin/git-askpass"
install -m 0755 /tmp/scripts/unifi-get.py "$HERMES_DATA/bin/unifi-get"
# The init container runs as root while Hermes runs with HOME=/opt/data. Write
# directly to the persistent home so both environments share this behavior.
git config --file "$HERMES_DATA/.gitconfig" credential.helper ""
git config --file "$HERMES_DATA/.gitconfig" credential.useHttpPath true

# 2. One-time cleanup of legacy GitOps-managed artifacts on the existing PVC
# Profiles used to symlink to the shared config.yaml; turn them into independent real files.
if [ -d "$HERMES_DATA/profiles" ]; then
    find "$HERMES_DATA/profiles" -mindepth 1 -maxdepth 1 -type d | while read -r profile_dir; do
        if [ -L "$profile_dir/config.yaml" ]; then
            echo "🔓 Detaching symlinked config.yaml for $(basename "$profile_dir")..."
            cp -L "$profile_dir/config.yaml" "$profile_dir/config.yaml.tmp"
            mv "$profile_dir/config.yaml.tmp" "$profile_dir/config.yaml"
        fi
    done
fi
# Remove the stale GitOps skills copy once. Keeping a marker prevents a later
# app-managed directory with the same name from being deleted on every rollout.
LEGACY_CLEANUP_MARKER="$HERMES_DATA/.gitops-artifacts-cleaned-v1"
if [ ! -e "$LEGACY_CLEANUP_MARKER" ]; then
    rm -rf "$HERMES_DATA/git-skills"
    touch "$LEGACY_CLEANUP_MARKER"
fi

# One-time migration for PVC state created before Hermes ran unprivileged. New
# bootstrap files are ownership-normalized explicitly below instead of walking
# all app-managed state on every rollout.
OWNERSHIP_MIGRATION_MARKER="$HERMES_DATA/.ownership-normalized-v1"
if [ ! -e "$OWNERSHIP_MIGRATION_MARKER" ]; then
    echo "🔒 Running one-time PVC ownership migration..."
    chown -R 10000:10000 "$HERMES_DATA"
    touch "$OWNERSHIP_MIGRATION_MARKER"
    chown 10000:10000 "$OWNERSHIP_MIGRATION_MARKER"
fi

# 3. .NET SDK Installation (Persistent)
if [ ! -x "$DOTNET_ROOT/dotnet" ]; then
    echo "🚀 Installing .NET SDK..."
    curl -sSL https://dot.net/v1/dotnet-install.sh | bash /dev/stdin \
        --install-dir "$DOTNET_ROOT" \
        --channel "$DOTNET_VERSION" || \
    curl -sSL https://dot.net/v1/dotnet-install.sh | bash /dev/stdin \
        --install-dir "$DOTNET_ROOT" \
        --channel STS
fi

# 3b. SRE & Development Tooling (kubectl, talosctl, gh, tirith, flux, kustomize, helm, jq, yq, kubeconform, stern)
BIN_DIR="$HERMES_DATA/bin"
mkdir -p "$BIN_DIR"

KUBECTL_VERSION="$(tool_version kubectl)"
if [ ! -x "$BIN_DIR/kubectl" ] || [ ! -f "$BIN_DIR/.version-kubectl-$KUBECTL_VERSION" ]; then
    echo "📦 Installing kubectl ($KUBECTL_VERSION)..."
    download "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" "$DOWNLOAD_DIR/kubectl"
    install_binary "$DOWNLOAD_DIR/kubectl" "$BIN_DIR/kubectl"
    rm -f "$BIN_DIR"/.version-kubectl-*
    touch "$BIN_DIR/.version-kubectl-$KUBECTL_VERSION"
fi

TALOSCTL_VERSION="$(tool_version talosctl)"
if [ ! -x "$BIN_DIR/talosctl" ] || [ ! -f "$BIN_DIR/.version-talosctl-$TALOSCTL_VERSION" ]; then
    echo "📦 Installing talosctl ($TALOSCTL_VERSION)..."
    download "https://github.com/siderolabs/talos/releases/download/${TALOSCTL_VERSION}/talosctl-linux-${ARCH}" "$DOWNLOAD_DIR/talosctl"
    install_binary "$DOWNLOAD_DIR/talosctl" "$BIN_DIR/talosctl"
    rm -f "$BIN_DIR"/.version-talosctl-*
    touch "$BIN_DIR/.version-talosctl-$TALOSCTL_VERSION"
fi

GH_VERSION="$(tool_version gh)"
# Migrate existing standalone gh binary in-place without an extra network fetch
if [ ! -x "$BIN_DIR/gh.bin" ] && [ -x "$BIN_DIR/gh" ] && [ -f "$BIN_DIR/.version-gh-$GH_VERSION" ]; then
    if [ "$(head -c 2 "$BIN_DIR/gh" 2>/dev/null || true)" != "#!" ]; then
        mv "$BIN_DIR/gh" "$BIN_DIR/gh.bin"
    fi
fi
if [ ! -x "$BIN_DIR/gh.bin" ] || [ ! -f "$BIN_DIR/.version-gh-$GH_VERSION" ]; then
    echo "📦 Installing GitHub CLI ($GH_VERSION)..."
    GH_ARCHIVE="$DOWNLOAD_DIR/gh.tar.gz"
    download "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${ARCH}.tar.gz" "$GH_ARCHIVE"
    tar -xzf "$GH_ARCHIVE" -C "$DOWNLOAD_DIR"
    install_binary "$DOWNLOAD_DIR/gh_${GH_VERSION}_linux_${ARCH}/bin/gh" "$BIN_DIR/gh.bin"
    rm -f "$BIN_DIR"/.version-gh-*
    touch "$BIN_DIR/.version-gh-$GH_VERSION"
fi

# Hermes blocks GH_TOKEN/GITHUB_TOKEN from env_passthrough (GHSA-rhgp-j443-p4rf).
# Bridge the allowlisted HOMEOPS_GITHUB_TOKEN into gh at invocation time.
cat > "$BIN_DIR/gh" <<'EOF'
#!/bin/sh
if [ -z "${GH_TOKEN:-}" ] && [ -z "${GITHUB_TOKEN:-}" ] && [ -n "${HOMEOPS_GITHUB_TOKEN:-}" ]; then
    export GH_TOKEN="$HOMEOPS_GITHUB_TOKEN"
fi
exec /opt/data/bin/gh.bin "$@"
EOF
chmod 0755 "$BIN_DIR/gh"

TIRITH_VERSION="$(tool_version tirith)"
if [ ! -x "$BIN_DIR/tirith" ] || [ ! -f "$BIN_DIR/.version-tirith-$TIRITH_VERSION" ]; then
    echo "📦 Installing tirith ($TIRITH_VERSION)..."
    TIRITH_ARCHIVE="$DOWNLOAD_DIR/tirith.tar.gz"
    download "https://github.com/sheeki03/tirith/releases/download/${TIRITH_VERSION}/tirith-x86_64-unknown-linux-gnu.tar.gz" "$TIRITH_ARCHIVE"
    tar -xzf "$TIRITH_ARCHIVE" -C "$DOWNLOAD_DIR" tirith
    install_binary "$DOWNLOAD_DIR/tirith" "$BIN_DIR/tirith"
    rm -f "$BIN_DIR"/.version-tirith-*
    touch "$BIN_DIR/.version-tirith-$TIRITH_VERSION"
fi

FLUX_VERSION="$(tool_version flux)"
if [ ! -x "$BIN_DIR/flux" ] || [ ! -f "$BIN_DIR/.version-flux-$FLUX_VERSION" ]; then
    echo "📦 Installing flux ($FLUX_VERSION)..."
    FLUX_ARCHIVE="$DOWNLOAD_DIR/flux.tar.gz"
    download "https://github.com/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_linux_${ARCH}.tar.gz" "$FLUX_ARCHIVE"
    tar -xzf "$FLUX_ARCHIVE" -C "$DOWNLOAD_DIR" flux
    install_binary "$DOWNLOAD_DIR/flux" "$BIN_DIR/flux"
    rm -f "$BIN_DIR"/.version-flux-*
    touch "$BIN_DIR/.version-flux-$FLUX_VERSION"
fi

KUSTOMIZE_VERSION="$(tool_version kustomize)"
if [ ! -x "$BIN_DIR/kustomize" ] || [ ! -f "$BIN_DIR/.version-kustomize-$KUSTOMIZE_VERSION" ]; then
    echo "📦 Installing kustomize ($KUSTOMIZE_VERSION)..."
    KUSTOMIZE_ARCHIVE="$DOWNLOAD_DIR/kustomize.tar.gz"
    download "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${KUSTOMIZE_VERSION}/kustomize_${KUSTOMIZE_VERSION}_linux_${ARCH}.tar.gz" "$KUSTOMIZE_ARCHIVE"
    tar -xzf "$KUSTOMIZE_ARCHIVE" -C "$DOWNLOAD_DIR" kustomize
    install_binary "$DOWNLOAD_DIR/kustomize" "$BIN_DIR/kustomize"
    rm -f "$BIN_DIR"/.version-kustomize-*
    touch "$BIN_DIR/.version-kustomize-$KUSTOMIZE_VERSION"
fi

HELM_VERSION="$(tool_version helm)"
if [ ! -x "$BIN_DIR/helm" ] || [ ! -f "$BIN_DIR/.version-helm-$HELM_VERSION" ]; then
    echo "📦 Installing helm ($HELM_VERSION)..."
    HELM_ARCHIVE="$DOWNLOAD_DIR/helm.tar.gz"
    download "https://get.helm.sh/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz" "$HELM_ARCHIVE"
    tar -xzf "$HELM_ARCHIVE" -C "$DOWNLOAD_DIR"
    install_binary "$DOWNLOAD_DIR/linux-${ARCH}/helm" "$BIN_DIR/helm"
    rm -f "$BIN_DIR"/.version-helm-*
    touch "$BIN_DIR/.version-helm-$HELM_VERSION"
fi

JQ_VERSION="$(tool_version jq)"
if [ ! -x "$BIN_DIR/jq" ] || [ ! -f "$BIN_DIR/.version-jq-$JQ_VERSION" ]; then
    echo "📦 Installing jq ($JQ_VERSION)..."
    download "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-${ARCH}" "$DOWNLOAD_DIR/jq"
    install_binary "$DOWNLOAD_DIR/jq" "$BIN_DIR/jq"
    rm -f "$BIN_DIR"/.version-jq-*
    touch "$BIN_DIR/.version-jq-$JQ_VERSION"
fi

YQ_VERSION="$(tool_version yq)"
if [ ! -x "$BIN_DIR/yq" ] || [ ! -f "$BIN_DIR/.version-yq-$YQ_VERSION" ]; then
    echo "📦 Installing yq ($YQ_VERSION)..."
    download "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${ARCH}" "$DOWNLOAD_DIR/yq"
    install_binary "$DOWNLOAD_DIR/yq" "$BIN_DIR/yq"
    rm -f "$BIN_DIR"/.version-yq-*
    touch "$BIN_DIR/.version-yq-$YQ_VERSION"
fi

KUBECONFORM_VERSION="$(tool_version kubeconform)"
if [ ! -x "$BIN_DIR/kubeconform" ] || [ ! -f "$BIN_DIR/.version-kubeconform-$KUBECONFORM_VERSION" ]; then
    echo "📦 Installing kubeconform ($KUBECONFORM_VERSION)..."
    KUBECONFORM_ARCHIVE="$DOWNLOAD_DIR/kubeconform.tar.gz"
    download "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM_VERSION}/kubeconform-linux-${ARCH}.tar.gz" "$KUBECONFORM_ARCHIVE"
    tar -xzf "$KUBECONFORM_ARCHIVE" -C "$DOWNLOAD_DIR" kubeconform
    install_binary "$DOWNLOAD_DIR/kubeconform" "$BIN_DIR/kubeconform"
    rm -f "$BIN_DIR"/.version-kubeconform-*
    touch "$BIN_DIR/.version-kubeconform-$KUBECONFORM_VERSION"
fi

STERN_VERSION="$(tool_version stern)"
if [ ! -x "$BIN_DIR/stern" ] || [ ! -f "$BIN_DIR/.version-stern-$STERN_VERSION" ]; then
    echo "📦 Installing stern ($STERN_VERSION)..."
    STERN_ARCHIVE="$DOWNLOAD_DIR/stern.tar.gz"
    download "https://github.com/stern/stern/releases/download/v${STERN_VERSION}/stern_${STERN_VERSION}_linux_${ARCH}.tar.gz" "$STERN_ARCHIVE"
    tar -xzf "$STERN_ARCHIVE" -C "$DOWNLOAD_DIR" stern
    install_binary "$DOWNLOAD_DIR/stern" "$BIN_DIR/stern"
    rm -f "$BIN_DIR"/.version-stern-*
    touch "$BIN_DIR/.version-stern-$STERN_VERSION"
fi

# 3c. Talos Configuration Setup
if [ -n "${TALOS_CONFIG:-}" ]; then
    echo "🔑 Configuring Talos credentials..."
    mkdir -p "$HERMES_DATA/.talos"
    echo "$TALOS_CONFIG" > "$HERMES_DATA/.talos/config"
    chmod 600 "$HERMES_DATA/.talos/config"
fi

# 4. Scoped .env Synchronization
echo "🔐 Synchronizing scoped .env files for profile multiplexing and passthrough..."
HERMES_DATA="$HERMES_DATA" /opt/hermes/.venv/bin/python - <<'PY'
import os
import secrets
from pathlib import Path


def quote_env_value(value: str) -> str:
    if value == "":
        return value
    if not ("#" in value or '"' in value or "'" in value or any(c.isspace() for c in value)):
        return value
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def load_env_file(path: Path) -> dict[str, str]:
    result: dict[str, str] = {}
    if not path.exists():
        return result
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        key, sep, val = line.partition("=")
        key = key.strip()
        if not (sep and key):
            continue
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
            inner = val[1:-1]
            if val[0] == '"':
                inner = inner.replace('\\"', '"').replace("\\\\", "\\")
            result[key] = inner
        else:
            if " #" in val:
                val = val.split(" #", 1)[0].rstrip()
            result[key] = val
    return result


hermes_data = Path(os.environ.get("HERMES_DATA", "/opt/data"))
root_env = hermes_data / ".env"

# Shared tool & CLI secrets/settings safe for every multiplexed profile.
# NOTE: Do NOT copy DISCORD_BOT_TOKEN into secondary profiles/*/.env — under
# gateway.multiplex_profiles, presence of DISCORD_BOT_TOKEN in a secondary
# profile's .env auto-enables a duplicate Discord bot adapter and triggers a
# fatal duplicate_credential collision with the default profile's bot.
shared_managed = {
    "HASS_URL": os.environ.get("HASS_URL", ""),
    "HASS_TOKEN": os.environ.get("HASS_TOKEN", ""),
    "PPLS_HOSTNAME": os.environ.get("PPLS_HOSTNAME", ""),
    "PPLS_TOKEN": os.environ.get("PPLS_TOKEN", ""),
    "UNIFI_URL": os.environ.get("UNIFI_URL", ""),
    "UNIFI_API_KEY": os.environ.get("UNIFI_API_KEY", ""),
    "SEARXNG_URL": os.environ.get("SEARXNG_URL", ""),
    "OBSIDIAN_VAULT_PATH": os.environ.get("OBSIDIAN_VAULT_PATH", ""),
    "HOMEOPS_GITHUB_TOKEN": os.environ.get("GH_TOKEN", ""),
    "GITHUB_USERNAME": os.environ.get("GITHUB_USERNAME", "binaryn3xus"),
    "GIT_ASKPASS": f"{hermes_data}/bin/git-askpass",
    "GIT_TERMINAL_PROMPT": "0",
    "TALOSCONFIG": f"{hermes_data}/.talos/config",
    "DOTNET_ROOT": f"{hermes_data}/dotnet",
    "DOTNET_SYSTEM_GLOBALIZATION_INVARIANT": os.environ.get("DOTNET_SYSTEM_GLOBALIZATION_INVARIANT", "1"),
}
shared_managed = {k: v for k, v in shared_managed.items() if v != ""}

targets = [root_env]
profiles_dir = hermes_data / "profiles"
if profiles_dir.is_dir():
    targets.extend(sorted(p / ".env" for p in profiles_dir.iterdir() if p.is_dir()))

discord_token = os.environ.get("DISCORD_BOT_TOKEN", "")

for env_file in targets:
    existing = load_env_file(env_file) if env_file.exists() else {}
    existing.update(shared_managed)
    if env_file == root_env:
        if discord_token:
            existing["DISCORD_BOT_TOKEN"] = discord_token
        if not existing.get("HERMES_DASHBOARD_BASIC_AUTH_SECRET"):
            existing["HERMES_DASHBOARD_BASIC_AUTH_SECRET"] = secrets.token_hex(32)
    else:
        existing.pop("DISCORD_BOT_TOKEN", None)
        existing.pop("HERMES_DASHBOARD_BASIC_AUTH_SECRET", None)
    lines = [f"{k}={quote_env_value(v)}" for k, v in existing.items()]
    tmp = env_file.with_suffix(".env.tmp")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    os.replace(str(tmp), str(env_file))
    os.chmod(str(env_file), 0o600)
    os.chown(str(env_file), 10000, 10000)
PY

# 5. Verify installation
export DOTNET_ROOT="$DOTNET_ROOT"
export PATH="$DOTNET_ROOT:$PATH"
export GIT_ASKPASS="$HERMES_DATA/bin/git-askpass"
export GIT_TERMINAL_PROMPT=0

echo "🧪 Verifying .NET installation..."
if ! "$DOTNET_ROOT/dotnet" --info >/dev/null 2>&1; then
    echo "⚠️ .NET verification failed. Checking for ICU issues..."
    if ! ldconfig -p 2>/dev/null | grep -qi libicu; then
        echo "🔧 ICU not found. Enabling globalization invariant mode for verification..."
        export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
        if "$DOTNET_ROOT/dotnet" --info >/dev/null 2>&1; then
            echo "✅ .NET verified successfully (Invariant Mode)."
        else
            echo "❌ .NET verification failed even in Invariant Mode."
            exit 1
        fi
    else
        echo "❌ .NET verification failed for unknown reasons."
        exit 1
    fi
else
    echo "✅ .NET verified successfully."
fi

# 6. Persist environment for the main container and interactive shells
echo "📝 Persisting environment to $HERMES_DATA/hermes.env and .bashrc..."
cat > "$HERMES_DATA/hermes.env" <<EOF
export DOTNET_ROOT="$DOTNET_ROOT"
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
export PATH="$BIN_DIR:$DOTNET_ROOT:\$PATH"
export GIT_ASKPASS="$HERMES_DATA/bin/git-askpass"
export GIT_TERMINAL_PROMPT=0
export TALOSCONFIG="$HERMES_DATA/.talos/config"
export UNIFI_URL="${UNIFI_URL:-}"
export OBSIDIAN_VAULT_PATH="${OBSIDIAN_VAULT_PATH:-/notes/obsidian}"
EOF

# Also update .bashrc for interactive shells (since HOME=/opt/data)
cat > "$HERMES_DATA/.bashrc" <<EOF
# Hermes Environment
source "$HERMES_DATA/hermes.env"
EOF

# Ensure only bootstrap-managed files are owned by Hermes (uid 10000).
chown -R 10000:10000 "$DOTNET_ROOT" "$BIN_DIR"
if [ -d "$HERMES_DATA/.talos" ]; then
    chown -R 10000:10000 "$HERMES_DATA/.talos"
fi
chown 10000:10000 "$HERMES_DATA/.gitconfig" "$HERMES_DATA/hermes.env" "$HERMES_DATA/.bashrc"

echo "✨ Setup Complete!"
