# Backend Contract

## Overview

The bridge expects a backend with two authenticated POST endpoints:

- `POST /api/mt5/handshake`
- `POST /api/mt5/events`

Both endpoints should accept:

```http
Authorization: Bearer <mt5_connection_token>
```

## Handshake payload

```json
{
  "sent_at": "2026-03-23T18:20:31Z",
  "account": {
    "login": "12345678",
    "server": "Broker-Server",
    "company": "Broker Ltd",
    "name": "Demo Account",
    "currency": "USD",
    "leverage": 100,
    "trade_mode": "demo"
  },
  "terminal": {
    "name": "MetaTrader 5",
    "build": 4755,
    "language": "Portuguese",
    "timezone": "UTC-03:00"
  },
  "ea": {
    "name": "Traxis MT5 Bridge",
    "version": "0.1.0",
    "capture_mode": "selective_execution_and_position",
    "capabilities": [
      "OnTradeTransaction",
      "single_event_post",
      "http_webrequest",
      "chart_status",
      "selective_capture"
    ]
  }
}
```

Expected response:

- HTTP `200`
- `success: true`
- connection metadata
- server URLs needed by the EA when applicable

## Events payload

```json
{
  "batch_id": "mt5-12345678-1",
  "sent_at": "2026-03-23T18:21:10Z",
  "account": {
    "login": "12345678",
    "server": "Broker-Server",
    "trade_mode": "demo"
  },
  "terminal": {
    "name": "MetaTrader 5",
    "build": 4755,
    "language": "Portuguese",
    "timezone": "UTC-03:00"
  },
  "ea": {
    "name": "Traxis MT5 Bridge",
    "version": "0.1.0"
  },
  "events": [
    {
      "event_type": "TRADE_TRANSACTION_DEAL_ADD",
      "transaction_time": "2026-03-23T18:21:08Z",
      "transaction_time_msc": 1774280468452,
      "order_ticket": "88112233",
      "deal_ticket": "98122311",
      "position_ticket": "77110022",
      "position_identifier": "77110022",
      "symbol": "EURUSD",
      "direction": "BUY",
      "volume": 0.5,
      "price": 1.08345,
      "profit": 0,
      "commission": -0.35,
      "swap": 0,
      "transaction": {},
      "request": {},
      "result": {},
      "client_event_id": "login:12345678|seq:1|...",
      "client_capture_sequence": 1,
      "captured_at": "2026-03-23T18:21:08Z"
    }
  ]
}
```

Expected response:

- HTTP `200`
- `success: true`
- counters such as `receivedEvents`, `validEvents`, `insertedEvents`, and `duplicateEvents`

## Common rejection cases

- `401`: missing or invalid token
- `403`: disabled MT5 connection
- `409`: login/server binding mismatch
- `413`: batch too large

## Operational notes

- `WebRequest()` does not run in Strategy Tester.
- HTTP validation must be tested in a live terminal session.
- The configured base URL must exactly match the MT5 allowlist entry.
- A dedicated bridge chart is recommended because MT5 allows only one EA per chart.

## Recommended backend model

A robust backend usually stores raw events first and projects them later. A practical ingestion design is:

- `mt5_connections`
- `mt5_events_raw`
- `mt5_ingest_logs`

Normalization and trade reconstruction can happen later in:

- `mt5_orders`
- `mt5_deals`
- `mt5_positions`
- downstream trade tables
