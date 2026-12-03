# Technical notes for contributors and agents

`README.md` is the end-user setup manual. Keep architecture details, protocol
explanations, and implementation warnings out of it. This file is the technical
reference for anyone changing the service.

Read [`TESTING.md`](TESTING.md) before modifying the Kick path or `nginx.conf`.
It records what was actually verified and which fixes must not be undone.

## Non-negotiable constraints

1. **Zero transcoding.** The relay must use FFmpeg stream copy (`-c copy`).
   Do not add video/audio filters, scaling, `-g`, `-force_key_frames`, or any
   option that requires re-encoding.
2. **No stunnel.** Kick is reached through FFmpeg's native RTMPS support.
3. **One nginx worker.** `worker_processes 1;` is required. nginx-rtmp does not
   reliably forward a live stream between workers.
4. **OBS must send H.264.** nginx-rtmp does not handle HEVC/AV1/"Enhanced RTMP"
   video. Audio would still pass, producing an audio-only Kick stream.
5. **OBS keyframe interval should be 2 seconds.** This is an OBS encoder setting,
   not a server setting. The server cannot change it without re-encoding.

## Data flow

```text
OBS
  -> rtmp://<runflare-nodeport>/live/<OBS_STREAM_KEY>
  -> nginx-rtmp :8000 (application "live")
       -> Twitch:  nginx-rtmp push rtmp://ingest.global-contribute.live-video.net/app/<key>
       -> YouTube: nginx-rtmp push rtmp://a.rtmp.youtube.com/live2/<key>
       -> Kick:    FFmpeg pulls rtmp://127.0.0.1:8000/live/<name>
                   and pushes rtmps://fa723fc1b171.global-contribute.live-video.net:443
                   with -c copy
```

Kick needs the FFmpeg relay because Kick only accepts RTMPS on port 443.
nginx-rtmp's `push` directive cannot speak RTMPS, and stunnel is intentionally
not used.

Twitch and YouTube use the unchanged direct nginx-rtmp push path. The Kick relay
only affects Kick.

## Kick startup modes

`start.sh` chooses one of two paths:

### Pre-started path (recommended)

Enabled when **all** of these are true:

- `PLATFORMS` contains `kick`
- `KICK_KEY` is set
- `OBS_STREAM_KEY` is set

Behavior:

- `start.sh` starts `/kick-loop.sh "$OBS_STREAM_KEY"` before `nginx`.
- The relay connects to the local RTMP server and waits while idle.
- nginx-rtmp holds that player connection, so Kick receives the stream from the
  first keyframe after OBS publishes.
- `nginx.conf` injects `exec_publish_done /kick-stop.sh $name;`.
- When OBS stops, `kick-stop.sh` (running as the unprivileged `nginx` user)
  writes `/tmp/kick.stop`; `kick-loop.sh` (running as root) restarts the relay.

The flag file exists because the nginx worker cannot signal a root-owned relay.

### Fallback path

Enabled when `OBS_STREAM_KEY` is unset but Kick is otherwise configured.

Behavior:

- The server is open: any OBS stream key is accepted.
- `nginx.conf` injects `exec_push /kick.sh $name;`.
- The relay starts only when OBS publishes, so Kick starts later and may join
  mid-stream.

## Authentication

`OBS_STREAM_KEY` is optional. It serves two purposes:

1. It is the exact stream key/password OBS must send.
2. Its presence enables the pre-started Kick relay.

If `OBS_STREAM_KEY` is empty:

- `AUTH_CHECK` becomes `return 200;`
- any stream key is accepted
- Kick uses the fallback path

If `OBS_STREAM_KEY` is set:

- `AUTH_CHECK` only accepts an exact `$arg_name` match
- wrong keys get `403`
- Kick uses the pre-started path

Keep this value alphanumeric. `start.sh` inserts it directly into an nginx
expression, so quotes and other special characters can break the config.

## Why `worker_rlimit_nofile 8192;` is required

nginx-rtmp's exec module forks a child and, before `exec`, closes every file
descriptor from `0` to `RLIMIT_NOFILE`. Runflare's default is `1048576`, which
made `/kick-stop.sh` take ~16 seconds to run and made `exec_push /kick.sh` take
~20–25 seconds. That caused Kick to miss the first ~17 seconds of a new OBS
session.

`worker_rlimit_nofile 8192;` limits the worker (and therefore the exec child) to
8192 descriptors. The child starts immediately.

