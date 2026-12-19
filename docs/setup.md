# Relay setup

The relay is a Cloudflare Worker (Rust, built with `worker-build`) plus one KV
namespace. See [ADR 0002](adr/0002-relay-in-rust-on-cloudflare-workers.md) and
the relay section of the [spec](spec.md). Do these once, in order.

You need: a Cloudflare account, Node.js (for `npx wrangler`), Rust with the
`wasm32-unknown-unknown` target, and a Hue account with remote access on.

All `wrangler` commands run from `crates/lumos-relay-worker`.

## 1. Cloudflare login and KV

```sh
cd crates/lumos-relay-worker
npx wrangler login
npx wrangler kv namespace create LUMOS
```

Paste the printed `id` over `REPLACE_WITH_KV_NAMESPACE_ID` in
`crates/lumos-relay-worker/wrangler.toml`.

## 2. Keys and secrets

Generate two separate keys. The device key goes into the watch's
`secrets.xml`; the setup key is only for step 5.

```sh
openssl rand -hex 32   # DEVICE_KEY
openssl rand -hex 32   # SETUP_KEY
```

Set the four secrets (each command prompts for the value):

```sh
npx wrangler secret put DEVICE_KEY
npx wrangler secret put SETUP_KEY
npx wrangler secret put HUE_CLIENT_ID       # from step 4
npx wrangler secret put HUE_CLIENT_SECRET   # from step 4
```

Optional: `HUE_APP_KEY` skips application-key creation. Use it if the link
button step fails (spec open question 5): create a key on your local network
with the bridge's link button and put it here.

The Hue secrets do not exist yet, so deploy first (step 3) and come back, or
put placeholders and overwrite them after step 4.

## 3. Deploy

```sh
npx wrangler deploy
```

The build runs `worker-build --release`. Install it once with
`cargo install worker-build` (on Debian/Ubuntu it needs `pkg-config` and
`libssl-dev`; without sudo, extract the `libssl-dev` deb and set
`OPENSSL_DIR`/`OPENSSL_INCLUDE_DIR`/`OPENSSL_LIB_DIR`). The
output shows the host, `https://lumos-relay.<account>.workers.dev`. The daily
cron (`0 4 * * *`) is registered by the same deploy.

## 4. Register the Hue Remote API app

1. Sign up at <https://developers.meethue.com>.
2. Open "Add new Hue Remote API app".
3. Callback URL: `https://<worker host>/oauth/callback`.
4. Record the client id and client secret, then `wrangler secret put
   HUE_CLIENT_ID` and `HUE_CLIENT_SECRET`.

## 5. Link Hue

Open `https://<worker host>/setup?key=<SETUP_KEY>` in a browser, sign in to
Hue and approve. The page ends on "Linked". Re-run this only if the refresh
token lapses or access is revoked.

## 6. Smoke test

```sh
H=https://<worker host>
K=<DEVICE_KEY>
curl -s -H "Authorization: Bearer $K" $H/v1/health
curl -s -H "Authorization: Bearer $K" $H/v1/rooms
curl -s -X POST -H "Authorization: Bearer $K" -d '{"b":30}' $H/v1/rooms/<room id>/state
```

Expect `"linked":true`, your real rooms, and the lights dimming. A wrong key
returns `401 {"ok":false,"err":"bad_key"}`.

Logs: `npx wrangler tail`. They contain path, status and duration only.

## Local dev relay

A native build of the same core with an in-memory KV and a fake Hue (three
rooms: Living room, Office, Bedroom, each with scenes). It is pre-linked and
accepts device key `dev`, which is what `watch/secrets/secrets.example.xml`
uses with `http://localhost:8787`.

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

## Watch app

Prerequisites already on this machine: Connect IQ SDK (via the SDK Manager),
the Fenix 8 device files, and a developer key at
`~/.ciq/keys/developer_key.der` (override with `CIQ_KEY`). The simulator needs
`libusb-1.0`; `scripts/ciq` adds `~/.local/lib/ciq` to `LD_LIBRARY_PATH` for a
copy extracted from the Ubuntu deb.

### Point the app at the relay

`watch/secrets/secrets.xml` is gitignored and created from
`secrets.example.xml` on the first build. For the deployed relay, set:

```xml
<strings>
    <string id="RelayUrl">https://lumos-relay.<account>.workers.dev</string>
    <string id="DeviceKey"><DEVICE_KEY from step 2></string>
</strings>
```

### Simulator

```bash
cargo run -p lumos-relay-dev &        # fake Hue on http://127.0.0.1:8787, key "dev"
scripts/ciq sim                       # fenix8solar51mm by default
scripts/ciq test                      # unit tests (~2.5 min compile)
```

The dev relay is plain HTTP, so untick **Settings → Use Device HTTPS
Requirements** in the simulator (the real watch always needs HTTPS, which the
Worker provides). The simulator has no accelerometer data by default, so the
Dimmer can't be engaged there; UP/DOWN steps, menus and the network paths can.

### Sideload onto the watch

1. `scripts/ciq release` → `watch/bin/lumos-release.prg`.
2. Connect the watch by USB. On Windows it appears in Explorer as an MTP
   device: open `Internal Storage\GARMIN\Apps`.
3. Or run `scripts/sideload` from WSL, which does steps 1–3 through the
   Windows shell. Manually: copy the file there from `\\wsl$\Ubuntu\home\<you>\code\lumos\watch\bin\`
   and rename it `LUMOS.PRG` (keep the same name on every update so settings
   and calibration persist).
4. Unplug. Open Lumos from the app list with the phone nearby and Garmin
   Connect running; calibration runs on first launch.
5. Optional: assign Lumos to a hot key in the watch's settings.
