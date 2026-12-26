# Payments

A payments backend in Go: wallets on a double-entry ledger, transfers that survive crashes, currency conversion, risk checks, email notifications and signed webhooks.

- **Six services** in one Go module, each with its own binary and, except the gateway, its own PostgreSQL database
- **Built around failure**: retries, races, crashes and outages must never lose, invent or double-move money
- **Few dependencies**: `net/http`, `log/slog`, `pgx` and `sqlc`; no web framework, no ORM

This project follows the course [Go Microservices Full Course: Build a Payments System From Scratch](https://www.youtube.com/watch?v=AVy0hy4qSnQ). See [how the code maps to the course](docs/development.md#how-the-code-maps-to-the-course).

> **Development defaults.** Passwords, exchange rates and certificates in this repository are for local use only. Read [known limitations](docs/operations.md#known-limitations) before deploying anywhere real.

## Architecture

```mermaid
flowchart LR
    client([Client]) -->|REST| gw[gateway :8080]

    gw -->|REST| auth[auth :8082]
    gw -->|"gRPC (mTLS), REST"| wallet[wallet :8081]
    gw -->|REST| transfer[transfer :8083]
    gw -->|REST| webhook[webhook :8085]

    transfer -->|"gRPC (mTLS): holds"| wallet
    notification[notification :8084] -->|"mTLS: email lookup"| auth

    wallet -->|outbox| nats[(NATS JetStream)]
    transfer -->|outbox| nats
    nats --> notification
    nats --> webhook

    notification -->|SMTP| mail([Email])
    webhook -->|signed POST| merchant([User's server])
```

| Service | Responsibility | Stores |
|---|---|---|
| **gateway** | Only public entry point: checks tokens, rate limits, CORS, timeouts, routing | Redis (rate limits) |
| **auth** | Users, passwords, access and refresh tokens | `auth` database |
| **wallet** | The ledger: wallets, deposits, holds, currency conversion, statements | `wallet` database, Redis (cache) |
| **transfer** | Runs each transfer as a saga; risk checks and manual review | `transfer` database, Redis (velocity) |
| **notification** | Emails users about their transfers | `notification` database |
| **webhook** | Delivers transfer events to users' servers | `webhook` database |

## Quick start

**You need** Docker with Compose, Go 1.26, `make` and `openssl`. The walkthrough below also uses `curl`, `jq` and `uuidgen`.

```sh
make keys
make certs
docker compose --profile app up -d --build --wait
```

- `make keys` creates the key pair that signs access tokens. Run it once: it refuses to replace an existing key.
- `make certs` creates development certificates for mTLS, valid for 7 days. Run it again to renew them.
- Migrations run automatically before each service starts.
- On Linux, containers also need permission to read the keys: `chmod -R a+rX secrets`.

### Send your first transfer

In zsh, the macOS default, run `setopt interactive_comments` first, so the comments in these examples can be pasted.

```sh
api=http://localhost:8080
pw='correct horse battery staple'

# Register, log in, and open a USD wallet. Prints "<token> <wallet id>".
signup() {
  curl -sf $api/v1/auth/register -d "{\"email\":\"$1\",\"password\":\"$pw\"}" >/dev/null
  t=$(curl -sf $api/v1/auth/login -d "{\"email\":\"$1\",\"password\":\"$pw\"}" | jq -r .access_token)
  w=$(curl -sf $api/v1/wallets -H "Authorization: Bearer $t" -d '{"currency":"USD"}' | jq -r .id)
  echo "$t $w"
}
read -r ALICE ALICE_WALLET <<< "$(signup alice@example.com)"
read -r BOB BOB_WALLET <<< "$(signup bob@example.com)"

# Alice deposits $50.00. Amounts are in minor units: 5000 cents.
curl -s $api/v1/wallets/$ALICE_WALLET/deposits \
  -H "Authorization: Bearer $ALICE" -H "Idempotency-Key: $(uuidgen)" \
  -d '{"amount":5000,"currency":"USD"}' | jq

# Alice pays Bob $15.00. The answer is 202: the transfer runs in the background.
ID=$(curl -s $api/v1/transfers \
  -H "Authorization: Bearer $ALICE" -H "Idempotency-Key: $(uuidgen)" \
  -d "{\"from\":\"$ALICE_WALLET\",\"to\":\"$BOB_WALLET\",\"amount\":1500,\"currency\":\"USD\"}" | jq -r .id)

# A moment later its state is "completed".
curl -s $api/v1/transfers/$ID -H "Authorization: Bearer $ALICE" | jq
```

Then look at what happened:

| Open | To see |
|---|---|
| <http://localhost:8025> | Mailpit: the emails Alice and Bob received |
| <http://localhost:16686> | Jaeger: the transfer's trace across services |
| <http://localhost:3000> | Grafana: the *Payments* dashboard |
| <http://localhost:9090> | Prometheus: raw metrics |

More ready-made requests are in [`api/*.http`](api), for an editor with a REST Client extension.

**Stop it** with `docker compose --profile app down`. Add `-v` to delete the data too.

## Documentation

| Read | For |
|---|---|
| [Architecture](docs/architecture.md) | The ledger, the transfer saga, events, idempotency, and what happens when parts fail |
| [API reference](docs/api.md) | Every endpoint, error codes, webhooks and signature checks |
| [Configuration](docs/configuration.md) | Every environment variable, port and secret |
| [Operations](docs/operations.md) | Running it, Kubernetes, monitoring, runbooks, known limitations |
| [Security](docs/security.md) | Tokens, mTLS, database roles, audit log |
| [Development](docs/development.md) | Local workflow, tests, migrations, code generation, CI |

## Repository layout

```text
cmd/                 one main package per binary
  gateway auth wallet transfer notification webhook    the services
  chaos              sends load while things break, then checks the books
  devca              issues development mTLS certificates
  eventlog           prints wallet events as they happen
  webhook-receiver   example of a server that receives our webhooks
internal/            the services' code
  platform/          shared plumbing: HTTP, gRPC, mTLS, outbox, idempotency, jobs, telemetry
  fx/                currency arithmetic, without floats
db/<service>/        migrations and SQL queries (input to sqlc)
proto/  gen/         gRPC contract, and the Go code generated from it
api/                 example requests
deploy/              Postgres init, Prometheus, Grafana, Helm chart, kind, Toxiproxy
loadtest/  chaos/    k6 load test, SQL reports, game-day script
secrets/             generated keys and certificates (git-ignored)
```
