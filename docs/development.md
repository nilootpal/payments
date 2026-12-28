# Development

**Contents:** [Tools](#tools) · [Run services locally](#run-services-on-your-machine) · [Tests](#tests) · [Load tests](#load-testing) · [Chaos tests](#chaos-testing) · [Migrations](#database-migrations) · [Generated code](#generated-code) · [Conventions](#conventions) · [Common changes](#common-changes) · [CI](#ci) · [Course map](#how-the-code-maps-to-the-course)

## Tools

| Tool | Needed for |
|---|---|
| Go 1.26, Docker, `make`, `openssl` | Everything |
| [`migrate`](https://github.com/golang-migrate/migrate) CLI | `make migrate-*` |
| [`sqlc`](https://sqlc.dev), [`buf`](https://buf.build), `protoc-gen-go`, `protoc-gen-go-grpc` | `make generate` |
| `jq` | `scripts/traffic.sh` |

`staticcheck`, `govulncheck` and `benchstat` are pinned in `go.mod`; run them with `go tool <name>`.

## Run services on your machine

Faster to iterate than rebuilding images. If you haven't yet, run `make keys` and `make certs`.

```sh
docker compose up -d    # infrastructure only

# Migrate every database, as its owner
for s in wallet auth transfer notification webhook; do
  make migrate-up SERVICE=$s DB_URL="postgres://${s}_owner:${s}_owner@localhost:5432/$s?sslmode=disable"
done
```

Then one terminal each:

```sh
make run-wallet
make run-auth
make run-transfer
make run-notification
make run-webhook
make run-gateway
```

> **Migrate as the owner.** `make migrate-up` alone connects as the `payments` superuser, which then owns the new tables. The services in Compose use restricted roles and fail with *permission denied* on them. If that happened, recreate the volume: `docker compose --profile app down -v`.

Useful while developing:

- `go run ./cmd/eventlog` prints wallet events. It leaves a durable consumer behind, which the chaos harness then waits for; keep `eventlog` running during a chaos run, or the run won't settle.
- `./scripts/traffic.sh` sends light, steady traffic, so the dashboards have something to show.
- `make run-wallet WALLET_RECONCILE_EVERY=15s` reconciles often, as Compose does.

## Tests

| Command | Runs | Docker |
|---|---|---|
| `make test` | Unit tests | no |
| `make test-integration` | Everything | yes |
| `make test-race` | Everything, with the race detector, as in CI | yes |
| `make cover` | Everything, with coverage in `cover.out` | yes |

```sh
make test-integration PKGS=./internal/wallet TESTFLAGS='-run Transfer -v'
go test ./internal/wallet -short -fuzz FuzzDecodeCursor -fuzztime 30s
```

- Integration tests use real Postgres, NATS and Redis in throwaway containers, through [`testkit`](../internal/platform/testkit/testkit.go).
- A test that needs containers must skip when `testing.Short()` is true.

## Load testing

```sh
make loadtest-up    # limits raised: a normal setup would refuse most of the load
make loadtest       # k6: ramps to 40 transfers a second, for 90 seconds in total
make sagas          # how long those transfers took to finish
```

It fails if 1% or more of requests fail, p95 reaches 200 ms, or p99 reaches 500 ms. That measures the `202`; `make sagas` measures completion.

For query plans on a realistic volume, `loadtest/history.sql` adds about a million entries to a **development** database, and `loadtest/statement.sql` explains the statement queries:

```sh
docker compose exec -T postgres psql -U payments -d wallet -v wallet=<wallet id> < loadtest/history.sql
```

`loadtest/month-end.sh` pulls trial balances, eight at a time, for a minute. Run it beside `make loadtest` to see that reports don't slow down payments.

## Chaos testing

```sh
make chaos-up
go run ./cmd/chaos -duration 3m -faults chaos/gameday.sh
```

While transfers are being sent, the script crashes the wallet and transfer services, stops NATS, slows and cuts the network, and restarts Postgres. Then it checks that:

- every request made exactly one transfer
- no transfer is stuck
- the ledger agrees with every saga
- every balance matches its transfers
- every event was delivered
- the reconciliation finds nothing

Exit codes: `0` all held, `1` something didn't, `2` couldn't tell. Without `-faults`, it's a plain correctness check under load. Other flags: `-customers`, `-rate`, `-settle`, `-gateway`.

[`chaos/saga.sql`](../chaos/saga.sql) shows the transfer that needed the most retries.

## Database migrations

```sh
make migrate-new SERVICE=wallet name=add_something
make migrate-version SERVICE=wallet
make migrate-down SERVICE=wallet    # one step back
```

Pass `DB_URL` with the owner's credentials to `migrate-up` and `migrate-down`, as [above](#run-services-on-your-machine).

- Migrations are embedded in each binary; `-migrate` applies them.
- During a rolling update, old code runs on the new schema. Add first, and remove in a later release.
- `CREATE INDEX CONCURRENTLY` must be alone in its file, without `BEGIN`. See `000010_entries_by_time.up.sql`.
- Roles get read and write on new tables by default. For append-only tables, revoke `UPDATE` and `DELETE` in the migration.

## Generated code

Never edit these by hand. Change the source, then run `make generate`.

| Generated | From |
|---|---|
| `internal/*/*db/` | `db/<service>/queries` and `migrations`, by sqlc |
| `gen/` | `proto/`, by buf |

## Conventions

- **Layers:** the handler translates, the service decides, the store talks to the database. Rules shared by REST and gRPC live in the service.
- **Errors:** return the kinds in [`apperr`](../internal/platform/apperr/apperr.go). Only `httpx` and `grpcx` turn them into status codes. For a new business rule, declare an `apperr.NewRule` with a stable code.
- **Events:** write them with `enqueue`, in the transaction that causes them. Never publish to NATS directly.
- **Logs:** use the `Context` variants, such as `slog.InfoContext`, so lines carry request and trace IDs.
- **Money:** `int64` minor units, with a currency. Use the `fx` package for conversions and formatting.
- **Commits:** `feat(wallet): ...`, `build: ...`, `test: ...`.

## Common changes

**Add a currency**

1. Wallet migration: add `settlement`, `holds`, `fx` and `fx_fees` accounts for it.
2. `internal/fx/convert.go`: its number of decimal places, if missing.
3. `internal/fx/devrates.json`: rates to and from every other currency. Transfers need the USD rate too, for risk limits.
4. `internal/notification/message.go`: `money` assumes two decimals for everything but JPY.

**Add a risk rule**

1. Add a `Check` in `internal/transfer/risk/rules.go`, with a stable reason.
2. If it needs new data, add it to `Signals`, and gather it in `internal/transfer/screen.go`. Rules do no I/O.
3. If it has a threshold, add it to `Limits` and `cmd/transfer/config.go`.

**Add an event**

1. Define its type and data in `walletevents` or `transferevents`.
2. `enqueue` it in the transaction that causes it.
3. To email about it: `compose` in `internal/notification/message.go`, and for wallet events, the subjects in `cmd/notification/main.go`. To offer it as a webhook: `EventTypes` in `internal/webhook/api.go`.

**Add a public endpoint**

Add it to the service, then route it in `internal/gateway/gateway.go`. Until then, it isn't public.

## CI

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on pull requests, pushes to `main`, and daily.

| Job | Does |
|---|---|
| `lint` | `go vet`, `staticcheck`, `go mod verify`, `govulncheck`, and buf's lint and breaking-change checks |
| `test` | Unit tests |
| `integration` | All tests, with the race detector |
| `images` | Builds all six; pushes to GitHub's registry from `main` only. Skipped in the daily run |
| `loadtest` | Starts the whole system, and runs the k6 test |

## How the code maps to the course

The project follows [Go Microservices Full Course: Build a Payments System From Scratch](https://www.youtube.com/watch?v=AVy0hy4qSnQ). Each commit adds one topic, in order. The numbers match the episode numbers mentioned in code comments (15 is load testing, 16 probes, 21 mTLS), so `git show <commit>` shows what an episode changed.

| # | Commit | Topic | Start reading at |
|---|---|---|---|
| 1 | `6b7c57f` | Project setup, wallet skeleton | `cmd/wallet/main.go` |
| 2 | `d3cf20c` | Double-entry ledger schema | `db/wallet/migrations/000001_init_ledger.up.sql` |
| 3 | `3b48426` | sqlc, pgx, ledger store | `internal/wallet/store.go` |
| 4 | `3488572` | Config, logging, middleware, errors | `internal/platform/httpx` |
| 5 | `7d61d57` | Wallet API, pagination | `internal/wallet/http.go` |
| 6 | `a3b6692` | Safe concurrent transfers | `internal/wallet/transfer.go` |
| 7 | `0da159d` | Idempotency keys | `internal/platform/idempotency` |
| 8 | `e945001` | Auth: passwords and tokens | `internal/auth/service.go` |
| 9 | `766aaa9` | gRPC | `proto/wallet/v1/wallet.proto` |
| 10 | `03336af` | API gateway | `internal/gateway/gateway.go` |
| 11 | `f521950` | Events and the outbox | `internal/platform/outbox/relay.go` |
| 12 | `2d19483` | Transfer saga | `internal/transfer/saga.go` |
| 13 | `b95f8a5` | Notifications, dead letters | `internal/notification/consume.go` |
| 14 | `a14d27f` | Tracing, metrics, dashboards | `internal/platform/telemetry` |
| 15 | `07d65d2` | Integration, race, fuzz and load tests | `internal/platform/testkit` |
| 16 | `4d19aa6` | Images, probes, CI | `Dockerfile`, `internal/platform/health` |
| 17 | `720ea83` | Webhooks | `internal/webhook/worker.go` |
| 18 | `5d59fc6` | Currency conversion | `internal/fx`, `internal/wallet/fx.go` |
| 19 | `58c1620` | Risk checks and review | `internal/transfer/risk` |
| 20 | `057991a` | Scheduled jobs, reconciliation, reports | `internal/wallet/reconcile.go` |
| 21 | `33962fc` | mTLS, database roles, audit log | `internal/platform/mtls` |
| 22 | `8f7d97c` | Performance | `internal/platform/debug`, `loadtest/` |
| 23 | `14e2f82` | Kubernetes | `deploy/helm/payments` |
| 24 | `d649d16` | Chaos testing | `cmd/chaos`, `chaos/gameday.sh` |
