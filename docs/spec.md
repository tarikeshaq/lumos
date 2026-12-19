# Hue Gesture Dimmer for Garmin Fenix 8: design spec

2026-12-18 · Tarik

## Summary

Hue Gesture Dimmer is a sideloaded Connect IQ watch app for the Garmin Fenix 8 that sets a Philips Hue room’s brightness by raising or lowering the forearm. The user opens the app, picks a room, presses START, tilts the arm to the level they want, and holds still to lock it. Menus cover on/off, scenes, colour temperature and room switching.

The watch cannot reach the Hue Bridge directly, so a small relay service sits between the watch and the Hue cloud. The relay holds the Hue credentials, trims Hue’s verbose JSON, and exposes six short endpoints.

This spec stops short of code. It defines the architecture, every screen, the gesture algorithm with starting constants, the relay contract, the Hue calls, error behaviour, setup steps and work packages.

### Goals

- Launch to dimming in under 5 seconds: the last-used room opens straight into the dimmer.
- The watch display follows the arm with no visible lag (20 Hz); the lights follow within about 1 to 2 seconds.
- No accidental changes: brightness only moves while the dimmer is explicitly engaged.
- One user, one Hue account, one watch. Sideloaded only.

### Non-goals

- Connect IQ store distribution, multi-user support, or a phone-side settings screen.
- Gestures while the app is closed. Connect IQ only delivers live motion data to a foreground app.
- Per-bulb control or a free colour picker. Rooms, scenes and five warmth presets only.
- Alexa integration. All control goes through Hue.

### Key decisions

| Decision | Choice | Reason |
|---|---|---|
| Gesture signal | Forearm tilt from the gravity vector | Stable and drift-free. Position tracking from an accelerometer drifts within seconds. |
| Mapping | Relative: brightness changes from its current value as the arm moves from where it was at engage | No jump when engaging. Matches “arm up is brighter, arm down is dimmer”. |
| Clutch | Press START to engage, hold still to lock | One-handed after the first press. Stops everyday movement changing the lights. |
| Hue access | Hue Remote API (cloud) through a relay | The bridge’s local HTTPS certificate is rejected by the watch’s web request path. |
| Relay host | Cloudflare Worker with KV storage | Free tier is enough, always on, valid public certificate. |
| Light target | The room’s `grouped_light` | One command dims the whole room. |

## System architecture

A command travels through five hops: watch app, Garmin Connect on the phone, the relay, the Hue cloud, and the Hue Bridge at home. The watch never talks to Hue directly.

```mermaid
flowchart LR
    W[Watch app] -->|Bluetooth| P[Garmin Connect on phone]
    P -->|HTTPS| R[Relay: Cloudflare Worker + KV]
    R -->|HTTPS| H[Hue cloud]
    H --> B[Hue Bridge]
    B --> L[Lights]
```

Read it as a snake: down from the watch to the phone, across to the relay, up to the Hue cloud, across to the bridge, and down to the lights.

### Components

| Component | Runs on | Responsibility |
|---|---|---|
| Watch app | Fenix 8 (Connect IQ, Monkey C) | UI, tilt sensing, brightness mapping, send throttling, local cache of rooms |
| Garmin Connect Mobile | Phone | Transparent HTTPS proxy for the watch over Bluetooth. No custom code. |
| Relay | Cloudflare Worker + KV | Authenticates the watch, holds Hue tokens, refreshes them, joins and trims Hue responses, rate-limits commands |
| Hue Remote API | Hue cloud (`api.meethue.com`) | Forwards CLIP v2 calls to the bridge over the internet |
| Hue Bridge | Home network | Applies commands to lights over Zigbee |

### Why a relay

- **Certificates.** Web requests from the watch require HTTPS with a publicly trusted certificate. The bridge’s local certificate is not one.
- **Tokens.** Hue cloud access tokens expire and must be refreshed with a client secret. That logic and that secret stay off the watch.
- **Payload size.** The watch has little memory for JSON. Hue’s room and scene lists are verbose; the relay returns a few short fields per item.
- **Fewer round trips.** Listing rooms with their state takes two Hue calls. The relay makes both and returns one response.

### Dim gesture, end to end

1. User presses START on the dimmer screen. The watch records the arm’s current tilt and the room’s current brightness.
2. Every 50 ms the watch reads the accelerometer, computes tilt, and redraws the brightness arc. Nothing is sent yet.
3. When the target has moved 3 points or more and no request is in flight, the watch sends `POST /v1/rooms/{id}/state` with the new brightness.
4. The phone forwards the request to the relay. The relay checks the device key and calls Hue: `PUT /route/clip/v2/resource/grouped_light/{rid}` with a 400 ms transition.
5. The Hue cloud passes the command to the bridge, and the lights fade to the level.
6. The relay returns `{"ok":true}`. If the target has moved again, the watch sends the newest value. Only one request is ever in flight, so commands cannot arrive out of order.
7. The arm holds still for 1.2 seconds. The watch locks, vibrates twice, and sends the final value if it differs from the last one sent.

### Latency budget

| Hop | Typical | Notes |
|---|---|---|
| Watch to phone (Bluetooth) | 200 to 600 ms | Largest and most variable hop |
| Phone to relay | 50 to 150 ms | Mobile or home network |
| Relay to Hue cloud to bridge | 200 to 500 ms | Two internet hops |
| Light transition | 400 ms | Deliberate fade to hide stepping |
| Total, arm stops to light settled | About 1 to 2 s | Estimates. Measure in work package 0. |

