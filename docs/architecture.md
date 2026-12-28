# Architecture

How the system keeps money correct, and where to find each part in the code.

**Contents:** [Principles](#principles) · [Services](#services-and-boundaries) · [Ledger](#the-ledger) · [Transfer saga](#the-transfer-saga) · [Risk checks](#risk-checks) · [Idempotency](#idempotency) · [Events](#events-and-the-outbox) · [Notifications](#notifications) · [Webhooks](#webhooks) · [Currency conversion](#currency-conversion) · [Reconciliation](#reconciliation) · [Failure behaviour](#what-happens-when-something-fails)

## Principles

- **The database enforces the rules.** Unbalanced or edited ledger entries are rejected by Postgres, not only by Go code.
- **Every step can be repeated.** Networks lose answers, so retrying must be safe everywhere.
- **Delivery is at least once.** Consumers remember what they handled, rather than relying on exactly-once delivery.
- **Money is an integer plus a currency.** `1050` with `USD` is $10.50. No floats anywhere.
- **Redis never holds the truth.** Losing it costs speed or limits, never money.

## Services and boundaries

- Each service owns its database. No service reads another's tables; Postgres roles prevent it.
- Business rules live in the services. The gateway only authenticates, limits, routes and translates.
- Shared packages under `internal/platform` hold plumbing, not business rules.

| Call | Protocol | Who may make it |
|---|---|---|
| gateway → wallet: wallets, balances, deposits | gRPC `WalletService`, mTLS | `gateway` certificate and the user's token |
| gateway → wallet: statements, FX | REST | User's token |
| gateway → auth, transfer, webhook | REST | User's token, except register, login and refresh |
| transfer → wallet: hold, capture, release | gRPC `HoldService`, mTLS | `transfer` certificate |
| notification → auth: email address by user ID | REST, mTLS | `notification` certificate |
| wallet, transfer → notification, webhook | NATS events | – |

The gRPC contract is [`proto/wallet/v1/wallet.proto`](../proto/wallet/v1/wallet.proto).

## The ledger

*Code: [`internal/wallet`](../internal/wallet), schema: [`db/wallet/migrations`](../db/wallet/migrations)*

Money moves by posting a **transaction** made of two or more **entries**, each a debit or credit on one account.

```mermaid
erDiagram
    accounts ||--o{ entries : "has"
    transactions ||--|{ entries : "is made of"
    accounts ||--o{ holds : "sets money aside in"
    transactions ||--o| fx_quotes : "uses"
    accounts {
        uuid id PK
        account_kind kind "wallet or system"
        uuid owner_id "null for system accounts"
        text currency
        entry_direction normal_balance
        boolean frozen
    }
    transactions {
        uuid id PK
        text description
        timestamptz created_at
    }
    entries {
        bigint id PK
        uuid transaction_id FK
        uuid account_id FK
        entry_direction direction "debit or credit"
        bigint amount "minor units, above 0"
        text currency
    }
    holds {
        uuid id PK "the transfer's ID"
        uuid wallet_id FK
        bigint amount
        hold_status status "held, captured or released"
    }
    fx_quotes {
        uuid id PK
        bigint sell_amount
        bigint buy_amount
        bigint fee
        timestamptz expires_at
        uuid transaction_id FK "set once used"
    }
```

**What Postgres guarantees**

- Debits equal credits, per currency, in every transaction (deferred trigger, checked at commit)
- Entries and transactions can't be updated or deleted (triggers, plus revoked permissions). Fix mistakes with a reversing transaction
- An entry's currency matches its account's
- One wallet per user and currency

**Balances are derived, never stored.** The `account_balances` view adds up entries.

**System accounts**, one of each per currency (EUR, GBP, JPY, USD):

| Account | Holds |
|---|---|
| `settlement` | Money at our bank; the other side of deposits |
| `holds` | Money set aside for transfers in progress |
| `fx` | Our position from currency conversions |
| `fx_fees` | Conversion fees earned |

**How each operation posts**

| Operation | Debit | Credit |
|---|---|---|
| Deposit | `settlement` | wallet |
| Hold | sender's wallet | `holds` |
| Capture | `holds` | receiver's wallet |
| Release | `holds` | sender's wallet |

**Concurrency.** Before spending, the wallet's row is locked (`FOR UPDATE`), then its balance is read, so two requests can't both spend the same money. Operations on two wallets lock the lower ID first, which rules out deadlocks between them. Transactions Postgres aborts for serialization failures or deadlocks are retried with random backoff.

## The transfer saga

*Code: [`internal/transfer`](../internal/transfer): `saga.go`, `state.go`, `store.go`*

A transfer spans two services, so it can't be one database transaction. It is a **saga**: small steps, each saved, with a way to undo.

```mermaid
stateDiagram-v2
    [*] --> pending: POST /v1/transfers (202)
    pending --> funds_held: allowed, money held
    pending --> in_review: held, needs a person
    pending --> failed: refused, nothing moved
    in_review --> funds_held: approved
    in_review --> compensating: rejected or timed out
    funds_held --> completed: captured
    funds_held --> compensating: capture refused
    compensating --> reversed: hold released
    completed --> [*]
    failed --> [*]
    reversed --> [*]
```

The normal path:

```mermaid
sequenceDiagram
    actor U as User
    participant G as gateway
    participant T as transfer
    participant W as wallet
    participant N as NATS

    U->>G: POST /v1/transfers + Idempotency-Key
    G->>T: forward
    T->>T: save transfer (pending)
    T-->>U: 202 Accepted + Location
    Note over T: the orchestrator takes over
    T->>W: DescribeWallet (risk signals)
    T->>T: record risk decision
    T->>W: Hold (id = transfer ID)
    T->>T: pending → funds_held
    T->>W: Capture
    T->>T: funds_held → completed, event in the outbox
    T->>N: publish transfer.completed.v1
```

**Why it survives crashes**

- **State is saved after every step**, so any replica can continue a transfer.
- **Claims are leases.** A worker claims due transfers with `FOR UPDATE SKIP LOCKED` for 10 seconds. If it dies, another picks them up.
- **Versions stop stale writes.** An update only applies if the row hasn't changed since it was read.
- **Wallet calls are idempotent.** The hold ID is the transfer ID, so repeating a call has no extra effect.

**Refusal or failure?** The two are treated differently:

| Wallet's answer | Meaning | What the saga does |
|---|---|---|
| Insufficient funds, frozen, not found, invalid | Final | Fail, or compensate if money is held |
| Timeout, unavailable, anything else | Unknown | Retry: 1s, doubling to 1 minute, with jitter |

A release is never given up on: it retries until the sender has the money back.

**History.** Every attempt is in `transfer_steps`, and every risk decision, by the engine or a reviewer, is in `risk_decisions`.

## Risk checks

*Code: [`internal/transfer/risk`](../internal/transfer/risk)*

Rules run before any money moves. All of them run, and the strongest result wins: deny, then review, then allow.

| Reason | Result | When (default limits) |
|---|---|---|
| `receiver_frozen` | deny | The receiving wallet is frozen |
| `velocity_count` | deny | More than 5 transfers in 10 minutes |
| `velocity_amount` | review | More than $2,000 in 24 hours |
| `velocity_unknown` | review | Redis didn't answer |
| `large_amount` | review | $1,000 or more |
| `new_wallet` | review | Over $250 to a wallet opened in the last 24 hours |
| `new_recipient` | review | Over $250 to a wallet this user never paid before |

- Amounts are converted to US cents first, so one set of limits covers all currencies.
- **Deny** ends as `failed` with reason `risk_declined`. The specific rules are recorded in `risk_decisions`, not shown to the user.
- **Review** holds the money and waits for a [reviewer](operations.md#review-a-transfer). After 24 hours without a decision, it's returned.
- Attempts count towards velocity even if the transfer later fails.

## Idempotency

*Code: [`internal/platform/idempotency`](../internal/platform/idempotency)*

Clients send an `Idempotency-Key` with every request that moves money, and reuse it when they retry.

**Deposits and conversions** use the `idempotency_keys` table:

1. Claim the key. If it's already complete, return the stored response.
2. Move the money and store the response **in one database transaction**.
3. If the work fails, release the key so the client can correct the request and try again.

- Keys belong to one user and are kept for 24 hours. Redis caches completed responses for an hour.
- A fingerprint of the request catches a key reused for something different.
- A claim older than a minute is treated as abandoned and can be taken over.

**Transfers** use a unique constraint on `(user_id, idempotency_key)` instead. A retry returns the same transfer, and those keys never expire.

## Events and the outbox

*Code: [`internal/platform/outbox`](../internal/platform/outbox), [`events`](../internal/platform/events)*

Saving to Postgres and publishing to NATS are two writes: a crash between them would lose the event. So the event is written to an `outbox` table **in the same transaction** as the change, and a relay publishes it afterwards.

```mermaid
flowchart LR
    subgraph tx [One database transaction]
        change[Change] --- row[Outbox row]
    end
    row -->|"NOTIFY, or poll"| relay[Relay]
    relay -->|"Nats-Msg-Id = event ID"| js[(JetStream)]
    js --> consumer[Durable consumer]
    consumer -->|ack| js
```

- A crash after publishing but before marking the row sends the event twice. JetStream drops duplicate IDs seen within 10 minutes, and consumers handle the rest.
- One relay publishes in order. With several replicas, order across them isn't guaranteed.
- Streams keep events for 30 days.

| Stream | Event type | Published when |
|---|---|---|
| `WALLET` | `wallet.wallet.created.v1` | A wallet is opened |
| | `wallet.deposit.completed.v1` | A deposit is posted |
| | `wallet.transfer.completed.v1` | A hold is captured |
| | `wallet.conversion.completed.v1` | A quote is used |
| `TRANSFER` | `transfer.completed.v1` | A transfer completes |
| | `transfer.failed.v1` | A transfer fails or is reversed |
| | `transfer.review_required.v1` | A transfer waits for a reviewer |

The subject is the type with `.events` after the service name: `transfer.events.completed.v1`. Every event has the same envelope:

```json
{
  "id": "0195f1c2-7d3e-7a10-9c4b-2f6e8d1a0b37",
  "type": "transfer.completed.v1",
  "aggregate_id": "<transfer ID>",
  "occurred_at": "2026-12-27T10:00:00Z",
  "data": {}
}
```

The `data` fields are defined in [`transferevents`](../internal/transfer/transferevents/events.go) and [`walletevents`](../internal/wallet/walletevents/events.go). To make a breaking change, publish a new version beside the old one.

## Notifications

*Code: [`internal/notification`](../internal/notification)*

- The sender is emailed when a transfer completes, fails or goes to review. The receiver is emailed when money arrives.
- The event ID is the primary key of `notifications`, so a redelivered event finds its row and sends nothing.
- A crash after the mail server accepts a message but before the commit can still send it twice. The email's `Message-ID` is the event ID, so mail systems may drop the copy.
- Failures are retried up to 5 deliveries, then kept in `dead_letters` until [replayed](operations.md#dead-letters).

## Webhooks

*Code: [`internal/webhook`](../internal/webhook)*

- Each transfer event becomes one row per subscribed endpoint in `webhook_deliveries`, which is both the work queue and the delivery log.
- Events go to the endpoints of the user who **sent** the transfer.
- Any 2xx within 10 seconds is a success. Redirects count as failures.
- There are up to 8 attempts over about 27.5 hours; then the delivery is `failed`, until the user replays it.

Payload, signature and receiver details are in the [API reference](api.md#receiving-webhooks).

## Currency conversion

*Code: [`internal/fx`](../internal/fx), `internal/wallet/fx.go`*

1. **Quote.** Fixes the rate, both amounts and the fee for 30 seconds.
2. **Convert.** Takes the quote, once. Clients send only its ID, never the terms.

- Rates are exact decimals with ten places, calculated with `math/big`.
- What the customer receives rounds down; what they pay, fee included, rounds up.
- A conversion posts four entries, plus two for the fee, so each currency balances on its own:

| Debit | Credit | Currency |
|---|---|---|
| customer's wallet | `fx` | sold |
| `fx` | customer's wallet | bought |
| customer's wallet | `fx_fees` | sold |

## Reconciliation

*Code: `internal/wallet/reconcile.go`, [`internal/platform/jobs`](../internal/platform/jobs)*

A scheduled job checks the ledger independently of the code that writes it:

| Check | Must be true |
|---|---|
| `trial_balance` | All debits equal all credits, per currency |
| `unbalanced_transaction` | The same, within each transaction |
| `overdrawn_wallet` | No customer wallet is below zero |
| `holds_account` | The `holds` accounts equal the open holds |
| `outbox_lag` | No event has waited more than 5 minutes |

- Replicas elect one leader with a Postgres advisory lock. A unique `(job, slot)` row stops any run from happening twice.
- All checks read one snapshot, so a transfer in progress can't look like an error.
- Results are stored in `job_runs`. It reports problems and never changes the ledger.

## What happens when something fails

| Failure | Effect | Recovery |
|---|---|---|
| **Wallet down** | New transfers are still accepted and wait. Balances and deposits answer 502 or 504 | Sagas retry on their own |
| **Transfer down** | Creating and reading transfers fails | Sagas resume from their saved state |
| **NATS down** | Money still moves. Events wait in the outbox, so emails and webhooks are late. A wallet or transfer instance can't *start* | Relays publish the backlog |
| **Redis down** | Rate limits are off, idempotency uses Postgres alone, and every otherwise allowed transfer goes to review | Used again as soon as it's back |
| **Postgres down** | Services with a database report not ready; requests fail | Pools reconnect |
| **Mail server down** | Emails retry, then become dead letters | [Replay them](operations.md#dead-letters) |
| **User's server down** | Webhook retries for about 27.5 hours | Automatic, or the user replays |

The [chaos harness](development.md#chaos-testing) causes most of these on purpose, then checks that every balance adds up.
