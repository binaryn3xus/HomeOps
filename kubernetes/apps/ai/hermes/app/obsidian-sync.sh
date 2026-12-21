#!/bin/sh
set -eu
umask 077

# Login and vault setup are interactive operator actions, not Git credentials.
# The marker is outside the notes mount and survives pod recreation.
trap 'exit 0' TERM INT
if [ ! -f "$HOME/.sync-enabled" ]; then
  printf '%s\n' 'Obsidian Sync awaiting bootstrap; see README.md in the HomeOps Hermes directory.'
fi
while [ ! -f "$HOME/.sync-enabled" ]; do
  sleep 5 &
  wait "$!"
done

# Fail closed: never start the sync engine if bidirectional/conflict configuration fails.
# Disable desktop/plugin configuration sync; sync Markdown plus images/PDFs.
ob sync-config --path /vault --mode bidirectional --conflict-strategy conflict \
  --configs "" --file-types image,pdf --device-name hermes
exec ob sync --path /vault --continuous