## Watch app screens and interaction

The app has five screens: Rooms, Dimmer, Actions, Scenes and Warmth. Dimmer is the only custom-drawn screen; the rest use the native `Menu2` so they inherit Garmin’s scrolling, touch and button behaviour.

```mermaid
flowchart LR
    Rooms -->|select room| Dimmer
    Dimmer -->|hold UP| Actions
    Actions --> Scenes
    Actions --> Warmth
    Actions -->|Switch room| Rooms
```

The wireframes show layout only. On the watch the background is black, text is white, and the engaged arc is amber.

### Display targets

| Model | Screen | Resolution | Notes |
|---|---|---|---|
| Fenix 8 47 mm and 51 mm AMOLED | Round | 454 x 454 | Primary target. All pixel values below are for this size. |
| Fenix 8 43 mm AMOLED | Round | 416 x 416 | Scale every value by 0.916 |
| Fenix 8 Solar 47 mm / 51 mm (MIP) | Round | 260 x 260 / 280 x 280 | Secondary. Use white instead of amber if contrast is poor. |

All layout is computed from the screen diameter `D` at runtime, never hardcoded, so one build serves every size. Confirm resolutions against the SDK’s device files.

### Navigation

- Launch with a cached last room: open Dimmer for that room immediately, and refresh its state in the background.
- Launch with no last room: open Rooms.
- Dimmer to Actions: hold UP (the MENU button) or swipe up.
- Actions to Scenes, Warmth or Rooms: select the item.
- BACK always goes one level up. BACK on Dimmer (idle) exits the app.

### Screen 1: Rooms

Native `Menu2`, title “Rooms”.

- One item per Hue room, sorted with the last-used room first, then alphabetical.
- Label: room name. Sublabel: `On · 62%` or `Off`.
- Shown instantly from cache. A refresh runs on open and updates sublabels in place.
- First run, no cache: a progress view with the text “Loading rooms”.
- Zero rooms returned: a single disabled item “No rooms found” with sublabel “Check the Hue app”.
- Selecting a room saves it as last-used and pushes Dimmer.

### Screen 2: Dimmer

Custom view on a black background. Coordinates assume `D = 454` with the origin at top-left.

| Element | Position and size | Content and style |
|---|---|---|
| Brightness arc track | Centre (227, 227), radius 205, stroke 18 | 270 degree sweep from 7:30 clockwise to 4:30, leaving the bottom open. Dark grey `0x2A2A2A`. |
| Brightness arc fill | Same geometry | Starts at 7:30 and covers `level` percent of the sweep. Light grey `0xAAAAAA` when idle, amber `0xFFAA00` when engaged. Round end cap. |
| Room name | Centred, y = 120 | `FONT_SMALL`, white. Truncate with an ellipsis past 14 characters. |
| Level number | Centred, y = 215 | Largest number font (`FONT_NUMBER_THAI_HOT`), white. Shows 1 to 100, or the word “Off” in `FONT_LARGE`. |
| Percent sign | Right of the number, baseline-aligned | `FONT_TINY`, grey `0xAAAAAA`. Hidden when off. |
| Status line | Centred, y = 305 | `FONT_XTINY`, grey. Text depends on state (see below). |
| Sync dot | Centred, y = 345, radius 7 | Hollow grey: idle. Amber: request in flight. Green for 1 s: confirmed. Red: last send failed. |
| START hint | On the bezel at the 2 o’clock position | A short amber tick, 4 x 26, pointing at the START button. Hidden while engaged. |

Status line text by state:

| State | Status line | Arc colour |
|---|---|---|
| Idle, lights on | Press START to dim | Light grey |
| Idle, lights off | Press START to turn on | Empty track |
| Engaged | Raise or lower arm | Amber |
| Locking (arm still) | Hold to lock | Amber, pulsing once |
| Just locked | Locked | Light grey |
| Offline or error | Short reason, for example “Phone not connected” | Light grey, sync dot red |

### Dimmer controls

| Input | Idle | Engaged |
|---|---|---|
| START press, or tap screen centre | Engage | Lock now at the current level |
| BACK | Exit to Rooms, or exit app if Rooms was skipped | Cancel: restore the level from before engaging and send it if anything was sent |
| UP / DOWN press | Step brightness up or down by 10 and send | Ignored |
| UP hold (MENU), or swipe up | Open Actions | Ignored |
| LIGHT | System backlight (unchanged) | Same |

The UP and DOWN steps give a no-gesture fallback and make the app usable when the gesture misbehaves.

### Haptics

| Event | Vibration |
|---|---|
| Engage | One pulse, 50 ms, 50% duty |
| Level reaches 1 or 100 | One pulse, 25 ms, 100% duty. At most once per second. |
| Lock | Two pulses, 50 ms each, 80 ms apart |
| Cancel | One pulse, 150 ms |
| Send failed | One pulse, 300 ms |

### Screen 3: Actions

Native `Menu2`, title is the room name.

