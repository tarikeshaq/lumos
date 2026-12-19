# 0001. Watch app plus a cloud relay to the Hue Remote API

- Status: Accepted
- Date: 2026-12-19

## Context
The watch (Fenix 8, Connect IQ) can only make HTTPS requests through Garmin
Connect on the phone, and only to hosts with a publicly trusted certificate.
The Hue Bridge's local HTTPS certificate is self-signed, so the watch cannot
talk to it. Hue's cloud (Remote API, CLIP v2 over `api.meethue.com`) needs
OAuth tokens that expire and a client secret to refresh them. Hue's JSON is
far larger than the watch's memory comfortably parses. The full design is in
[docs/spec.md](../spec.md).

## Decision
We will build a Connect IQ watch app that talks only to a small relay we own.
The relay holds the Hue credentials, refreshes tokens, joins and trims Hue
responses, and exposes the six short `/v1` endpoints defined in the spec. The
spec's relay contract is the interface between the two halves.

## Alternatives considered
- **Watch to bridge on the LAN:** rejected, the certificate fails and it only
  works at home on Wi-Fi via the phone.
- **Watch to Hue cloud directly:** rejected, tokens and the client secret
  would live on the watch and responses are too large.
- **Phone companion app:** rejected, far more work and a second app to keep
  running.

## Consequences
- Every command takes five hops (about 1 to 2 s); the app is designed around
  that with single-flight sends and light transitions.
- The relay is a second deployable with its own secrets.
- The watch can be developed against a local fake relay with no Hue account.
