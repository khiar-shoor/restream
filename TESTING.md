# Testing notes (read this before debugging)

This file records what was actually verified locally and what **cannot** be
verified from a development machine. Read it before spending time on tests that
are not possible.

## TL;DR

- **No stunnel.** Kick is relayed by FFmpeg over RTMPS with `-c copy`
  (zero transcoding).
- Verified end-to-end against a **local mock Kick ingest** (RTMP + a local TLS
  terminator): video and audio are forwarded with `-c copy`.
- The **real Runflare deployment** has since been verified: Kick receives H.264
  video and AAC audio. Twitch and YouTube use the unchanged direct `push` path.
- Kick is **pre-started** when `OBS_STREAM_KEY` is set: the relay is already
  connected to the local RTMP server before OBS publishes, so Kick joins from
  the first keyframe (~1–3 s). Without `OBS_STREAM_KEY`, the relay starts on
  demand (~5–25 s). Startup only, not ongoing latency. See **Kick startup
  delay** below.
- Real **Kick / Twitch / YouTube** TLS is still **not testable from a dev
  machine** (the VPN resets it). Do not loop on trying to reach them.

## What was verified

| Check | Result |
| --- | --- |
| `docker build` on `alpine:3.23` | OK (nginx `1.28.3-r11`, ffmpeg `8.0.1-r1`) |
| Container boots, `nginx -t` passes | OK |
| Auth endpoint returns `200` for the right key and `403` for a wrong key | OK |
| Local RTMP publish to the container | OK |
| `exec_push /kick.sh $name` starts the relay | OK |
| Relay pulls `rtmp://127.0.0.1:8000/live/<name>` | OK |
| Relay publishes to a mock RTMPS ingest with `-c copy` | OK |
| Video **and** audio present on the mock ingest | OK |
| Relay exits when the publisher disconnects | OK |
| Twitch-only config with no `KICK_KEY` starts cleanly | OK |
| Relay waits for the first video keyframe before starting | OK (see below) |
| Pre-started relay connects and waits before OBS publishes | OK (`play:` before `publish:`) |
| Pre-started relay receives the stream from the first keyframe | OK (`start 0.023000`) |
| Relay restarts for a second publish after OBS stops | OK (new `play:` after stop) |
| `exec_publish_done` stops the relay via `/tmp/kick.stop` | OK |
| Fallback `exec_push /kick.sh $name` when `OBS_STREAM_KEY` is unset | OK |

## What cannot be verified locally

Real connections to:

- `fa723fc1b171.global-contribute.live-video.net:443` (Kick RTMPS)
- `ingest.global-contribute.live-video.net` (Twitch)
- `a.rtmp.youtube.com` (YouTube)

DNS resolves, but TLS connections are reset by the local network/VPN. This is an
environment limitation, **not a code bug**. Do not try to "fix" it by changing
the relay; test the real ingests only from the Runflare deployment.

The real deployment has since been verified; see **Verified in production
(Runflare)** below.

## Verified in production (Runflare)

- Real OBS → Runflare → Kick works. The service log shows H.264 video and AAC
  audio relayed to Kick with `-c copy`.
- Twitch and YouTube use the unchanged direct `push` path.
- OBS was set to **H.264** with a **2 s keyframe interval**.
- A transient relay disconnect was observed and recovered automatically after
  ~5 s (nginx respawned the relay). A short gap on Kick is possible.
- Kick started ~20–25 s after OBS with the on-demand relay; see **Kick startup
  delay** below. The pre-started relay is now implemented and locally verified,
  but has not yet been measured in production.

## Kick startup delay (~20–25 s)

Measured on the real Runflare deployment:

```
15:40:09  publish: name='MySecretPassword123'      <- OBS starts
15:40:09  exec: starting managed child '/kick.sh'
15:40:32  client connected '127.0.0.1'             <- relay connects (~23 s later)
15:40:32  play: name='MySecretPassword123'
          Input #0 ... start: 22.039000
          Stream #0:1 Video ... start 24.066000
```