| Item | Sublabel | Behaviour |
|---|---|---|
| Turn off / Turn on | Current state | Toggles the room, shows a native toast, returns to Dimmer |
| Scenes | Number of scenes | Pushes Scenes |
| Warmth | Current preset if known | Pushes Warmth. Hidden when the room has no colour-temperature lights. |
| Switch room | Current room name | Pushes Rooms |
| Sensitivity | Low / Medium / High | Cycles on select. Sets how much arm travel covers the full range. |
| Calibrate wrist | Left / Right | Runs the 2-step calibration described in the gesture section |
| About | App version | Shows relay health and the last error code |

### Screen 4: Scenes

Native `Menu2`, title “Scenes”. One item per scene in the current room, alphabetical. Selecting a scene recalls it, shows the toast “Scene set”, and pops back to Dimmer, which then refreshes the room state. The list is fetched on open and cached per room.

### Screen 5: Warmth

Native `Menu2`, title “Warmth”. Five fixed presets:

| Preset | Colour temperature | Hue `mirek` value |
|---|---|---|
| Candle | 2200 K | 455 |
| Warm | 2700 K | 370 |
| Neutral | 4000 K | 250 |
| Cool | 5000 K | 200 |
| Daylight | 6500 K | 153 |

Selecting a preset sends it, shows the toast with the preset name, and pops back to Dimmer.

### Visual rules

- Black background everywhere. On AMOLED this saves power and avoids burn-in.
- Two accent colours only: amber for “engaged or sending”, green and red for the sync dot.
- No custom fonts or bitmaps in version 1. Everything is drawn with native fonts and primitives to keep memory low.
- Redraw only on change: at 20 Hz while engaged, on events otherwise.

## Gesture engine

Brightness follows the forearm’s tilt angle, measured from gravity, relative to where the arm was when the dimmer was engaged. The engine is a pure module: accelerometer samples in, a level from 1 to 100 and lock events out. It makes no network calls and draws nothing.

### Sensing

- **Source.** Poll `Sensor.getInfo().accel` from a repeating 50 ms `Timer` (20 Hz). The value is a 3-element array in milli-g, device axes x, y, z.
- **Fallback.** `Sensor.registerSensorDataListener` at 25 Hz delivers samples in batches no shorter than 1 second, which is too laggy to drive the display. Use it only if polling proves unreliable on the device.
- **Active window.** The timer runs only while engaged. Idle screens sample nothing, so battery cost is limited to the seconds spent dimming.

### From acceleration to tilt

1. Smooth each axis with an exponential moving average, factor 0.3 per sample (time constant about 140 ms).
2. Compute the magnitude of the smoothed vector. If it differs from 1000 milli-g by more than 200, the arm is accelerating: skip the sample and keep the previous tilt.
3. Take the component along the forearm axis, with the sign set by calibration so that a raised hand is positive.
4. Tilt in degrees is `asin(component / magnitude)`, clamped to -90..90. Hanging straight down is -90, level is 0, pointing straight up is +90.

The forearm axis is expected to be the watch’s x axis (through 3 and 9 o’clock), with the sign depending on which wrist wears the watch. Calibration removes the guesswork.

### Calibration

A 2-step flow run from Actions, and automatically on first launch:

1. “Let your arm hang. Press START.” Record the smoothed gravity vector.
2. “Hold your forearm level. Press START.” Record it again.

The axis whose value changed most between the two steps is the forearm axis. Its sign is chosen so step 1 reads negative. Store the axis index and sign. If the largest change is under 500 milli-g, show “Try again” and restart.

### Mapping tilt to brightness

At engage, record the starting tilt `t0` and the starting level `b0` (the room’s current brightness, or its last known brightness if the room is off).

`level = clamp(round(b0 + (tilt - t0) * 100 / range), 1, 100)`

`range` is the arm travel in degrees that covers the full 0 to 100 span, set by the Sensitivity option:

| Sensitivity | Range | Feel |
|---|---|---|
| Low | 90 degrees | Large sweeps, finest control |
| Medium (default) | 60 degrees | Hanging-to-level covers more than the full span |
| High | 40 degrees | Small wrist lifts |

The level never goes below 1. Hue treats brightness 0 as its minimum, not as off, so turning off is always an explicit action in Actions. If the room is off when the user engages, the first command also turns it on.

Apply 1 point of hysteresis to the displayed level: change the shown number only when the unrounded value has moved at least 0.75 from it. This stops the number flickering between two values.

### Dimmer state machine

| State | Enters when | Does | Leaves when |
|---|---|---|---|
| Idle | App opens Dimmer; after Locked or Cancelled | Shows last known level. No sampling. | START pressed: go to Engaged |
| Engaged | START pressed | Samples at 20 Hz, updates level, feeds the send scheduler | Arm still: Locked. START: Locked. BACK: Cancelled. 15 s elapsed: Locked. |
| Locked | See above | Stops sampling, double vibration, sends the final level, shows “Locked” for 1.5 s | Automatically to Idle |
| Cancelled | BACK while engaged | Stops sampling, restores `b0`, sends `b0` if any command went out | Automatically to Idle |

“Arm still” means the smoothed tilt stayed within a 4 degree band for the last 1.2 seconds. The check is disabled for the first 0.8 seconds after engaging so the user has time to start moving.

### Send scheduler

The scheduler sits between the gesture engine and the network client and decides when a level is worth sending.

