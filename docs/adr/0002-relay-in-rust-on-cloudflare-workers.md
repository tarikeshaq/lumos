# 0002. Relay in Rust on Cloudflare Workers, logic in a host-agnostic core

- Status: Accepted
- Date: 2026-12-19

## Context
The spec picks a Cloudflare Worker with KV for the relay: free tier, always
on, no cold start worth noticing, valid certificate out of the box. My usual
default is a Rust service on Cloud Run with Terraform, which would mean a GCP
project, Cloud Run cold starts on a min-0 service (felt on the first dim of the
evening), and somewhere to keep tokens (Firestore or Secret Manager) for one
user's light switch.

## Decision
We will run the relay on Cloudflare Workers, written in Rust:

- `crates/lumos-relay-core`: all relay logic (routing, auth, Hue calls,
  trimming, token refresh, caching, error mapping) behind traits for HTTP,
  KV and the clock. No Workers or Tokio dependency. Unit-tested natively.
- `crates/lumos-relay-worker`: thin `workers-rs` wiring (fetch, KV,
  secrets, cron) built to wasm with `worker-build` and deployed with
  Wrangler.
- `crates/lumos-relay-dev`: a native binary serving the same core against an
  in-memory KV and a fake Hue, so the simulator can run the watch app end to
  end without a Hue account.

## Alternatives considered
- **TypeScript Worker:** the idiomatic Workers choice, but my language of
  choice for services is Rust, and a Rust core gives us the native fake-Hue
  dev server for free.
- **Rust on Cloud Run (GCP + Terraform):** my default stack, but more infra
  and idle cold starts for a single-user relay. Revisit if the relay grows.

## Consequences
- Deploying needs a Cloudflare account and `wrangler login` (manual, once).
- Core code must not assume `Send` futures (wasm is single-threaded).
- No Terraform for the relay; `wrangler.toml` is the infra definition.
