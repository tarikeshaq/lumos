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
- Placeholders.mc holds stand-in Dimmer/calibration views; the Dimmer step deletes it and repoints `Nav`.
- Actions "Warmth" sublabel (current preset) and "Calibrate wrist" sublabel (Left/Right) are omitted: neither value is stored.
- Menu2 has no disabled items: "No rooms found"/"No scenes" use a `:none` id the delegate ignores.
- Toggle, scene and warmth are optimistic (cache + toast + pop, then send); failures toast the error and revert only the toggle cache.
- `Nav.handleError(.., popFirst)` takes a manual pop count to unwind to the Dimmer; Nav does not track stack depth.
- "Switch room" unwinds with two blind `popView` calls then `switchToView`; not verified on a device.
- `AppVersion` string in strings.xml is bumped by hand.

## Gesture engine

- **Gesture test helpers ship in release builds.** `gSample`, `gEngine`, `gHold` and `SchedulerRig` in `GestureTests.mc` cannot carry `(:test)` (the compiler demands a Logger signature), so they compile into non-test builds. Fix: exclude the file via an annotation in the jungle.
