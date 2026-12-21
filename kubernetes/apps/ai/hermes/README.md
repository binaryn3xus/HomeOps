# Hermes Obsidian Sync Access

The `obsidian-sync` native Kubernetes sidecar (`initContainers` with
`restartPolicy: Always`) keeps one remote Obsidian Sync vault synchronized
bidirectionally using the official Obsidian Headless CLI, packaged by
[Belphemur/obsidian-headless-sync-docker](https://github.com/Belphemur/obsidian-headless-sync-docker).
The image is pinned by version and multi-architecture digest. Its root/s6
entrypoint is bypassed; both the directory initializer and sync sidecar run as
the existing Hermes UID/GID `10000:10000`.

## Storage and Isolation

- Dedicated 10 GiB `ceph-block` PVC: `hermes-obsidian` (`prune: disabled`).
- `vault/`: mounted read-write at `/vault` in `obsidian-sync` and **read-write**
  at `/notes/obsidian` in `hermes`. `OBSIDIAN_VAULT_PATH=/notes/obsidian` is
  exported to the `hermes` container, interactive shells (`hermes.env`), and
  multiplexed profile `.env` files.
- `home/`: mounted **only** in `obsidian-sync` at `/config` (mode `700`); stores
  authentication, sync state, and the `.sync-enabled` bootstrap marker. It is
  never mounted into the `hermes` container.
- Sync mode is enforced before every sync start:
  - `--mode bidirectional` so Hermes can clean up notes and write summaries.
  - `--conflict-strategy conflict` so concurrent edits create a conflict copy
    instead of silently overwriting or auto-merging.
  - `--configs ""` so Hermes never syncs or modifies desktop plugins, themes,
    hotkeys, or `.obsidian/` settings.
  - `--file-types image,pdf` so Markdown, images, and PDFs sync while skipping
    large audio/video attachments.
- Pod-wide service account token automount is disabled. Only the `hermes`
  container mounts an explicitly projected, rotating Kubernetes API token, root
  CA, and namespace at `/var/run/secrets/kubernetes.io/serviceaccount`. Neither
  Obsidian container nor `setup` receives Kubernetes API credentials.

> [!NOTE]
> `hermes-obsidian` is separate from `hermes-data` and does not inherit its
> Kopiur backup configuration. The prune annotation prevents Flux from deleting
> it on removal, but manual PVC deletion will still remove its local copy.

## One-Time Bootstrap After Merge and Flux Reconciliation

Back up your existing vault first. An active Obsidian Sync subscription is
required. From your own interactive terminal (never paste passwords or MFA
codes into an assistant or command-line arguments):

```sh
# Prompts privately for account email/password and MFA if applicable.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- ob login

# Find the exact name or ID of the existing remote vault.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- ob sync-list-remote

# Replace YOUR_VAULT_NAME with that existing vault's name or ID.
# Prompts for the separate end-to-end encryption password when applicable.
kubectl -n ai exec -it deploy/hermes -c obsidian-sync -- \
  ob sync-setup --vault 'YOUR_VAULT_NAME' --path /vault --device-name hermes

# Only after login and setup succeed, enable continuous bidirectional sync.
kubectl -n ai exec deploy/hermes -c obsidian-sync -- \
  touch /config/.sync-enabled
```

The client persists login and vault setup under `/config` on the PVC; pod
restarts do not require re-entering credentials.

## Verify After Bootstrap

```sh
kubectl -n ai logs deploy/hermes -c obsidian-sync --tail=100
kubectl -n ai exec deploy/hermes -c obsidian-sync -- ob sync-status --path /vault
kubectl -n ai exec deploy/hermes -c hermes -- printenv OBSIDIAN_VAULT_PATH
```

Confirm status reports `bidirectional`, logs show successful syncing, and a
known remote note appears at `/notes/obsidian` in `hermes`.

### Post-Merge Acceptance Checks

- Confirm both `obsidian-directories` and `obsidian-sync` run as UID/GID
  `10000:10000` and `/config` is mode `700`.
- Confirm only `hermes` has `/var/run/secrets/kubernetes.io/serviceaccount`
  mounted; `obsidian-sync` must not.
- Confirm Hermes can read and write a test note in `/notes/obsidian` and the
  change syncs to your other Obsidian devices.
- Restart the pod (`kubectl -n ai rollout restart deploy/hermes`) and confirm
  `obsidian-sync` resumes automatically without re-authentication.

## Weekly Git Snapshot via Hermes Cronjob

Because `hermes-obsidian` is an RWO `ceph-block` PVC and Hermes already has
non-interactive GitHub HTTPS authentication (`GIT_ASKPASS` +
`HOMEOPS_GITHUB_TOKEN`), the cleanest way to keep a weekly rollback history is a
**Hermes-managed cronjob** (not a Kubernetes CronJob).

Keep `.git` **outside** `/notes/obsidian` by using `--git-dir` and
`--work-tree` so Obsidian Sync never encounters Git metadata. Push to a
dedicated snapshot branch (for example `hermes-snapshots`) so Hermes's weekly
commits never conflict with manual commits you make to `main` from your laptop:

```sh
# One-time setup inside the hermes container (replace with your private vault repo URL):
git init --bare /opt/data/obsidian-backup.git
git --git-dir=/opt/data/obsidian-backup.git config core.bare false
git --git-dir=/opt/data/obsidian-backup.git config core.worktree /notes/obsidian
git --git-dir=/opt/data/obsidian-backup.git remote add origin https://github.com/binaryn3xus/YOUR_VAULT_REPO.git
git --git-dir=/opt/data/obsidian-backup.git config user.name "Hermes"
git --git-dir=/opt/data/obsidian-backup.git config user.email "hermes@unscfleet.com"
```

Then configure a weekly Hermes scheduled task/cronjob that runs:

```sh
GIT_DIR=/opt/data/obsidian-backup.git GIT_WORK_TREE=/notes/obsidian
git --git-dir="$GIT_DIR" --work-tree="$GIT_WORK_TREE" checkout -B hermes-snapshots
git --git-dir="$GIT_DIR" --work-tree="$GIT_WORK_TREE" add -A
if ! git --git-dir="$GIT_DIR" --work-tree="$GIT_WORK_TREE" diff --cached --quiet; then
  git --git-dir="$GIT_DIR" --work-tree="$GIT_WORK_TREE" commit -m "chore(obsidian): weekly vault snapshot $(date -I)"
  git --git-dir="$GIT_DIR" --work-tree="$GIT_WORK_TREE" push -u origin hermes-snapshots
fi
```

## Pause, Reauthenticate, and Recover

Removing `.sync-enabled` takes effect on the next restart:

```sh
kubectl -n ai exec deploy/hermes -c obsidian-sync -- rm -f /config/.sync-enabled
kubectl -n ai rollout restart deploy/hermes
kubectl -n ai rollout status deploy/hermes
```

Monitor usage across the entire 10 GiB `hermes-obsidian` PVC (`vault/`, `home/`,
and client logs) and expand the PVC before it fills.

## Offline Validation

```sh
sh -n kubernetes/apps/ai/hermes/app/obsidian-sync.sh
bash -n kubernetes/apps/ai/hermes/app/setup.sh
python3 -m unittest discover -s kubernetes/apps/ai/hermes/tests -v
kustomize build kubernetes/apps/ai/hermes/app | kubeconform -strict -ignore-missing-schemas -summary
```

References: [Obsidian Headless](https://obsidian.md/help/headless),
[Headless Sync](https://obsidian.md/help/sync/headless).