- Measure it by comparing the timestamp of `publish:` with the timestamp of
  `client connected '127.0.0.1'` (the relay's local connection).
- It was consistent across sessions: ~20, 21, 23 and 25 seconds.
- The relay's `Input #0` `start:` value confirms it joined ~22 s into the stream.

What it means:

- This is **startup latency, not ongoing latency**. Once connected, Kick is live
  with normal latency.
- Kick misses the first ~20–25 s of the broadcast. Twitch and YouTube are
  unaffected because nginx pushes to them directly.
- It does **not** make Kick permanently 20–25 s behind Twitch; both are live
  afterward (Kick may be a couple of seconds behind due to the local pull
  buffer).

Cause:

- The relay process has to start and connect to `rtmp://127.0.0.1:8000` on the
  Runflare instance. The exact split between process startup, CPU starvation
  and keyframe wait has not been measured.
- `wait_key on;` also waits for a video keyframe, but the observed gap is much
  larger than the 2 s keyframe interval, so the keyframe wait is not the main
  cause.

Mitigations:

1. **More CPU/RAM** shortens the on-demand startup if the container is
   CPU-starved. It reduced the observed gap from ~20–25 s to ~5 s at 0.4 GHz,
   but it does not remove the keyframe wait and costs more continuously.
2. **Pre-started relay** (implemented, see below) removes the spawn/connect
   delay and starts from the first keyframe. It is the deterministic fix.

Do not remove `wait_key on;` to try to speed up startup. It prevents audio-only
relays; a few seconds of startup delay is the better trade-off.

## Pre-started relay (implemented)

When Kick is enabled **and `OBS_STREAM_KEY` is set**, `start.sh` starts
`/kick-loop.sh "$OBS_STREAM_KEY"` before Nginx. The relay connects to
`rtmp://127.0.0.1:8000/live/<OBS_STREAM_KEY>` and waits. nginx-rtmp holds that
player connection, so when OBS publishes the relay receives the stream from the
first keyframe. Local test: `start 0.023000` for both the first and second
session.

Expected Kick start: ~1–3 s after OBS (plus the Kick RTMPS handshake), versus
~5–25 s for the on-demand path.

How it behaves:

- **Requires `OBS_STREAM_KEY`.** Without it the stream name is unknown, so the
  container falls back to `exec_push /kick.sh $name` (starts when OBS publishes).
- **Restarts after every session.** `exec_publish_done /kick-stop.sh $name`
  drops `/tmp/kick.stop`; `kick-loop.sh` sees it, stops the old relay, and
  starts a new one. This also gives each OBS session a clean timestamp base and
  avoids the `Non-monotonic DTS` warnings that appear when one relay spans two
  publisher sessions.
- **Idle between streams.** The relay stays connected to local Nginx with
  near-zero CPU. This is intentional.
- **Quick stop/start** within ~2 s may miss the first moment while the relay
  reconnects. Normal single-session use is unaffected. If you need a guaranteed
  clean Kick start, wait ~3–5 s after stopping OBS before restarting.
- **Users.** `kick-loop.sh` runs as root (started by `start.sh`), while
  `exec_publish_done` runs as the unprivileged `nginx` worker. The stop script
  therefore uses a flag file instead of `kill`; the loop does the signalling.
- **`worker_rlimit_nofile 8192;` is required.** nginx-rtmp's exec module closes
  every descriptor up to `RLIMIT_NOFILE` in the forked child before `exec`.
  Runflare's default limit was `1048576`, so `/kick-stop.sh` took ~16 s to run
  and `exec_push /kick.sh` took ~20–25 s. With this directive the child only
  closes 8192 descriptors and starts immediately.

## Bugs that were found and fixed

These are easy to reintroduce, so keep the fixes:

1. **`worker_processes auto` broke playback.**
   With more than one worker, nginx-rtmp accepted the publisher but never
   forwarded data to players, so the relay received nothing. A single OBS input
   only needs one worker, so `nginx.conf` uses `worker_processes 1;`.
   Do not change it back without re-testing playback.

2. **Nginx clears the environment for workers.**
   `KICK_KEY` was empty inside `kick.sh` because nginx only passes `TZ` to
   workers by default. Fixed with `env KICK_KEY;` in `nginx.conf`.

3. **nginx-rtmp closes stdio for `exec` children.**
   The relay cannot write to stdout/stderr. `kick.sh` appends to `/tmp/kick.log`
   and `start.sh` tails that file to the container log. The log file is created
   and made writable by `start.sh`; an on-demand `exec_push` relay runs as the
   `nginx` user, while the pre-started relay runs as root.

4. **The relay could start audio-only.**
   ffmpeg gave up probing before the first video keyframe and treated the input
   as audio-only. Fixed with `-analyzeduration 15000000 -probesize 15000000`.
   OBS sends a keyframe immediately, but slower sources may not.

5. **Stream keys in URLs.**
   The Kick key is passed with `-rtmp_app app -rtmp_playpath "$KICK_KEY"`
   instead of being embedded in the URL, so it is not printed in ffmpeg output.
   Keep this pattern.

6. **One relay across two OBS sessions rewinds the output timestamps.**
   If the pre-started relay is left connected when OBS stops, nginx-rtmp will
   feed it the next publisher from the new session's timestamp zero. FFmpeg
   then logs a burst of `Non-monotonic DTS` warnings and clamps the new
   session's first ~1.3 s onto the old session's last DTS. It usually keeps
   playing, but the start of the second session can stutter. The relay is
   deliberately restarted per session with `exec_publish_done /kick-stop.sh`
   plus `/kick-loop.sh` to avoid this.

7. **The nginx worker cannot signal the root-owned relay.**
   `exec_publish_done` runs as the `nginx` user (uid 100), so `kill` on the
   relay started by `start.sh` (root) fails silently. `kick-stop.sh` only writes
   `/tmp/kick.stop`; `kick-loop.sh` (root) watches it and stops the relay. Do not
   replace this with a direct `kill` from the nginx user.

8. **The container's huge file-descriptor limit delayed every `exec` child.**
   The boot log showed `getrlimit(RLIMIT_NOFILE): 1048576:1048576`. nginx-rtmp's
   exec module closes every descriptor up to that limit in the forked child
   before running the command. That is why `/kick-stop.sh` started at 02:03:07
   but only ran ~16 s later, and why the on-demand `/kick.sh` took ~20–25 s to
   connect. Fixed with `worker_rlimit_nofile 8192;` in `nginx.conf`. Do not
   remove it; without it the pre-started relay fixes only the first session.

## Audio-only relay (Kick receives no video)

Symptom in the log:

```
Input #0, flv, from 'rtmp://127.0.0.1:8000':
  Stream #0:0: Audio: aac ...
```

There is no `Stream #0:1 Video` line. Kick then does not go live (it needs
video).

Two causes, in order of likelihood:

1. **OBS is not sending H.264.** nginx-rtmp only understands standard FLV
   H.264. If OBS uses HEVC/AV1 (including "Enhanced RTMP"), audio is forwarded
   but video is not. Fix in OBS: **Settings > Output > Streaming > Video
   Encoder = H.264** (x264 or a hardware H.264 encoder).
2. **OBS keyframe interval is too long.** The relay joins mid-stream and must
   wait for the next keyframe. Fix in OBS: **Keyframe Interval = 2 s**
   (also required/recommended by Twitch and YouTube).

`nginx.conf` sets `wait_key on;` so a player (the relay) does not start until a
keyframe is available.

`gop_cache` is **not available** in Alpine's `nginx-mod-rtmp` build (the
directive is rejected with `unknown directive "gop_cache"`). Do not add it.
`wait_key` is the supported alternative.