The nginx **master** may still log:

```text
getrlimit(RLIMIT_NOFILE): 1048576:1048576
```

That line is printed before the worker limit is applied. It does not mean the
fix failed. Verify by the time between `exec: starting unmanaged child` and
`unknown process N exited`, or between OBS stop and the next `play:`.

Do not remove `worker_rlimit_nofile` or raise it back to the container default.

## Other required nginx settings

- `worker_processes 1;` — required for reliable nginx-rtmp forwarding.
- `env KICK_KEY;` — nginx clears the environment for workers; without this
  `/kick.sh` cannot read the Kick key.
- `wait_key on;` — prevents a player/relay from starting on non-keyframe video
  or audio-only data. Do not replace it with `gop_cache`; Alpine's nginx-rtmp
  build rejects `gop_cache`.
- Do not add `exec_kill_signal term;`. It caused lingering relays and competing
  processes during testing.

## Keyframe interval is not a server-side option

Do not add a `KEYFRAME_INTERVAL` environment variable that claims to control the
stream. Keyframes are part of the encoded H.264 bitstream. Changing their
interval requires re-encoding, which violates the zero-transcoding constraint.

The only correct guidance is:

> OBS → Settings → Output → Streaming → Keyframe Interval = 2 seconds

A configurable variable could be added as a **startup-log reminder**, but it
would not affect OBS or the relay. Do not present it as functional.

## `Non-monotonic DTS` warnings

If one relay stays connected across two OBS sessions, the second session starts
its timestamps at zero again. FFmpeg's muxer sees DTS go backwards and clamps the
new packets to the previous DTS:

```text
Non-monotonic DTS; previous: 1287, current: -45; changing to 1287
```

This usually means the first ~1.3 seconds of the new session are squashed onto
one timestamp. Playback may briefly stutter or drop audio at the start, but the
rest of the stream is normally fine.

The per-session restart exists to give each session a clean timestamp base.
Trade-off:

- **Restart per session:** clean timestamps, but Kick reconnects and may miss a
  few seconds if OBS is restarted quickly.
- **Keep one relay:** Kick stays connected, but the second session may begin
  with a DTS discontinuity.

If OBS is restarted quickly, wait ~3–5 seconds so the new relay is already
waiting before OBS publishes.

## Files

| File | Purpose |
| --- | --- |
| `Dockerfile` | Alpine image, installs nginx, nginx-mod-rtmp, FFmpeg, scripts |
| `nginx.conf` | RTMP server, auth endpoint, injected push/exec directives |
| `start.sh` | Selects pre-start vs fallback, injects config, starts nginx |
| `kick.sh` | FFmpeg pull/push relay using `-c copy` |
| `kick-loop.sh` | Keeps the pre-started relay alive and restarts it per session |
| `kick-stop.sh` | Writes `/tmp/kick.stop` from `exec_publish_done` |
| `README.md` | End-user setup manual only |
| `TESTING.md` | Verified tests, known bugs, and things not to repeat |
| `AGENTS.md` | This technical/contributor reference |

## Expected logs

Healthy pre-started startup:

```text
[restream] pre-starting Kick relay for stream '...'
[kick] relay starting (input stream: ...)
play: name='...'          <- before OBS publish
publish: name='...'       <- OBS starts
Input #0 ... start: 0.0...
Output #0, flv, to 'rtmps://...'
```

Healthy stop/restart:

```text
deleteStream
exec: starting unmanaged child '/kick-stop.sh'
unknown process N exited with code 0    <- same second
old relay disconnect
[kick] relay starting
play: name='...'
```

Harmless lines:

- duplicate `deleteStream`
- `unknown process N exited with code 0`
- `epoll_wait() failed (4: Interrupted system call)`
- `recv() failed (104: Connection reset by peer)` when the relay is stopped
- `Exiting normally, received signal 15`

## Deployment notes

- Runflare NodePort must target container port **8000**.
- The external NodePort can change after redeploy; re-check the OBS server URL.
- Deploy a **new build**, not just a restart, after code or `nginx.conf` changes.
- The Runflare service log is the only production log source. Real Kick/Twitch/
  YouTube TLS is not testable from the development machine because the VPN
  resets those connections.
- For local relay tests, push to a local RTMP sink instead of the real Kick
  ingest. Do not loop the relay back into the same `live` application.
