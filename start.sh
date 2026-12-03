#!/bin/sh

echo "[restream] boot: $(nginx -v 2>&1) | $(ffmpeg -version 2>/dev/null | head -n1)" >&2

if [ -z "$PLATFORMS" ]; then
    PLATFORMS="twitch, kick, youtube"
fi

export PUSH_TWITCH=""
export PUSH_KICK=""
export PUSH_YOUTUBE=""

# 1 = start the Kick relay at boot and let it wait for OBS.
# 0 = start it when OBS publishes (exec_push).
# Pre-starting removes the FFmpeg startup delay.
PRE_START_KICK=0

# Check for Twitch
if echo "$PLATFORMS" | grep -iq "twitch"; then
    if [ -n "$TWITCH_KEY" ]; then
        export PUSH_TWITCH="push rtmp://ingest.global-contribute.live-video.net/app/${TWITCH_KEY};"
    else
        echo "[restream] TWITCH_KEY is empty; skipping Twitch" >&2
    fi
fi

# Check for Kick
# nginx-rtmp calls /kick.sh with the published stream name. The script pulls
# the stream from this server and republishes it to Kick over RTMPS (TLS).
#
# When OBS_STREAM_KEY is set the stream name is known in advance, so the relay
# can be started at boot and wait for OBS. That removes the FFmpeg startup
# delay (~5-25 s) and starts Kick from the first keyframe. Without a fixed
# stream name (open server) we fall back to exec_push.
if echo "$PLATFORMS" | grep -iq "kick"; then
    if [ -n "$KICK_KEY" ]; then
        if [ -n "$OBS_STREAM_KEY" ]; then
            PRE_START_KICK=1
            # Stop the pre-started relay when OBS stops. nginx keeps a player
            # connection open after the publisher leaves but does not feed it
            # the next publisher, so the relay must be restarted per session.
            export PUSH_KICK="exec_publish_done /kick-stop.sh \$name;"
        else
            export PUSH_KICK="exec_push /kick.sh \$name;"
        fi
    else
        echo "[restream] KICK_KEY is empty; skipping Kick" >&2
    fi
fi

# Check for YouTube
if echo "$PLATFORMS" | grep -iq "youtube"; then
    if [ -n "$YOUTUBE_KEY" ]; then
        export PUSH_YOUTUBE="push rtmp://a.rtmp.youtube.com/live2/${YOUTUBE_KEY};"
    else
        echo "[restream] YOUTUBE_KEY is empty; skipping YouTube" >&2
    fi
fi

# Password Authentication Check (Optional)
if [ -n "$OBS_STREAM_KEY" ]; then
    # Password set in Runflare: Enforce exact match
    export AUTH_CHECK="if (\$arg_name = '$OBS_STREAM_KEY') { return 200; } return 403;"
else
    # No password set: Allow any stream key
    export AUTH_CHECK="return 200;"
fi

# Inject variables into nginx.conf
envsubst '$PUSH_TWITCH $PUSH_KICK $PUSH_YOUTUBE $AUTH_CHECK' < /etc/nginx/nginx.conf > /etc/nginx/nginx.conf.tmp
mv /etc/nginx/nginx.conf.tmp /etc/nginx/nginx.conf

echo "[restream] platforms='${PLATFORMS}'" >&2
echo "[restream] keys: twitch=$([ -n "$TWITCH_KEY" ] && echo set || echo missing) kick=$([ -n "$KICK_KEY" ] && echo set || echo missing) youtube=$([ -n "$YOUTUBE_KEY" ] && echo set || echo missing)" >&2
echo "[restream] OBS password: $([ -n "$OBS_STREAM_KEY" ] && echo enabled || echo disabled)" >&2
echo "[restream] configuration generated" >&2

# Forward FFmpeg output to the container logs so failures are visible.
KICK_LOG=/tmp/kick.log
: > "$KICK_LOG" 2>/dev/null || true
chmod 666 "$KICK_LOG" 2>/dev/null || true
tail -f "$KICK_LOG" >&2 2>/dev/null &

echo "[restream] testing nginx configuration" >&2

if ! nginx -t; then
    echo "[restream] nginx configuration test FAILED" >&2
    exit 1
fi

echo "[restream] nginx configuration OK; starting server on :8000" >&2

# Pre-start the Kick relay when the stream name is fixed. kick.sh connects to
# the local RTMP server and waits; nginx-rtmp holds the player connection and
# feeds it from the first keyframe once OBS publishes. Retry if nginx is not
# listening yet, and restart the relay after each stream ends.
if [ "$PRE_START_KICK" = "1" ]; then
    echo "[restream] pre-starting Kick relay for stream '$OBS_STREAM_KEY'" >&2
    /kick-loop.sh "$OBS_STREAM_KEY" &
fi

# Start Nginx (exec so it becomes PID 1 and receives stop signals directly)
exec nginx -g 'daemon off;'