- **Single flight.** At most one state request is in flight. This guarantees ordering without sequence numbers.
- **Minimum change.** While engaged, send only when the level differs from the last sent level by 3 or more.
- **Minimum spacing.** Start a new request no sooner than 700 ms after the previous one started.
- **Latest wins.** When a request completes, send the newest level if it qualifies. Intermediate levels are dropped.
- **Final send.** On Locked, send the final level whenever it differs from the last acknowledged level, ignoring the 3-point rule. If a request is in flight, send as soon as it returns.
- **Failure.** A failed intermediate send is dropped silently, with the sync dot turning red. A failed final send is retried once after 1 second, then reported.

### Tunable constants

Keep every value below in one constants module so tuning never touches logic.

| Constant | Start value | Purpose |
|---|---|---|
| Sample interval | 50 ms | Display smoothness |
| Smoothing factor | 0.3 | Jitter versus lag |
| Motion rejection band | 200 milli-g | Ignore samples taken while the arm accelerates |
| Range (Low / Medium / High) | 90 / 60 / 40 degrees | Sensitivity |
| Stillness band | 4 degrees | Lock detection |
| Stillness time | 1.2 s | Lock detection |
| Lock grace period | 0.8 s | Time to start moving after engaging |
| Engage timeout | 15 s | Safety stop |
| Minimum send change | 3 points | Fewer requests |
| Minimum send spacing | 700 ms | Stays under Hue’s group command guidance |
| Light transition | 400 ms | Blends steps into a ramp |

## Relay service

The relay is a single Cloudflare Worker with one KV namespace. It exposes six JSON endpoints to the watch and two browser endpoints for one-time setup. It is stateless apart from KV.

### Conventions

- Base URL: `https://<worker-name>.<account>.workers.dev`. All watch endpoints are under `/v1`.
- Auth: every `/v1` request carries `Authorization: Bearer <DEVICE_KEY>`. A missing or wrong key returns 401.
- Bodies: JSON in, JSON out, `Content-Type: application/json`.
- Keys are short on purpose. The watch parses responses into dictionaries held in limited memory.
- Size limits: target under 1 KB per response, hard cap 4 KB. The scenes list is truncated to 20 items.
- Room ids are Hue room UUIDs. The relay maps each to its `grouped_light` id internally.

### Endpoints

| Method and path | Purpose | Hue calls made |
|---|---|---|
| `GET /v1/rooms` | List rooms with current state | `GET room`, `GET grouped_light`, `GET light` (for warmth support; cached) |
| `GET /v1/rooms/{id}` | One room's current state | `GET grouped_light/{rid}` |
| `POST /v1/rooms/{id}/state` | Set on/off, brightness, warmth | `PUT grouped_light/{rid}` |
| `GET /v1/rooms/{id}/scenes` | List the room's scenes | `GET scene`, filtered by room (cached) |
| `POST /v1/scenes/{id}/recall` | Activate a scene | `PUT scene/{id}` |
| `GET /v1/health` | Relay and token status | None |

### Response and request shapes

`GET /v1/rooms`

```json
{"rooms":[
  {"id":"<room uuid>","n":"Living room","on":true,"b":62,"ct":true},
  {"id":"<room uuid>","n":"Office","on":false,"b":40,"ct":false}
]}
```

| Field | Type | Meaning |
|---|---|---|
| `id` | string | Hue room id |
| `n` | string | Room name, truncated to 24 characters |
| `on` | boolean | Any light in the room is on |
| `b` | integer 1 to 100 | Room brightness, rounded. Last brightness when off. |
| `ct` | boolean | Room has at least one light that supports colour temperature |

`GET /v1/rooms/{id}`

```json
{"on":true,"b":62}
```

`POST /v1/rooms/{id}/state` request. Every field is optional, but at least one of `on`, `b`, `ct` must be present.

```json
{"on":true,"b":62,"ct":370,"tms":400}
```

| Field | Type | Meaning |
|---|---|---|
| `on` | boolean | Turn the room on or off |
| `b` | integer 1 to 100 | Target brightness. Values under 1 are raised to 1. |
| `ct` | integer 153 to 500 | Colour temperature in mirek |
| `tms` | integer 0 to 2000 | Transition time in milliseconds. Default 400. |

Response: `{"ok":true}`.

`GET /v1/rooms/{id}/scenes`

```json
{"scenes":[{"id":"<scene uuid>","n":"Relax"},{"id":"<scene uuid>","n":"Concentrate"}]}
```

`POST /v1/scenes/{id}/recall` has an empty body and returns `{"ok":true}`.

`GET /v1/health`

```json
{"ok":true,"linked":true,"access_exp":1798761600,"refresh_exp":1806537600}
```

### Errors

Every error has the same shape: `{"ok":false,"err":"<code>"}` with a matching HTTP status.

| HTTP status | `err` | Meaning | Watch behaviour |
|---|---|---|---|
| 400 | `bad_request` | Malformed body or out-of-range value | Log, show "App error" |
| 401 | `bad_key` | Device key missing or wrong | Show "Relay key rejected" |
| 404 | `not_found` | Unknown room or scene | Refresh the room list |
| 429 | `slow_down` | Commands arriving too fast | Drop the send, try the next level |
| 502 | `hue_error` | Hue returned an error, or the bridge is offline | Show "Hue unreachable" |
| 503 | `reauth` | Refresh token expired or revoked | Show "Re-link Hue" |
| 504 | `hue_timeout` | Hue did not answer within 5 s | Retry once if it was a final send |

### Token handling

