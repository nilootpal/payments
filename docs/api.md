# API reference

Base URL in development: `http://localhost:8080`, the gateway. Runnable examples are in [`api/*.http`](../api).

**Contents:** [Conventions](#conventions) · [Errors](#errors) · [Auth](#auth) · [Wallets](#wallets) · [Transfers](#transfers) · [Currency conversion](#currency-conversion) · [Webhooks](#webhooks) · [Receiving webhooks](#receiving-webhooks) · [Internal endpoints](#internal-endpoints)

## Conventions

- **Authentication:** `Authorization: Bearer <access_token>` on everything except register, login and refresh.
- **Money:** whole numbers in minor units, always with a currency. `{"amount": 1050, "currency": "USD"}` is $10.50; `{"amount": 1050, "currency": "JPY"}` is ¥1,050.
- **Currencies:** EUR, GBP, JPY, USD.
- **Largest single amount:** 100,000,000 minor units.
- **Bodies:** one JSON object, at most 64 KiB. Unknown fields are refused.

| Header | Direction | Meaning |
|---|---|---|
| `Idempotency-Key` | request | Required to move money. 1–255 characters, unique per operation; a UUID works well |
| `Idempotent-Replayed: true` | response | This is the answer to an earlier request with the same key |
| `X-Request-ID` | both | Up to 64 letters, digits, `-` or `_`. Generated if missing; quote it when reporting a problem |
| `X-RateLimit-Limit`, `X-RateLimit-Remaining` | response | The limit per minute, and what's left |
| `Retry-After` | response | Seconds to wait after a `429` |

### Retrying safely

- After a timeout or a `5xx`, send the **same request with the same key**. It runs at most once.
- To make a new payment, use a new key, even if everything else is identical.
- Deposit and conversion keys are remembered for 24 hours; transfer keys permanently.

## Errors

```json
{
  "error": {
    "code": "invalid_input",
    "message": "invalid input: amount",
    "request_id": "alice-pays-bob",
    "fields": { "amount": "must be a positive number of minor units, like 1050 for 10.50" }
  }
}
```

Branch on `code`. Messages may change.

| Status | Code | Meaning |
|---|---|---|
| 400 | `bad_request` | Malformed JSON, wrong type or unknown field |
| 400 | `idempotency_key_required` | Missing or too long. Deposits answer 422 `invalid_input` instead |
| 401 | `unauthenticated` | Wrong password, or a missing, invalid or expired token |
| 403 | `forbidden` | Known caller, not allowed |
| 404 | `not_found` | Doesn't exist, or belongs to someone else |
| 409 | `conflict` | Already exists, such as an email or a second wallet in one currency |
| 409 | `request_in_progress` | The first request with this key is still running: retry shortly |
| 413 | `body_too_large` | |
| 422 | `invalid_input` | See `fields` |
| 422 | `idempotency_key_reused` | Key already used for a different request. Deposits answer `failed_precondition` instead |
| 422 | `insufficient_funds` | Conversions only; a transfer reports this as its `failure_reason` |
| 422 | `quote_expired`, `quote_used`, `wallet_required`, `wallet_frozen` | Conversion problems |
| 429 | `rate_limited` | Wait for `Retry-After` |
| 500 | `internal` | Our fault |
| 502 | `upstream_unavailable` | A service is down |
| 504 | `upstream_timeout` | A service was too slow |

## Auth

| Method and path | Token | Success |
|---|---|---|
| `POST /v1/auth/register` | no | 201, the user |
| `POST /v1/auth/login` | no | 200, tokens |
| `POST /v1/auth/refresh` | no | 200, new tokens |
| `POST /v1/auth/logout` | yes | 204 |
| `GET /v1/auth/me` | yes | 200, the user |

**Register and log in** take the same body. Passwords are 12–128 characters.

```json
{ "email": "alice@example.com", "password": "correct horse battery staple" }
```

**Tokens**, from login and refresh:

```json
{
  "access_token": "eyJ...",
  "token_type": "Bearer",
  "expires_in": 900,
  "refresh_token": "u3v..."
}
```

**Refresh and log out** take `{"refresh_token": "u3v..."}`.

> Each refresh token works **once**. Save the new one before using it. Reusing an old one ends the session, and the user must log in again.

## Wallets

| Method and path | Success |
|---|---|
| `POST /v1/wallets` | 201, the wallet |
| `GET /v1/wallets/{id}` | 200, the wallet |
| `GET /v1/wallets/{id}/balance` | 200, the balance |
| `POST /v1/wallets/{id}/deposits` | 201, the deposit. Needs `Idempotency-Key` |
| `GET /v1/wallets/{id}/statement.csv?from=&to=` | 200, a CSV file |

**Open a wallet.** One per user and currency.

```json
{ "currency": "USD" }
```
```json
{
  "id": "5b0c...",
  "owner_id": "9f1e...",
  "currency": "USD",
  "created_at": "2026-12-27T10:00:00Z"
}
```

**Balance.** Excludes money held for transfers in progress.

```json
{ "wallet_id": "5b0c...", "balance": { "amount": 5000, "currency": "USD" } }
```

**Deposit.** The currency must match the wallet's. This simulates money arriving from a bank: no real payment provider is connected.

```json
{ "amount": 5000, "currency": "USD" }
```
```json
{
  "transaction_id": "c2d4...",
  "wallet_id": "5b0c...",
  "amount": { "amount": 5000, "currency": "USD" },
  "created_at": "2026-12-27T10:00:00Z"
}
```

**Statement.** `from` and `to` are UTC dates (`2026-12-01`), both included, at most a year apart.

- Columns: `date, description, amount, balance, currency, transaction_id`
- Amounts are decimals here (`15.00`). Money in is positive, money out negative.
- The file streams, so an error partway breaks the download instead of returning a short file.

## Transfers

Transfers are **asynchronous**: `202` means accepted, not completed.

| Method and path | Success |
|---|---|
| `POST /v1/transfers` | 202, the transfer, and its URL in `Location`. Needs `Idempotency-Key` |
| `GET /v1/transfers/{id}` | 200, the transfer. Only its sender can read it |

```json
{ "from": "<your wallet>", "to": "<any wallet>", "amount": 1500, "currency": "USD" }
```
```json
{
  "id": "7a9e...",
  "from": "5b0c...",
  "to": "e41d...",
  "amount": 1500,
  "currency": "USD",
  "state": "pending",
  "created_at": "2026-12-27T10:00:00Z",
  "updated_at": "2026-12-27T10:00:00Z"
}
```

Both wallets must be in the same currency. Poll the URL, or subscribe to a [webhook](#webhooks).

| State | Final | Meaning |
|---|---|---|
| `pending` | | Accepted, nothing moved |
| `in_review` | | Money held while a person decides |
| `funds_held` | | Money held, about to be paid |
| `compensating` | | Being returned to the sender |
| `completed` | ✓ | The receiver has it |
| `failed` | ✓ | Refused, nothing moved |
| `reversed` | ✓ | Returned to the sender |

`failure_reason` appears once a transfer has gone wrong:

| Reason | Meaning |
|---|---|
| `insufficient_funds` | The sender can't cover it |
| `risk_declined` | Refused by the risk checks |
| `review_rejected`, `review_timed_out` | Not approved in review |
| `wallet_not_found` | No such wallet, or the sender doesn't own `from` |
| `wallet_frozen` | A wallet can't send or receive |
| `currency_mismatch` | The receiver's wallet is in another currency |
| `invalid_request` | The wallet refused the details, such as a currency that differs from the sender's wallet |

## Currency conversion

Converts between two of your own wallets. Get a price, then take it.

| Method and path | Success |
|---|---|
| `POST /v1/fx/quotes` | 201, the quote |
| `POST /v1/fx/conversions` | 201, the quote with its `transaction_id`. Needs `Idempotency-Key` |

**Quote.** Set `sell_amount` **or** `buy_amount`, not both.

```json
{ "from": "USD", "to": "EUR", "sell_amount": 10000 }
```
```json
{
  "id": "0195...",
  "sell": { "amount": 10000, "currency": "USD" },
  "buy": { "amount": 9215, "currency": "EUR" },
  "fee": { "amount": 50, "currency": "USD" },
  "rate": "0.9215",
  "expires_at": "2026-12-27T10:00:30Z"
}
```

- The fee is charged **on top**: this one takes $100.50 in total.
- `rate` is a string, so it isn't rounded by JSON parsers.

**Convert**, within 30 seconds. You need a wallet in both currencies.

```json
{ "quote_id": "0195..." }
```

## Webhooks

| Method and path | Success |
|---|---|
| `POST /v1/webhooks/endpoints` | 201, the endpoint **with its secret** |
| `GET /v1/webhooks/endpoints` | 200, `{"endpoints": [...]}` |
| `DELETE /v1/webhooks/endpoints/{id}` | 204. Deletes its delivery log too |
| `GET /v1/webhooks/deliveries?endpoint={id}` | 200, `{"deliveries": [...]}`, the latest 50 |
| `POST /v1/webhooks/deliveries/{id}/replay` | 202. Sends it again, with a fresh retry schedule |

```json
{
  "url": "https://example.com/webhooks",
  "event_types": ["transfer.completed.v1", "transfer.failed.v1", "transfer.review_required.v1"]
}
```

> The `secret` (`whsec_...`) is returned **only once**. Store it: you need it to verify deliveries.

## Receiving webhooks

You receive events about transfers **you sent**. Each is a `POST`:

```json
{
  "id": "0195f1c2-7d3e-7a10-9c4b-2f6e8d1a0b37",
  "type": "transfer.completed.v1",
  "created_at": "2026-12-27T10:00:01Z",
  "data": {
    "id": "7a9e...",
    "user_id": "9f1e...",
    "from_wallet_id": "5b0c...",
    "to_wallet_id": "e41d...",
    "amount": 1500,
    "currency": "USD",
    "state": "completed"
  }
}
```

| Header | Value |
|---|---|
| `Webhook-Id` | The event's ID: the same on every retry and replay |
| `Webhook-Timestamp` | Unix seconds, when this attempt was sent |
| `Webhook-Signature` | `v1,<base64>`, possibly several separated by spaces |

**Your server must:**

1. **Verify the signature on the raw body**, before parsing it:
   - key = base64-decode the secret after `whsec_`
   - expected = `"v1," + base64(HMAC-SHA256(key, id + "." + timestamp + "." + body))`
   - compare in constant time
2. **Refuse old timestamps**, more than 5 minutes from your clock.
3. **Skip IDs already handled.** The same event can arrive more than once.
4. **Answer 2xx within 10 seconds**, and do slow work afterwards.

Anything else is retried after about 5s, 5m, 30m, 2h, 5h, 10h and 10h.

[`cmd/webhook-receiver`](../cmd/webhook-receiver/main.go) is a small working example. To try it:

```sh
# 1. Register http://host.docker.internal:8090/webhooks as an endpoint, and copy its secret.
WEBHOOK_SECRET='whsec_...' go run ./cmd/webhook-receiver
# 2. Send a transfer.
```

## Internal endpoints

Not reachable through the gateway. All but the probes and metrics need an [mTLS certificate](security.md#service-identity-mtls).

| Where | Method and path | Purpose |
|---|---|---|
| wallet 9091 | `GET /internal/trial-balance.csv?date=` | Every ledger account at the end of a UTC day |
| transfer 9083 | `POST /internal/transfers/{id}/approve`, `/reject` | [Decide a review](operations.md#review-a-transfer). Body: `{"note": "why"}`, required |
| auth 9082 | `GET /internal/users/{id}` | A user's email address |
| wallet 9091, transfer 9083, gateway 9088 | `GET /internal/debug/pprof/` | Go profiler |
| HTTP port, gateway 9080 | `GET /healthz`, `/readyz`, `/metrics` | Probes and metrics |

The wallet's own REST port also serves `GET /v1/wallets/{id}/entries` (paginated with `limit` and `cursor`) and a direct `POST /v1/transfers`. The gateway doesn't route to either: public transfers go through the transfer service and its risk checks.
