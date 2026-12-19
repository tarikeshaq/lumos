# Lumos: agent briefing

Gesture dimmer for Philips Hue on a Garmin Fenix 8 (Tarik's watch is the
**Fenix 8 Solar 51 mm, `fenix8solar51mm`: MIP, 280x280, touch**). The design
spec is [docs/spec.md](docs/spec.md) and is the source of truth for screens,
the gesture algorithm, the relay contract and acceptance tests. Read the
section you need, not the whole thing.

## Layout
- `watch/`: Connect IQ app (Monkey C, strict typing `-l 3`). Build and test
  through `scripts/ciq build|test|sim|release [device]`.
  - `watch/secrets/secrets.xml` (gitignored) holds `RelayUrl` and
    `DeviceKey`; created from `secrets.example.xml`, which points at the
    local dev relay.
- `crates/lumos-relay-core`: relay logic behind HTTP/KV/clock traits.
- `crates/lumos-relay-worker`: Cloudflare Worker wiring (workers-rs).
- `crates/lumos-relay-dev`: native dev relay with a fake Hue, for the
  simulator.
- Decisions: [docs/adr/](docs/adr/) ([0001](docs/adr/0001-watch-app-plus-cloud-relay.md)
  architecture, [0002](docs/adr/0002-relay-in-rust-on-cloudflare-workers.md)
  relay host and language).

## Checks
- Rust: `cargo fmt --all -- --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace --all-targets`
- Watch: `scripts/ciq build` (compile, all warnings shown) and
  `scripts/ciq test` (unit tests in the simulator; starts it if needed).
- Simulator needs `libusb-1.0` on `LD_LIBRARY_PATH`; `scripts/ciq` adds
  `~/.local/lib/ciq` (extracted from the Ubuntu `libusb-1.0-0` deb).
- Sideload to a USB-connected watch from WSL: `scripts/sideload` (Windows shell over MTP).
- SDK samples to copy patterns from: `~/.Garmin/ConnectIQ/Sdks/*/samples`.

## Rules
- Watch modules follow the spec's dependency direction: views depend on
  services, services never on views. `GestureEngine` and `SendScheduler`
  take time and samples as arguments (no clocks or sensors inside), so they
  are unit-testable.
- All tunables live in `watch/source/Config.mc`.
- Never commit `secrets.xml`, `.dev.vars`, tokens or keys.
- Shortcuts go in [TECH_DEBT.md](TECH_DEBT.md).
