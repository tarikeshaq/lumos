# Setup

A complete runbook, from nothing to Lumos on your wrist. You use your own
accounts throughout; nothing here is specific to the maintainer. See
[ADR 0002](adr/0002-relay-in-rust-on-cloudflare-workers.md) and the relay
section of the [spec](spec.md) for the design.

Parts, in order:

1. [Prerequisites](#prerequisites)
2. [Deploy the relay](#1-deploy-the-relay) (Cloudflare)
3. [Register a Hue Remote API app](#2-register-the-hue-remote-api-app)
4. [Link Hue](#3-link-hue)
5. [Smoke test](#4-smoke-test)
6. [Configure and build the watch app](#5-configure-the-watch-app)
7. [Sideload](#6-sideload-onto-the-watch)
8. [First run and calibration](#7-first-run-and-calibration)
9. [Updating](#updating)

## Prerequisites

- A Garmin watch with Connect IQ 5+ (built and tested on the Fenix 8 Solar
  51 mm; the manifest also lists the other Fenix 8 variants) and the Garmin
  Connect app on your phone, paired to the watch.
- A Philips Hue bridge with remote access on. In the Hue app this is the
  bridge's remote access setting ("Out of home control"); without it the Hue
  cloud cannot reach your bridge and the relay will not work.
- A free [Cloudflare](https://dash.cloudflare.com/sign-up) account.
- A Hue developer account (<https://developers.meethue.com>). This is a
  separate sign-up from your normal Hue account; use the same email if you
  like.
- Node.js (for `npx wrangler`).
- Rust (<https://rustup.rs>) with the wasm target:
  `rustup target add wasm32-unknown-unknown`.
- `worker-build`: `cargo install worker-build`. On Debian/Ubuntu it needs
  `pkg-config` and `libssl-dev`; without sudo, extract the `libssl-dev` deb
  and set `OPENSSL_DIR`, `OPENSSL_INCLUDE_DIR` and `OPENSSL_LIB_DIR`.
- The Connect IQ SDK and your Fenix 8 device files, installed with Garmin's
  SDK Manager (<https://developer.garmin.com/connect-iq/sdk/>; it needs a
  Garmin login).
- A Connect IQ developer key. If you do not have one:

  ```sh
  mkdir -p ~/.ciq/keys && cd ~/.ciq/keys
  openssl genrsa -out developer_key.pem 4096
  openssl pkcs8 -topk8 -inform PEM -outform DER -in developer_key.pem -out developer_key.der -nocrypt
  ```

  `scripts/ciq` reads `~/.ciq/keys/developer_key.der` (override with
  `CIQ_KEY`) and the newest SDK under `~/.Garmin/ConnectIQ/Sdks` (override
  with `CIQ_SDK`). Keep the key: apps signed with a different key are treated
  as a different app. `scripts/ciq` is a bash script, so on Windows run it
  from WSL.

All `wrangler` commands below run from `crates/lumos-relay-worker`.

## 1. Deploy the relay

### Log in and create your KV namespace

```sh
cd crates/lumos-relay-worker
npx wrangler login
npx wrangler kv namespace create LUMOS
```

`wrangler.toml` ships with the maintainer's namespace id. Replace the `id`
under `[[kv_namespaces]]` with the `id` the command printed. If you skip this
the deploy will fail, because that namespace belongs to another account.

### Generate keys

Two separate random keys. The device key goes into the watch's `secrets.xml`;
the setup key is only used once, to link Hue.

```sh
openssl rand -hex 32   # DEVICE_KEY
openssl rand -hex 32   # SETUP_KEY
```

### Set the secrets

Each command prompts for the value:

```sh
npx wrangler secret put DEVICE_KEY
npx wrangler secret put SETUP_KEY
npx wrangler secret put HUE_CLIENT_ID       # from step 2
npx wrangler secret put HUE_CLIENT_SECRET   # from step 2
```

You do not have the Hue values yet. Either deploy first and set them after
step 2 (wrangler may ask to create the Worker the first time you run
`secret put`; say yes), or enter placeholders now and overwrite them later.

Optional: `HUE_APP_KEY` skips application-key creation. Use it if the link
button step fails (spec open question 5): create a key on your local network
with the bridge's link button and put it here.

### Deploy

```sh
npx wrangler deploy
```

The build runs `worker-build --release`. The output shows your worker host,
`https://lumos-relay.<subdomain>.workers.dev`. The first time, wrangler asks
you to register a `workers.dev` subdomain for your account; that subdomain is
permanent per account, so pick one you are happy with. A brand-new subdomain
can take a few minutes to get its HTTPS certificate: if the browser or `curl`
shows a TLS error right after the first deploy, wait and retry. The daily
cron (`0 4 * * *`, token refresh) is registered by the same deploy.

## 2. Register the Hue Remote API app

1. Sign in at <https://developers.meethue.com> with your Hue developer
   account.
2. Open "Add new Hue Remote API app" and fill in the form.
3. Callback URL: `https://<worker host>/oauth/callback` (the exact host from
   your deploy).
4. Record the client id and client secret, then run
   `npx wrangler secret put HUE_CLIENT_ID` and
   `npx wrangler secret put HUE_CLIENT_SECRET`.

## 3. Link Hue

Open `https://<worker host>/setup?key=<SETUP_KEY>` in a browser, sign in with
your normal Hue account (not the developer account) and approve. The page
ends on "Linked". The link starts a flow that expires after 10 minutes, so
finish it in one go; if it expires, open the link again. Re-run this only if
the refresh token lapses or access is revoked.

## 4. Smoke test

```sh
H=https://<worker host>
K=<DEVICE_KEY>
curl -s -H "Authorization: Bearer $K" $H/v1/health
curl -s -H "Authorization: Bearer $K" $H/v1/rooms
curl -s -X POST -H "Authorization: Bearer $K" -d '{"b":30}' $H/v1/rooms/<room id>/state
```

Expect `"linked":true`, your real rooms (take a `<room id>` from that
response), and the lights dimming. A wrong key returns
`401 {"ok":false,"err":"bad_key"}`.

Logs: `npx wrangler tail`. They contain path, status and duration only.

## 5. Configure the watch app

`watch/secrets/secrets.xml` is gitignored. `scripts/ciq` creates it from
`secrets.example.xml` on the first build (pointing at the local dev relay);
create or edit it yourself with your relay URL and device key:

```xml
<strings>
    <string id="RelayUrl">https://lumos-relay.<subdomain>.workers.dev</string>
    <string id="DeviceKey"><your DEVICE_KEY></string>
</strings>
```

These are compiled into the `.prg`, so rebuild after changing them.

## 6. Sideload onto the watch

Build the release package:

```sh
scripts/ciq release        # -> watch/bin/lumos-release.prg
```

Pass a device id as a second argument for another Fenix 8 variant, for
example `scripts/ciq release fenix847mm`. The ids are in
`watch/manifest.xml`.

Then copy it to the watch:

- **Windows or macOS (manual).** Connect the watch by USB. It shows up as an
  MTP device (on macOS you need a tool such as OpenMTP). Open
  `GARMIN/Apps`, copy `lumos-release.prg` there and rename it to `LUMOS.PRG`.
  Use the same file name on every update so settings and calibration persist.
- **WSL.** With the watch plugged in and visible in Windows Explorer, run
  `scripts/sideload`. It builds the release, then copies it to
  `GARMIN\Apps\LUMOS.PRG` through the Windows shell. Use
  `scripts/sideload --no-build` to copy the existing build.

Unplug, then open Lumos from the watch's app list. Keep the phone nearby with
Garmin Connect running: the watch reaches the internet through it. You can
assign Lumos to a hot key in the watch settings.

## 7. First run and calibration

Calibration runs on first launch, so the app knows which watch axis points
along your forearm:

1. "Let your arm hang straight down." Press START and hold still.
2. "Raise your forearm level, watch face up." Press START and hold still.
3. A verify screen asks you to raise your arm and shows a bar. If the bar
   fills as the arm rises, press START to accept; if not, press BACK to redo.

Re-run it any time from Actions (hold UP) with "Calibrate wrist", for example
after changing wrists or if raising your arm dims the lights.

## Local development

For work on the app without a deployed relay, see "Local development" in the
[README](../README.md#local-development). A native build of the same relay
core runs with an in-memory KV and a fake Hue (three rooms: Living room,
Office, Bedroom, each with scenes). It is pre-linked and accepts device key
`dev`, which is what `watch/secrets/secrets.example.xml` uses with
`http://localhost:8787`.

```sh
cargo run -p lumos-relay-dev                         # 127.0.0.1:8787
cargo run -p lumos-relay-dev -- --addr 0.0.0.0:9000  # or LUMOS_DEV_ADDR
```

Every command the watch sends is printed as `[hue] ...`. State resets on
restart.

```sh
H='Authorization: Bearer dev'
curl -s -H "$H" localhost:8787/v1/rooms
curl -s -H "$H" -X POST -d '{"b":30}' localhost:8787/v1/rooms/room-living/state
curl -s -H "$H" localhost:8787/v1/rooms/room-living
curl -s -H "$H" localhost:8787/v1/rooms/room-living/scenes
curl -s -H "$H" -X POST localhost:8787/v1/scenes/scene-living-relax/recall
```

### Simulator

```sh
cargo run -p lumos-relay-dev &        # fake Hue on http://127.0.0.1:8787, key "dev"
scripts/ciq sim                       # fenix8solar51mm by default
scripts/ciq test                      # unit tests (~2.5 min compile)
```

The dev relay is plain HTTP, so in the simulator untick **Settings -> Use
Device HTTPS Requirements** (a real watch always needs HTTPS, which the
Worker provides). The simulator has no accelerometer data by default, so the
Dimmer cannot be engaged there; UP/DOWN steps, menus and the network paths
can.

The simulator needs `libusb-1.0`. `scripts/ciq` adds `~/.local/lib/ciq` to
`LD_LIBRARY_PATH`, so without sudo you can extract the library there:

```sh
cd "$(mktemp -d)" && apt download libusb-1.0-0 && dpkg -x libusb-1.0-0_*.deb . \
  && mkdir -p ~/.local/lib/ciq && cp -a lib/*/libusb-1.0.so* ~/.local/lib/ciq/
```

## Updating

- **Relay:** `cd crates/lumos-relay-worker && npx wrangler deploy`. Secrets
  and the Hue link persist.
- **Watch:** rebuild with `scripts/ciq release` and copy the new `.prg` over
  the old one with the same name, `LUMOS.PRG` (or run `scripts/sideload`).
  Settings and calibration persist as long as the app id in
  `watch/manifest.xml` is unchanged; do not change it.
