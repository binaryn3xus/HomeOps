#!/bin/sh
# Wrapper around jellyfin-ffmpeg for Live TV streams (VOD/probes exec straight through):
#  1. Adds +discardcorrupt so corrupt OTA MPEG-TS packets are dropped before
#     their bogus PTS/DTS can trigger frame-duplication or timestamp lockups.
#  2. Switches Live TV HLS from unbounded event playlists (-hls_list_size 0)
#     to a rolling ~90s window (30x3s + 5-segment delete grace) so /transcode
#     tmpfs stays ~250 MB for HLS instead of growing unbounded on 1080i streams.
# Note: $$ escapes shell variables for Flux postBuild.substitute.
case "$*" in
  */LiveTv/LiveStreamFiles/*)
    prev=""
    i=0
    n=$#
    while [ "$$i" -lt "$$n" ]; do
      arg=$1
      shift
      case "$$prev" in
        -fflags)
          case "$$arg" in
            *discardcorrupt*) ;;
            *igndts*) arg="$${arg}+discardcorrupt" ;;
          esac
          set -- "$@" "$$arg"
          ;;
        -hls_playlist_type)
          if [ "$$arg" != "event" ]; then
            set -- "$@" "-hls_playlist_type" "$$arg"
          fi
          ;;
        -hls_list_size)
          if [ "$$arg" = "0" ]; then
            set -- "$@" "30" "-hls_flags" "delete_segments" "-hls_delete_threshold" "5"
          else
            set -- "$@" "$$arg"
          fi
          ;;
        *)
          case "$$arg" in
            -hls_playlist_type) ;;
            *) set -- "$@" "$$arg" ;;
          esac
          ;;
      esac
      prev=$$arg
      i=$((i + 1))
    done
    ;;
esac
exec /usr/lib/jellyfin-ffmpeg/ffmpeg "$@"
