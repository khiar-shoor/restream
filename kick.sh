#!/bin/sh
# Called by nginx-rtmp as: /kick.sh <published-stream-name>
#
# Pulls the stream from the local RTMP server and republishes it to Kick over
# RTMPS (RTMP wrapped in TLS). "-c copy" means no transcoding, only remuxing.
#
# The app/stream names are passed with -rtmp_app/-rtmp_playpath instead of
# being embedded in the URL so the stream keys are not written to the logs.

LOG=/tmp/kick.log
[ -w "$LOG" ] || LOG=/dev/null

if [ -z "$1" ] || [ -z "$KICK_KEY" ]; then
    echo "[kick] missing stream name or KICK_KEY; not starting relay" >>"$LOG"
    exit 1
fi

echo "[kick] relay starting (input stream: $1)" >>"$LOG"

# Give ffmpeg enough time to see a video keyframe before it decides the input
# is audio-only. OBS sends a keyframe immediately, but slower sources can take
# several seconds; without this the relay can start with audio only.
exec /usr/bin/ffmpeg -hide_banner -nostdin -loglevel info \
    -analyzeduration 15000000 -probesize 15000000 \
    -rtmp_live live \
    -rtmp_app live -rtmp_playpath "$1" \
    -i "rtmp://127.0.0.1:8000" \
    -c copy -f flv -flvflags no_duration_filesize \
    -rtmp_app app -rtmp_playpath "${KICK_KEY}" \
    "rtmps://fa723fc1b171.global-contribute.live-video.net:443" \
    >>"$LOG" 2>&1
