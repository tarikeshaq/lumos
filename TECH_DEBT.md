# Tech debt

Shortcuts taken on purpose. Each entry says why and what would fix it.

- **Watch app is not built in CI.** The Connect IQ SDK needs an interactive
  login to download, so CI only covers the Rust relay. Fix: cache the SDK in
  a private artifact and add a `monkeyc` job.
