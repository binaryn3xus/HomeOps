#!/bin/sh
# Companion passthrough required by Jellyfin (expects ffprobe alongside JELLYFIN_FFMPEG).
exec /usr/lib/jellyfin-ffmpeg/ffprobe "$@"
