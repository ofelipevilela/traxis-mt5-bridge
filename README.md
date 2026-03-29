# Traxis MT5 Bridge

Open-source MT5 bridge EA for sending handshake and raw trading events to a backend over HTTP.

This repository is the community-facing extraction of the MT5 transport layer used in Traxis. It is intentionally focused on bridge infrastructure:

- MT5 Expert Advisor source
- handshake flow
- raw event forwarding
- backend contract documentation
- contribution and security guidance

What is not included here:

- Traxis dashboard application
- billing, auth, or private backend services
- proprietary product logic
- secrets, tokens, or deployment configuration

## Why this repo exists

The goal of this repository is to make the MT5 integration layer easier to inspect, test, and extend in public without exposing the full private application behind it.

The bridge has been actively developed as part of a free product used by real traders, and this extraction keeps the relevant MT5 history while separating the community-safe infrastructure from the rest of the product.

## Repository layout

```text
ea/
  TraxisEA.mq5
docs/
  backend-contract.md
CONTRIBUTING.md
SECURITY.md
LICENSE
```

## Current scope

`ea/TraxisEA.mq5` is the bridge EA currently tracked in this public extraction. It focuses on:

- backend handshake on init
- authenticated event posting
- optional debug logs
- basic chart status
- selective capture options for lower-noise ingestion

## Quick start

1. Open MetaEditor from MT5.
2. Copy `ea/TraxisEA.mq5` into `MQL5/Experts/Traxis/`.
3. Compile the EA in MetaEditor.
4. In MT5, open `Tools -> Options -> Expert Advisors`.
5. Enable `Allow WebRequest for listed URL`.
6. Add your backend origin exactly as used by the EA.
7. Attach the EA to a dedicated chart.
8. Fill the EA inputs:
   - `ApiBaseUrl`
   - `ConnectionToken`
   - `Environment`
   - `EnableDebugLogs`
   - `RequestTimeoutMs`
   - `EnableHandshakeOnInit`
   - `EnableEventSending`
   - `EnableChartStatus`
   - `EnableSelectiveCapture`
   - `CapturePositionStateEvents`

## Backend contract

See `docs/backend-contract.md` for the expected HTTP endpoints, payloads, and response behavior.

## Security model

- The EA authenticates using a bearer token supplied by the backend owner.
- Tokens should be generated server-side and stored hashed whenever possible.
- This repository does not contain deploy-time secrets.
- Do not commit real broker credentials, API keys, or production tokens.

## Contributing

See `CONTRIBUTING.md`.

## License

This repository is licensed under the MIT License. See `LICENSE`.
