#!/bin/sh
# Keeps a Kick relay connected to the local RTMP server before OBS publishes.
#
# Started by start.sh when OBS_STREAM_KEY is set. Running the relay early means
# nginx already holds a player connection when OBS starts, so Kick receives the
# stream from its first keyframe instead of waiting for FFmpeg to start.
#
# nginx-rtmp does not feed a new publisher to a player that was already
# connected when the previous publisher stopped, so the relay is restarted
# after each session. /kick-stop.sh (exec_publish_done) signals that via a flag
# file, because it runs as the unprivileged nginx user and cannot kill this
# root-owned process.

STREAM="$1"
STOP_FILE=/tmp/kick.stop
RETRY_DELAY=1

if [ -z "$STREAM" ]; then
    echo "[kick] loop started without a stream name; exiting" >&2
    exit 1
fi

while true; do
    # A stop flag left over from the previous session must not kill the new one.
    rm -f "$STOP_FILE"

    /kick.sh "$STREAM" &
    child=$!

    while kill -0 "$child" 2>/dev/null; do
        if [ -f "$STOP_FILE" ]; then
            rm -f "$STOP_FILE"
            kill -TERM "$child" 2>/dev/null || true
            sleep 1
            kill -KILL "$child" 2>/dev/null || true
            break
        fi
        sleep 1
    done

    wait "$child" 2>/dev/null || true
    sleep "$RETRY_DELAY"
done
