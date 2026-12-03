#!/bin/sh
# Called by nginx-rtmp via exec_publish_done when OBS stops publishing.
#
# nginx keeps an existing player connection open after its publisher leaves,
# but does not feed that connection the next publisher. A pre-started Kick
# relay would therefore hang on the old stream and never recover.
#
# The relay loop runs as root, while this script runs as the unprivileged nginx
# worker, so it cannot signal the relay directly. It writes a flag; the loop
# (root) sees it and restarts the relay.
#
# Keep this script trivial. nginx-rtmp forks it from the worker, so it must
# finish immediately; otherwise the relay is not restarted until it exits.

: > /tmp/kick.stop 2>/dev/null || true
exit 0