## Things that were tried and did NOT work (do not repeat)

1. **`exec_kill_signal term;`**
   The idea was to let FFmpeg close the Kick RTMPS session gracefully on an OBS
   reconnect. In practice nginx no longer reaped the relay promptly, the old
   relay lingered after the publisher stopped, and a second publish spawned a
   competing relay. The default `SIGKILL` cleanup works correctly (verified: no
   relay process remains after the publisher disconnects). Leave the directive
   out.

2. **Multiple nginx workers** (see bug 1 above). Do not use `worker_processes auto`.

3. **Testing real Kick/Twitch/YouTube TLS from the dev machine.**
   It is blocked by the VPN/network. DNS resolves; TLS is reset. This is not a
   code problem and cannot be fixed in this repository.

## How to test on Runflare

1. Deploy a **new build** (not just a restart) so the new image is used.
2. Confirm the NodePort / external port; it can change on redeploy.
3. Start OBS to `rtmp://<nodeport-host>:<port>/live` with the OBS stream key.
4. In the service logs look for:
   - `[restream] platforms=...`
   - `[restream] keys: ... kick=set ...`
   - `[restream] nginx configuration OK`
   - With `OBS_STREAM_KEY` set (pre-started path):
     - `[restream] pre-starting Kick relay for stream '...'`
     - `[kick] relay starting` and a `play:` line **before** OBS `publish:`
     - `Input #0 ... start: 0.0...` (it joined at the beginning)
     - after OBS stops: `exec: starting unmanaged child '/kick-stop.sh'`, then
       a new `play:` within ~1–2 s (not ~16 s; see bug 8)
   - Without `OBS_STREAM_KEY` (fallback path):
     - `publish: name='...'`
     - `exec: starting managed child '/kick.sh'`
     - `[kick] relay starting`
   - ffmpeg `Output #0, flv, to 'rtmps://...'`
5. If Kick fails, the ffmpeg error in the log is the useful signal (TLS, auth,
   or "Server error"). In the pre-start path `kick-loop.sh` restarts the relay
   automatically; in the fallback path nginx-rtmp respawns it.

## Local mock used for the verified test

Kept out of the repository (under `/tmp/opencode/mock/`):

- `nginx.conf` – mock RTMP server with app `app`
- `stream.conf` – mock RTMPS terminator on `19443` -> `mock-rtmp:1935`
- `mock.crt` / `mock.key` – self-signed cert
- `kick-test.sh` – copy of `kick.sh` pointing at the mock with `-tls_verify 0`

To repeat the test: run a publisher to the bridge, then pull
`rtmp://<mock>:19350/app/testkey` and confirm both a video and an audio stream.

The pre-start test used the same image with a `kick.sh` variant that records to
`/tmp/out.flv` instead of pushing to Kick. Verified: `play:` before `publish:`,
`start 0.023000` on both the first and second session, and a new `play:` about
2 s after the publisher stopped.