- Tokens live in KV under one key: access token, refresh token and both expiry times.
- Before each Hue call, if the access token expires within 5 minutes, refresh it first.
- A daily cron trigger refreshes the tokens whenever the access token expires within 48 hours. This keeps the refresh token from lapsing during weeks of no use.
- On a 401 from Hue, refresh once and retry the call once. If the refresh fails, return 503 `reauth`.
- Read expiry times from Hue's token response. Do not hardcode lifetimes.

### KV layout

| Key | Value | Expiry |
|---|---|---|
| `hue:tokens` | Access token, refresh token, expiry times | None |
| `hue:appkey` | The Hue application key (bridge username) | None |
| `cache:rooms` | Room id to name, `grouped_light` id and warmth support | 10 minutes |
| `cache:scenes:<room id>` | Scene ids and names | 10 minutes |

Room state (`on`, `b`) is never cached. It is always read live.

### Setup endpoints

| Path | Purpose |
|---|---|
| `GET /setup?key=<SETUP_KEY>` | Redirects the browser to Hue's authorize page with a random `state` value stored in KV for 10 minutes |
| `GET /oauth/callback?code=...&state=...` | Verifies `state`, exchanges the code for tokens, creates the application key, stores both, and shows "Linked" |

### Security

- `DEVICE_KEY` and `SETUP_KEY` are separate 32-byte random values stored as Worker secrets, alongside the Hue client id and secret.
- The device key is compiled into the watch app from a resource file that is excluded from version control.
- The relay accepts HTTPS only and sends no CORS headers. No browser needs the `/v1` endpoints.
- Rate limit: best effort, at most one state command per room every 300 ms per Worker instance. Excess requests return 429.
- Logs record the path, status and duration. They never record tokens or keys.

## Hue cloud integration

The relay uses the Hue Remote API: the bridge’s CLIP v2 interface reached through `api.meethue.com` with OAuth 2. Access needs a free Hue developer account and a registered “Remote Hue API app”. Details marked “verify” come from third-party documentation and should be checked against Hue’s developer portal, which requires a login.

### One-time linking

1. **Authorize.** Send the browser to `https://api.meethue.com/v2/oauth2/authorize?client_id=<id>&response_type=code&state=<random>`. The user signs in to their Hue account and approves.
2. **Exchange.** Hue redirects to the relay’s callback with a `code`. The relay posts to `https://api.meethue.com/v2/oauth2/token` with `grant_type=authorization_code` and the code, authenticating with the client id and secret (HTTP Basic). The response holds an access token, a refresh token and their lifetimes.
3. **Create the application key.** With the access token as a Bearer header: `PUT https://api.meethue.com/route/api/0/config` with body `{"linkbutton":true}`, then `POST https://api.meethue.com/route/api` with body `{"devicetype":"hue-gesture-dimmer#relay"}`. The response contains a `username`, which is the application key. Verify this step.
4. **Store.** Save the tokens and the application key in KV.

Refreshing uses the same token endpoint with `grant_type=refresh_token`. Each refresh returns a new refresh token, which replaces the stored one.

### Calling the API

- Base URL: `https://api.meethue.com/route/clip/v2`
- Headers on every call: `Authorization: Bearer <access token>` and `hue-application-key: <application key>`
- Responses are wrapped as `{"errors":[],"data":[...]}`. Treat a non-empty `errors` array as a failure even with HTTP 200.

### Resources used

| Resource | Call | Fields read or written |
|---|---|---|
| Rooms | `GET /resource/room` | `id`, `metadata.name`, `children[]` (device references), `services[]` where `rtype` is `grouped_light` gives the group id |
| Group state | `GET /resource/grouped_light` or `/resource/grouped_light/{rid}` | `on.on`, `dimming.brightness` |
| Lights | `GET /resource/light` | `owner.rid` (the device), presence of `color_temperature`. Used only to work out warmth support per room. |
| Scenes | `GET /resource/scene` | `id`, `metadata.name`, `group.rid` (the room it belongs to) |
| Set group state | `PUT /resource/grouped_light/{rid}` | Body below |
| Recall scene | `PUT /resource/scene/{id}` | Body `{"recall":{"action":"active"}}` |

Body for setting group state. Include only the parts being changed:

```json
{
  "on": {"on": true},
  "dimming": {"brightness": 62},
  "color_temperature": {"mirek": 370},
  "dynamics": {"duration": 400}
}
```

### Behaviours to design around

- **Brightness floor.** `dimming.brightness` is a percentage, and its lowest value is the light’s minimum, not off. Off is `on.on = false`.
- **Brightness when off.** A group that is off still reports its last brightness. The relay passes it through as `b`.
- **Group command rate.** Hue’s guidance for the bridge has long been about one group command per second. The watch’s 700 ms spacing plus network time keeps the app at or under that. Verify the current figure and any Remote API quota.
- **Mixed rooms.** A room can contain lights without dimming or colour temperature. Hue applies each property to the lights that support it and ignores the rest.
- **Zones.** Hue zones work the same way as rooms (`GET /resource/zone`). Version 1 lists rooms only; adding zones is a relay-only change.

### References

