#!/bin/sh
# Wrapper around jellyfin-ffmpeg to drop corrupt MPEG-TS packets on Live TV
# streams before their bogus PTS/DTS can trigger multi-hour frame duplication
# or permanent timestamp discontinuity lockups.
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
          ;;
      esac
      set -- "$@" "$$arg"
      prev=$$arg
      i=$((i + 1))
    done
    ;;
esac
exec /usr/lib/jellyfin-ffmpeg/ffmpeg "$@"
