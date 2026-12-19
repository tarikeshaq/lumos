# Tech debt

Shortcuts taken on purpose. Each entry says why and what would fix it.

- **Watch app is not built in CI.** The Connect IQ SDK needs an interactive
  login to download, so CI only covers the Rust relay. Fix: cache the SDK in
  a private artifact and add a `monkeyc` job.

## Relay

- **Relay rate limit and caches are per instance.** The 300 ms per-room limit
  lives in isolate memory (as the spec allows), and a KV cache hit does not
  re-validate against Hue for 10 minutes, so a renamed room shows stale until
  the cache expires. Fix: Durable Object for the limiter; purge `cache:*` on
  demand.
- **Relay Hue calls are sequential.** A cold `GET /v1/rooms` makes three Hue
  calls one after another (room, light, grouped_light). Fix: join them once
  the real latency is measured (spec open question 3).
- **Dev relay KV ignores TTLs**, so its caches never expire. Harmless against
  the static fake Hue.
- **Hue token response shape is a guess.** Parsing accepts `expires_in` or
  `access_token_expires_in` and optional `refresh_token_expires_in`, as
  numbers or strings. If neither access field is present the expiry is
  unknown and only the 401 path refreshes. Verify against the real response
  (spec open question 6).

## Platform layer (WP2/WP5)
- Actions "Warmth" sublabel (current preset) and "Calibrate wrist" sublabel (Left/Right) are omitted: neither value is stored.
- Menu2 has no disabled items: "No rooms found"/"No scenes" use a `:none` id the delegate ignores.
- Toggle, scene and warmth are optimistic (cache + toast + pop, then send); failures toast the error and revert only the toggle cache.
- `Nav.handleError(.., popFirst)` takes a manual pop count to unwind to the Dimmer; Nav does not track stack depth.
- "Switch room" unwinds with two blind `popView` calls then `switchToView`; not verified on a device.
- `AppVersion` string in strings.xml is bumped by hand.

## Gesture engine

- **Gesture test helpers ship in release builds.** `gSample`, `gEngine`, `gHold` and `SchedulerRig` in `GestureTests.mc` cannot carry `(:test)` (the compiler demands a Logger signature), so they compile into non-test builds. Fix: exclude the file via an annotation in the jungle.

## Dimmer

- **Dimmer layout is unverified on glass.** FONT_NUMBER_THAI_HOT is 0.46 D tall (129 px on 280, 210 px on 454); it is used as the spec says, assuming the line box is taller than the digits. `Config.NUMBER_MAX_HEIGHT_FRAC` falls back to smaller number fonts if it is lowered. Needs a look on the simulator display/watch, along with the MIP amber (`Config.AMBER_ON_MIP`).
- **No "Hold to lock" pulse.** The Locking state (arm still, about to lock) has no distinct status or pulse; lock fires the moment stillness is detected.
- **Revert after a failed final send is instant**, not an animated arc sweep back.
- **Dimmer test helpers ship in release builds** (`FakeIo`, `DimRig` in `DimmerTests.mc`), same cause as the gesture helpers above.
- **`scripts/ciq test` takes about 2.5 minutes** (the compiler's `-t` build, with or without the Dimmer tests), longer than a default tool timeout; run it in the background.
- **Scheduler treats BUSY as a failure.** Engage is refused while a state command is in flight, but an Actions toggle during a final send's 1 s retry wait makes the retry fail with BUSY (display reverts). Fix: have `SendScheduler` treat BUSY as "not sent" and retry on the next poll.

## Simulator end-to-end pass (found, not fixed)

- **Engaged flow is untested in the simulator.** It has no accelerometer feed (Simulation menu only offers FIT playback and data fields), so engage shows "No motion data". Engage, lock, cancel and the hold-to-lock paths are covered only by unit tests; verify on the watch.
- **Swipe-up to open Actions is unverified.** In the simulator a mouse drag upward arrived as `onNextPage` (a DOWN step), never `onSwipe`. Hold UP (`onMenu`) works. Check on the watch whether `onSwipe(SWIPE_UP)` fires before relying on it.
- **About shows the last HTTP code, including 200**, labelled "Last code". The spec says last error code; fix by recording only failures.
