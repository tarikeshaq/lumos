<p align="center"><img src="docs/assets/logo.svg" alt="Lumos logo" width="128"></p>

# Lumos

Dim a Philips Hue room by raising or lowering your forearm, from a Garmin
Fenix 8.

Lumos is a sideloaded Garmin Connect IQ watch app plus a small relay on
Cloudflare Workers. Pick a room, press START, tilt your arm to the brightness
you want, and hold still to lock it.

## Using it on the watch

1. **Calibrate** the wrist on first launch (two quick steps; re-run it from
   Actions any time).
2. Open Lumos, pick a room, and press **START** to engage.
3. **Tilt** your forearm: raising it brightens the room, lowering it dims.
4. **Hold still** for about a second to lock the level. START locks
   immediately; BACK cancels and restores the previous level.
5. **UP / DOWN** step brightness by 10 without the gesture.
6. **Hold UP** to open Actions: turn the room on or off, scenes, colour
   temperature (warmth), switch room, sensitivity, calibrate wrist, About.
7. **BACK** leaves the Dimmer.

The gesture only works while the app is open.

## How it works

```mermaid
flowchart LR
    W[Watch app] -->|Bluetooth| P[Garmin Connect on phone]
    P -->|HTTPS| R[Relay: Cloudflare Worker + KV]
    R -->|HTTPS| H[Hue cloud]
    H --> B[Hue Bridge]
    B --> L[Lights]
```

The watch cannot talk to a Hue bridge directly: the bridge uses a
self-signed certificate that Connect IQ will not accept, and the watch only
has internet through the phone's Garmin Connect app. So the watch calls a
small relay over HTTPS. The relay holds the Hue OAuth tokens (kept in
Cloudflare KV and refreshed daily), trims Hue's verbose JSON to a few short
endpoints, and calls the Hue Remote API, which reaches your bridge through the
Hue cloud. It is Rust, with the logic in a host-agnostic core
([ADR 0002](docs/adr/0002-relay-in-rust-on-cloudflare-workers.md)).

## Requirements

- A Garmin watch with Connect IQ 5+ (tested on the Fenix 8 Solar 51 mm; the
  manifest also builds for the other Fenix 8 variants), and Garmin Connect on
  your phone.
- A Hue bridge with remote access ("Out of home control") on.
- A free Cloudflare account and a Hue developer account
  (<https://developers.meethue.com>).
- Connect IQ SDK and a developer key.
- Rust with the `wasm32-unknown-unknown` target, and `worker-build`.
- Node.js (for `wrangler`).

## Quick start

Details for every step are in [docs/setup.md](docs/setup.md).

1. Deploy the relay. Put the id printed by `kv namespace create` into
   `wrangler.toml`, set the secrets `DEVICE_KEY`, `SETUP_KEY`,
   `HUE_CLIENT_ID` and `HUE_CLIENT_SECRET` with `npx wrangler secret put
   <NAME>`, then deploy:

```sh
cd crates/lumos-relay-worker
npx wrangler login
npx wrangler kv namespace create LUMOS
npx wrangler deploy
cd ../..
```

2. Register a Hue Remote API app at developers.meethue.com with callback
   `https://<worker host>/oauth/callback`, and store its client id and secret
   as Worker secrets.
3. Link Hue: open `https://<worker host>/setup?key=<SETUP_KEY>` and approve.
4. Put your relay URL and device key in `watch/secrets/secrets.xml`
   (template: `watch/secrets/secrets.example.xml`).
5. Build and sideload:

```sh
scripts/ciq release     # watch/bin/lumos-release.prg
scripts/sideload        # WSL only; otherwise copy it to GARMIN/Apps/LUMOS.PRG
```

## Local development

```sh
cargo run -p lumos-relay-dev &   # dev relay with a fake Hue on 127.0.0.1:8787, key "dev"
scripts/ciq sim                  # build and run in the simulator
scripts/ciq test                 # watch unit tests (about 2.5 min)
cargo fmt --all -- --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace --all-targets
```

In the simulator, untick Settings -> Use Device HTTPS Requirements so it can
reach the plain-HTTP dev relay. See [docs/setup.md](docs/setup.md#local-development)
for the simulator's `libusb` requirement and details.

## Repo layout

- `watch/`: Connect IQ app (Monkey C).
- `crates/lumos-relay-core`: relay logic behind HTTP, KV and clock traits.
- `crates/lumos-relay-worker`: Cloudflare Worker wiring.
- `crates/lumos-relay-dev`: native dev relay with a fake Hue.
- `scripts/`: `ciq` (build, test, simulate, release) and `sideload` (WSL).
- `docs/`: [setup](docs/setup.md), [spec](docs/spec.md), [ADRs](docs/adr/).

## Tuning

All tunables (sensitivity ranges, lock timing, send rate, colours) are
constants in [`watch/source/Config.mc`](watch/source/Config.mc). Sensitivity
can also be changed from Actions on the watch.

## Status and limitations

- Single user: one Hue account, one device key, one relay.
- Sideload only; it is not on the Connect IQ store.
- The gesture works only while the app is open.
- The watch app is not built in CI, and some behaviour is unverified on real
  hardware. See [TECH_DEBT.md](TECH_DEBT.md).

## Docs

- Design spec: [docs/spec.md](docs/spec.md)
- Decisions: [docs/adr/](docs/adr/)
- Setup and deployment: [docs/setup.md](docs/setup.md)

## License

[MIT](LICENSE)