- [Hue API v2 documentation](https://developers.meethue.com/develop/hue-api-v2/) (login required)
- [Hue remote authentication guide](https://developers.meethue.com/develop/hue-api/remote-authentication-oauth/) (login required)
- [Add a Remote Hue API app](https://developers.meethue.com/add-new-hue-remote-api-app/)
- [node-hue-api remote API notes](https://github.com/peter-murray/node-hue-api/blob/typescript/docs/remoteApi.md): third-party description of the token flow
- [OpenHue API specification](https://github.com/link-/openhue-api): community OpenAPI description of CLIP v2 resources

## Watch app internals

The app is a Connect IQ device app (manifest type `watch-app`) written in Monkey C with strict type checking, split into small modules with one-way dependencies: views depend on services, services never depend on views.

### Manifest

| Setting | Value |
|---|---|
| App type | `watch-app` |
| Minimum API level | 5.0.0 |
| Products | `fenix847mm` (primary), `fenix843mm`, `fenix8solar47mm`, `fenix8solar51mm`. Confirm ids in the SDK Manager. |
| Permissions | `Communications`, `Sensor` |
| Languages | English only |
| Type check level | Strict (`-l 3`) |

### Modules

| Module | Kind | Responsibility | Depends on |
|---|---|---|---|
| `App` | `AppBase` | Startup, picks the initial view, owns the shared service instances | All services |
| `RoomsMenu` + delegate | `Menu2` | Room list, refresh, selection | `HueClient`, `Store` |
| `DimmerView` | `View` | Draws the arc, number, status line, sync dot | `DimmerController` |
| `DimmerDelegate` | `BehaviorDelegate` | Maps buttons, taps and swipes to controller calls | `DimmerController` |
| `DimmerController` | Plain class | The dimmer state machine. Owns the sample timer. Connects engine, scheduler and view. | `GestureEngine`, `SendScheduler`, `Haptics` |
| `GestureEngine` | Plain class | Samples to tilt to level, stillness detection, calibration maths | `Store` (calibration, sensitivity) |
| `SendScheduler` | Plain class | Single-flight, spacing, latest-wins and final-send rules | `HueClient` |
| `HueClient` | Plain class | All relay calls. Wraps `Communications.makeWebRequest`, maps response codes to app errors. | `Store` (nothing else) |
| `ActionsMenu`, `ScenesMenu`, `WarmthMenu` | `Menu2` | The three menus and their delegates | `HueClient`, `Store` |
| `Store` | Module | Typed wrapper over `Application.Storage` | None |
| `Haptics` | Module | Named vibration patterns over `Attention.vibrate` | None |
| `Config` | Module | Tunable constants, relay base URL, device key | None |

`GestureEngine` and `SendScheduler` take time and samples as arguments instead of reading clocks or sensors themselves. That makes them unit-testable in the simulator with recorded data.

### Network client

- One method per relay endpoint, each taking a callback that receives either a result or an app error.
- Requests use `Communications.makeWebRequest` with the `Authorization` header, JSON request content type for POSTs, and JSON response type.
- The client keeps at most one request outstanding per category (state commands, reads). The platform queues few requests, and stacking them causes `BLE_QUEUE_FULL` errors.
- No timeouts are configurable. A request that hangs is treated as failed when its callback reports a negative code.

Response code mapping:

| Code from `makeWebRequest` | Meaning | App error |
|---|---|---|
| 200 | Success | None |
| -104 | Phone not connected over Bluetooth | `NO_PHONE` |
| -2, -3, -300 | Bluetooth or network timeout | `TIMEOUT` |
| -101 | Too many queued requests | `BUSY` (drop and continue) |
| -400, -402, -403 | Response invalid, too large, or out of memory | `BAD_RESPONSE` |
| 401, 404, 429, 502, 503, 504 | Relay errors, as defined in the relay section | Mapped from `err` |
| Anything else | Unknown | `UNKNOWN`, with the code shown in About |

### Stored data

All persisted through `Application.Storage`.

| Key | Type | Content |
|---|---|---|
| `rooms` | Array of dictionaries | Last room list as returned by the relay |
| `lastRoom` | String | Id of the last-used room |
| `axis` | Number 0 to 2 | Calibrated forearm axis |
| `sign` | Number, 1 or -1 | Calibrated direction |
| `sens` | Number 0 to 2 | Sensitivity: Low, Medium, High |
| `scenes:<room id>` | Array of dictionaries | Cached scene list |
| `lastErr` | Number | Last response code, for About |

### Platform constraints to respect

- **Timers.** Connect IQ allows only a few concurrent timers (three on most devices). The app uses one for sampling and one shared one-shot for UI delays.
- **Memory.** Keep peak usage well under the device’s app limit. Parse only the small relay responses, hold no bitmaps, and release menu objects when popped.
- **Screen timeout.** The display may dim during a long engage. Sampling continues regardless, and haptics confirm the lock.
- **Secrets.** The relay URL and device key live in a resource file listed in `.gitignore`, with a checked-in example file beside it.

### Launching quickly

The app appears in the watch’s app list. Assigning it to a hot key (for example, hold BACK and START) in the watch’s own settings makes it reachable in one gesture. That is a user setting, not something the app controls.

## Errors and edge cases

The rule for every failure: the watch display stays truthful about what the lights are doing, and the user is never left in the Engaged state without feedback.

| Situation | Detection | Behaviour |
|---|---|---|
| Phone out of range or Bluetooth off | Response code -104 | Status line “Phone not connected”. START still engages so the gesture can be tried, but the sync dot stays red and the level reverts on lock. |
| No internet on the phone | Timeout codes | Status line “No connection”. Final sends retry once. |
| Relay key wrong | 401 `bad_key` | Full-screen message “Relay key rejected”. No retries. |
| Hue link expired | 503 `reauth` | Full-screen message “Re-link Hue” with the relay’s `/setup` path. |
| Bridge offline or Hue outage | 502 or 504 | Status line “Hue unreachable”. Level reverts to the last confirmed value. |
| Final send fails after retry | Any error on the retry | Long vibration. The arc animates back to the last confirmed level so the display matches the lights. |
| Room deleted or renamed in the Hue app | 404 on a room call | Drop the cached room, open Rooms, refresh. |
| Lights changed elsewhere (wall switch, Hue app, Alexa) | Not detectable in real time | Dimmer refreshes room state each time it becomes visible and each time the user engages. |
| Room is off when the user engages | `on` is false in state | First command includes `on: true`. Level starts from the last brightness. |
| Arm already at a limit | Level clamps at 1 or 100 | Limit vibration, at most once per second. Moving back the other way responds immediately from the clamped value. |
| Violent motion while engaged | Acceleration magnitude outside the rejection band | Samples skipped. Level holds. |
| User walks while engaged | Periodic acceleration | Smoothing absorbs most of it. Stillness lock may take longer; START locks manually. |
| Engage left running | 15 s timer | Auto-lock with the normal lock feedback. |
| App exits while engaged | `onHide` or `onStop` | Treat as Cancel: stop the timer, do not send. |
| Response too large | Codes -402 or -403 | Show “Too many rooms”. The relay must truncate; this indicates a relay bug. |
| First launch, never calibrated | No `axis` in storage | Run calibration before the first Dimmer session. |
| Calibration looks wrong (arm up dims) | User observation | Re-run Calibrate wrist from Actions. |

### Deliberate limits in version 1

- The watch does not poll for state while idle. A stale level can show until the next refresh.
- Brightness is per room. Individual lights keep their relative levels only as far as Hue’s group dimming preserves them.
- One Hue account and one bridge. A second bridge on the account is ignored.

## Setup and deployment

Setup has three parts, done once and in this order: Hue developer registration, relay deployment and linking, then the watch build and sideload.

### Accounts and tools needed

| Item | Used for | Cost |
|---|---|---|
| Hue account with the bridge linked and remote access on | The lights | Existing |
| Hue developer account | Registering the Remote API app | Free |
| Cloudflare account | Worker and KV | Free tier |
| Node.js and Wrangler CLI | Deploying the relay | Free |
| Connect IQ SDK Manager, current SDK (8.x), Fenix 8 device files | Building the watch app | Free |
| VS Code with the Monkey C extension | Build, simulator, debugging | Free |
| Garmin developer key | Signing the build | Generated locally |
| USB cable for the watch | Sideloading | Existing |

### Part 1: Hue developer registration

1. Sign up at `developers.meethue.com` with any email.
2. Open the [Add new Hue Remote API app](https://developers.meethue.com/add-new-hue-remote-api-app/) page.
3. Enter an app name and description, and set the callback URL to `https://<worker host>/oauth/callback`. Deploy the Worker once first if the host name is not yet known.
4. Submit, then record the app id, client id and client secret.

### Part 2: Relay

1. Create the Worker project and a KV namespace, and bind the namespace in the Wrangler config.
2. Generate two random 32-byte hex values: the device key and the setup key.
3. Store four Worker secrets: Hue client id, Hue client secret, device key, setup key.
4. Add a daily cron trigger for token refresh.
5. Deploy.
6. In a browser, open `/setup?key=<setup key>`, sign in to Hue, and approve. The page should end on “Linked”.
7. Check from a terminal: `GET /v1/health` with the device key returns `linked: true`, and `GET /v1/rooms` lists the real rooms.
8. Send one `POST /v1/rooms/{id}/state` by hand and watch the lights change.

### Part 3: Watch app

1. Install the SDK and the Fenix 8 device files through the SDK Manager. Generate a developer key.
2. Copy the example secrets resource file, and fill in the relay base URL and device key.
3. Build and run in the simulator for `fenix847mm`. Keep the simulator’s “Use Device HTTPS Requirements” option on so it behaves like the watch.
4. Build a release `.prg` for the device.
5. Connect the watch by USB and copy the `.prg` into the `GARMIN/APPS` folder. Windows mounts the watch directly; macOS needs an MTP file-transfer tool.
6. Unplug. The app appears in the watch’s app list.
7. Open it with the phone nearby and Garmin Connect running. Complete wrist calibration.
8. Optional: assign the app to a hot key in the watch settings.

### Updating

- Relay: redeploy. Tokens persist in KV, so no re-linking.
- Watch: copy a new `.prg` with the same file name over the old one. Stored settings and calibration persist as long as the app id in the manifest is unchanged.
- Re-linking Hue: open `/setup` again. Needed only if the refresh token lapses or access is revoked in the Hue account.

## Build plan

The work splits into seven packages. WP0 and WP1 have no dependencies and can start in parallel; the relay contract in this document is the interface between the relay agent and the watch agents.

| Package | Scope | Depends on | Done when |
|---|---|---|---|
| WP0: Device spike | A throwaway watch app that shows live tilt, logs accelerometer polling rate, and times one web request round trip | None | The open questions on polling rate, axis convention and latency are answered with numbers from the real watch |
| WP1: Relay | The Worker: setup flow, token storage and refresh, all six `/v1` endpoints, error mapping, caches | Hue developer app | Every endpoint passes its contract test against the real bridge. Tokens survive a forced refresh. |
| WP2: Watch shell | Project, manifest, `Config`, `Store`, `HueClient`, Rooms menu, navigation to an empty Dimmer | WP1 contract (a mock is enough) | Rooms list loads from the relay on the watch and from cache when offline |
| WP3: Gesture engine | `GestureEngine`, calibration maths, stillness detection, unit tests with recorded samples | WP0 findings | Tests pass for: tilt up raises level, clamp at limits, motion rejection, lock after 1.2 s still, no lock in the grace period |
| WP4: Dimmer | `DimmerView`, `DimmerDelegate`, `DimmerController`, `SendScheduler`, `Haptics`, calibration screens | WP2, WP3 | Acceptance tests 1 to 6 below pass on the watch |
| WP5: Actions | Actions, Scenes and Warmth menus, on/off toggle, sensitivity, About | WP2 | Acceptance tests 7 to 9 pass |
| WP6: Hardening | Every row of the errors table, memory check, battery check, tuning of constants | WP4, WP5 | Acceptance tests 10 to 12 pass. Peak memory under 60% of the device limit. |

### Acceptance tests

1. Opening the app with a saved room shows the Dimmer with the correct level within 3 seconds.
2. Pressing START and raising the forearm 30 degrees at Medium sensitivity raises the level by 50, plus or minus 5.
3. The on-watch arc follows the arm with no visible stutter.
4. Holding still locks within 1.5 seconds, with a double vibration, and the lights settle at the displayed level within 2.5 seconds.
5. A 3-second sweep from low to high produces no more than 5 state requests.
6. BACK while engaged returns the lights to their starting level.
7. Turn off and Turn on work from Actions and update the Dimmer screen.
8. Recalling a scene changes the lights and the Dimmer shows the new level after returning.
9. Each warmth preset visibly changes colour temperature in a room that supports it. The item is hidden in a room that does not.
10. With the phone’s Bluetooth off, engaging shows “Phone not connected” and locking reverts the display.
11. With the relay’s Hue link removed, the watch shows “Re-link Hue”.
12. Wearing the watch normally for a day with the app closed causes no light changes and no measurable battery difference.

### Suggested agent split

- **Relay agent:** WP1. Needs the relay, Hue and setup sections.
- **Watch platform agent:** WP0, WP2, WP5. Needs the screens, internals and relay sections.
- **Gesture agent:** WP3, then WP4 with the platform agent. Needs the gesture and screens sections.
- **Test agent:** contract tests for WP1, recorded-sample tests for WP3, and the acceptance checklist.

### Later extensions

- Double-clap to toggle the room while the Dimmer is open, using the same relay.
- Wrist-twist to change warmth while engaged.
- Zones alongside rooms.
- A glance showing the last room and its level.

## Open questions and items to verify

Nothing below blocks starting. Items 1 to 4 are answered by WP0 on the real watch; items 5 to 7 by WP1 against the real Hue account.

| # | Question | Why it matters | Fallback if the answer is bad |
|---|---|---|---|
| 1 | Does polling `Sensor.getInfo().accel` on a 50 ms timer return fresh values at 20 Hz on the Fenix 8? | The display smoothness depends on it | Use the 25 Hz data listener with 1-second batches and interpolate the display; expect a laggier feel |
| 2 | Is the forearm axis the device x axis, and what is the sign on each wrist? | Default behaviour before calibration | None needed: calibration decides at runtime |
| 3 | What is the real round-trip time for one relay call from the watch? | Sets the 700 ms spacing and the 2.5 s acceptance target | Raise the spacing and the light transition time |
| 4 | Does the stillness lock feel right, or do users want to hold a button instead? | Core interaction | Add a hold-to-dim mode: engaged only while the screen is touched or START is held |
| 5 | Is the application-key creation step (link button over the Remote API) still current? | Setup cannot finish without an application key | Create the key once on the local network with the physical link button, and paste it into a Worker secret |
| 6 | What are the access and refresh token lifetimes, and does each refresh rotate the refresh token? | Cron schedule | Refresh more often |
| 7 | Does the Remote API apply a request quota to personal developer apps? | Heavy dimming sessions | Raise the minimum send change from 3 to 5 points |
| 8 | Do the Solar (MIP) models render the amber accent legibly? | Secondary targets | Use white for the engaged arc on those devices |
| 9 | Exact product ids and resolutions for each Fenix 8 variant | Manifest and layout | Read them from the SDK device files |

### Platform references

- [Connect IQ API documentation](https://developer.garmin.com/connect-iq/api-docs/)
- [Connect IQ sensors guide](https://developer.garmin.com/connect-iq/core-topics/sensors) for accelerometer access and high-frequency data
- [Toybox.Communications](https://developer.garmin.com/connect-iq/api-docs/Toybox/Communications.html) for web requests and response codes
- [Connect IQ SDK 8.2 announcement](https://forums.garmin.com/developer/connect-iq/b/news-announcements/posts/connect-iq-sdk-8-2-now-available) for the minimum SDK version for sideloading
- [Garmin forum thread on certificates](https://forums.garmin.com/developer/connect-iq/f/discussion/4775/comm-makewebrequest-problem-with-https) for why self-signed certificates fail
