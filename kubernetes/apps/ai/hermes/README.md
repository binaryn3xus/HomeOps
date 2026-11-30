# Hermes Obsidian Sync access

The `obsidian-sync` sidecar downloads one remote Obsidian Sync vault using the
official Obsidian Headless CLI, packaged by
[Belphemur/obsidian-headless-sync-docker](https://github.com/Belphemur/obsidian-headless-sync-docker).
The image is pinned by version and multi-architecture digest. Its root/s6
entrypoint is bypassed; both the directory initializer and sync client run as the
existing Hermes UID/GID `10000:10000`.

## Storage and access

- Dedicated 10 GiB `ceph-block` PVC: `hermes-obsidian`.
- `vault/`: writable at `/vault` in the sync sidecar, **read-only** at
  `/notes/obsidian` in Hermes. `OBSIDIAN_VAULT_PATH` points there.
- `home/`: mounted only in the sync sidecar, at `/config`; stores authentication,
  sync state, and the opt-in marker. It is not mounted into the Hermes container.
- Sync mode is forced to **pull-only** before every sync process starts. If that
  configuration command fails, the container exits without starting sync.
- Markdown, images, and PDFs are synced. Desktop settings, plugins, audio, video,
  and other attachment types are not requested.
- No ingress, public endpoint, account password, or token in Git is needed.
- Pod-wide service account token automount is disabled. Only the Hermes
  container mounts an explicitly projected, rotating Kubernetes API token,
  root CA, and namespace at `/var/run/secrets/kubernetes.io/serviceaccount`.
  Neither Obsidian container nor the original setup init container receives
  these credentials; setup installs tools and configures files without API calls.

This is a filesystem guardrail, not a security boundary against Hermes's existing
cluster-admin permissions. Credentials and decrypted notes are sensitive at rest;
restrict PVC/backup access. This PVC is not part of the existing Hermes Kopiur
volume and does not inherit its backup configuration. The prune annotation keeps
it on Flux removal, but **manual PVC deletion can still delete its data**.

## One-time bootstrap after merge and Flux reconciliation

Obsidian Headless is in open beta. **Back up your existing vault first.** An active
Obsidian Sync subscription is required. Do not run desktop Sync and Headless Sync
against this same local vault on this device. Your other devices can keep syncing.

Waiting for bootstrap does not block readiness. However, `obsidian-sync` is a
regular container: a failure/restart loop can mark the **whole pod unready** and
remove Hermes from Service endpoints, even if Hermes itself is healthy. From your own
interactive terminal, run these commands; do not send passwords or MFA codes to
an assistant or put them in command-line arguments:

```sh
# Prompts privately for account email/password and MFA if applicable.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- ob login

# Find the exact name or ID of the existing remote vault.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- ob sync-list-remote

# Replace YOUR_VAULT_NAME with that existing vault's name or ID.
# Prompts for the separate end-to-end encryption password when applicable.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- \
  ob sync-setup --vault 'YOUR_VAULT_NAME' --path /vault --device-name hermes

# Only after login and setup succeed, enable continuous downloading.
kubectl -n ai exec deploy/hermes -c obsidian-sync -- \
  touch /config/.sync-enabled
```

The client persists login and vault setup on the PVC; restarts do not require
entering credentials again. No Azure Key Vault entries are required for this
interactive-authentication design. Do not use the image's `get-token` helper: it
prints the token, which is unnecessary here.

## Verify after bootstrap

```sh
kubectl -n ai logs deploy/hermes -c obsidian-sync --tail=100
kubectl -n ai exec deploy/hermes -c obsidian-sync -- \
  ob sync-status --path /vault
kubectl -n ai exec deploy/hermes -c hermes -- \
  printenv OBSIDIAN_VAULT_PATH
```

Confirm status reports `pull-only`, logs show successful syncing, and a known
remote note appears at `/notes/obsidian` in Hermes. Pod readiness alone does not
prove authentication or initial sync has completed. New Hermes processes inherit
the environment variable after rollout; reconnect existing terminal sessions if
needed.

### Post-merge acceptance checks

After reconciliation and bootstrap, verify against the real containers/PVC:

- Confirm both Obsidian containers run as UID/GID `10000:10000`; check ownership
  of `/vault`, `/config`, and newly downloaded notes (for example with `id` and
  `stat -c '%u:%g %n'`). Confirm `/config` is private (mode `700`).
- In Hermes, attempt `touch /notes/obsidian/.read-only-check` and require a
  read-only-filesystem rejection, not merely a permissions error. Confirm the
  file was not created; confirm a known downloaded note remains readable.
- Confirm only Hermes has readable `token`, `ca.crt`, and `namespace` files at
  `/var/run/secrets/kubernetes.io/serviceaccount`; the sync sidecar must not.
  Inspect the pod's mounts for both init containers as well. Verify a harmless
  Kubernetes API read from Hermes still succeeds without printing the token.
- After a successful sync, restart the pod with `kubectl -n ai rollout restart
  deploy/hermes` and wait for `kubectl -n ai rollout status deploy/hermes`.
  This briefly interrupts Hermes. Require sync to resume without login/setup,
  status to remain `pull-only`, and the known note to remain readable. Confirm
  the PVC retained login state, vault configuration, and `.sync-enabled`.

These are post-merge checks, not claims established by the offline tests.

## Pause, reauthenticate, and recover

Removing the marker affects the next sidecar start, not an already-running sync
process. To pause safely, remove it and restart the pod (briefly interrupts Hermes):

```sh
kubectl -n ai exec deploy/hermes -c obsidian-sync -- \
  rm -f /config/.sync-enabled
kubectl -n ai rollout restart deploy/hermes
kubectl -n ai rollout status deploy/hermes
```

Then repeat interactive login/setup as needed, and recreate the marker only after
success. Do not switch to a different remote vault using the existing downloaded
files: use a fresh vault/state directory or an explicitly planned migration.

For errors, inspect sidecar logs without dumping credential files. Kubernetes
restarts a failed sync client; configuration errors must be corrected before it
can sync. Monitor usage of the **entire 10 GiB PVC**, including `vault/`, `home/`,
sync metadata, and the client's `sync.log`, not just downloaded note sizes.
No client log rotation is configured here; arrange log retention/rotation or
manual cleanup as needed, and expand the PVC before total usage exhausts it.

## Offline validation

```sh
kustomize build kubernetes/apps/ai/hermes/app
python3 -m unittest discover -s kubernetes/apps/ai/hermes/tests -v
sh -n kubernetes/apps/ai/hermes/app/obsidian-sync.sh
```

The tests use an explicit CLI test double to verify the bootstrap gate, argument
boundaries, configuration-before-sync ordering, fail-closed behavior, exit codes,
SIGTERM handling, and enabling an already-waiting process. They do not prove a
live account login, image runtime compatibility, or end-to-end vault sync; those
require the post-merge bootstrap and verification above.

References: [Obsidian Headless](https://obsidian.md/help/headless),
[Headless Sync](https://obsidian.md/help/sync/headless).