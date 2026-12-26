# Configuration

Services read their configuration from environment variables only.

- Everything has a default except the variables marked **required**.
- A set but empty variable counts as unset.
- A service with invalid configuration lists *every* problem and exits with code 2.
- Durations use Go syntax: `500ms`, `30s`, `5m`, `24h`.

**Contents:** [All services](#all-services) · [gateway](#gateway) · [auth](#auth) · [wallet](#wallet) · [transfer](#transfer) · [notification](#notification) · [webhook](#webhook) · [Ports](#ports) · [Secrets](#secrets) · [Command-line flags](#command-line-flags)

## All services

| Variable | Default | Meaning |
|---|---|---|
| `APP_ENV` | `development` | `development` or `production`; see below |
| `LOG_LEVEL` | `info` | Minimum log level |
| `LOG_FORMAT` | `text`, or `json` in production | `text` or `json` |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | Trace collector, such as `http://localhost:4318`. Unset turns tracing off |

These follow the same pattern in every service. Replace `<SERVICE>` with `GATEWAY`, `AUTH`, `WALLET`, `TRANSFER`, `NOTIFICATION` or `WEBHOOK`:

| Variable | Default | Meaning |
|---|---|---|
| `<SERVICE>_HTTP_ADDR` | see [Ports](#ports) | HTTP listen address |
| `<SERVICE>_SHUTDOWN_TIMEOUT` | `10s` | Time in-flight requests get to finish |
| `<SERVICE>_DRAIN_DELAY` | `0` | Time to keep serving after readiness starts failing. The Helm chart sets `5s` |
| `<SERVICE>_DATABASE_URL` | **required** | Postgres URL (not the gateway) |
| `<SERVICE>_DB_MAX_CONNS` | `10` | Pool size, 1–100 (not the gateway) |

**What `APP_ENV=production` changes**

- Logs default to JSON, and one trace in ten is kept instead of all of them
- gRPC reflection is off
- Webhook URLs must be `https`, and may not reach private or loopback addresses
- Built-in exchange rates are refused, so **wallet and transfer don't start** until a real rate provider is added ([details](operations.md#known-limitations))

## gateway

| Variable | Default | Meaning |
|---|---|---|
| `GATEWAY_AUTH_PUBLIC_KEY_FILE` | **required** | Public key that verifies access tokens |
| `GATEWAY_WALLET_ADDR` | `dns:///localhost:9081` | Wallet gRPC address |
| `GATEWAY_WALLET_URL` | `http://localhost:8081` | Wallet REST address (statements and FX) |
| `GATEWAY_AUTH_URL` | `http://localhost:8082` | |
| `GATEWAY_TRANSFER_URL` | `http://localhost:8083` | |
| `GATEWAY_WEBHOOK_URL` | `http://localhost:8085` | |
| `GATEWAY_REDIS_URL` | `redis://localhost:6379/0` | Rate-limit buckets |
| `GATEWAY_IP_LIMIT` | `20` | Requests a minute per IP address, on public routes |
| `GATEWAY_USER_LIMIT` | `120` | Requests a minute per user, on authenticated routes |
| `GATEWAY_CORS_ORIGINS` | `http://localhost:5173` | Allowed browser origins, comma-separated without spaces |
| `GATEWAY_METRICS_ADDR` | `:9080` | Metrics and health probes |
| `GATEWAY_INTERNAL_ADDR` | `:9088` | Profiler, over mTLS |
| `GATEWAY_TLS_DIR` | `secrets/tls/gateway` | mTLS certificate directory |

## auth

| Variable | Default | Meaning |
|---|---|---|
| `AUTH_PRIVATE_KEY_FILE` | **required** | Ed25519 key that signs access tokens |
| `AUTH_ACCESS_TOKEN_TTL` | `15m` | 1m–1h. An issued access token can't be revoked, so keep it short |
| `AUTH_REFRESH_TOKEN_TTL` | `720h` (30 days) | Must be longer than the access token's |
| `AUTH_INTERNAL_ADDR` | `:9082` | Internal routes, over mTLS |
| `AUTH_TLS_DIR` | `secrets/tls/auth` | mTLS certificate directory |

## wallet

| Variable | Default | Meaning |
|---|---|---|
| `WALLET_AUTH_PUBLIC_KEY_FILE` | **required** | Public key that verifies access tokens |
| `WALLET_GRPC_ADDR` | `:9081` | gRPC, over mTLS |
| `WALLET_INTERNAL_ADDR` | `:9091` | Internal routes, over mTLS |
| `WALLET_TLS_DIR` | `secrets/tls/wallet` | mTLS certificate directory |
| `WALLET_REDIS_URL` | `redis://localhost:6379/0` | Idempotency cache |
| `WALLET_NATS_URL` | `nats://localhost:4222` | |
| `WALLET_NATS_REPLICAS` | `1` | Copies of the `WALLET` stream, 1–5. Use 3 in production |
| `WALLET_DB_REPORT_CONNS` | `2` | Separate pool for reports; at most `WALLET_DB_MAX_CONNS` |
| `WALLET_FX_QUOTE_TTL` | `30s` | How long a quoted price holds |
| `WALLET_FX_FEE_BPS` | `50` | Conversion fee in basis points, 0–1000. 50 is 0.5% |
| `WALLET_RECONCILE_EVERY` | `24h` | How often the ledger is reconciled (Compose: `15s`) |
| `WALLET_RECONCILE_AT` | `2h` | Offset into each period: 02:00 UTC with the default |

## transfer

| Variable | Default | Meaning |
|---|---|---|
| `TRANSFER_AUTH_PUBLIC_KEY_FILE` | **required** | Public key that verifies access tokens |
| `TRANSFER_WALLET_ADDR` | `dns:///localhost:9081` | Wallet gRPC address |
| `TRANSFER_REDIS_URL` | `redis://localhost:6379/0` | Velocity counters |
| `TRANSFER_NATS_URL` | `nats://localhost:4222` | |
| `TRANSFER_NATS_REPLICAS` | `1` | Copies of the `TRANSFER` stream, 1–5 |
| `TRANSFER_INTERNAL_ADDR` | `:9083` | Review API, over mTLS |
| `TRANSFER_TLS_DIR` | `secrets/tls/transfer` | mTLS certificate directory |
| `TRANSFER_REVIEW_TIMEOUT` | `24h` | An undecided review is rejected after this |

Risk limits. Amounts are in **US cents**, whatever the transfer's currency; [the rules](architecture.md#risk-checks) explain how they're used:

| Variable | Default | Meaning |
|---|---|---|
| `TRANSFER_RISK_MAX_COUNT` | `5` | Transfers allowed per count window |
| `TRANSFER_RISK_COUNT_WINDOW` | `10m` | At most the amount window |
| `TRANSFER_RISK_MAX_AMOUNT` | `200000` ($2,000) | Total per amount window before review |
| `TRANSFER_RISK_AMOUNT_WINDOW` | `24h` | |
| `TRANSFER_RISK_REVIEW_ABOVE` | `100000` ($1,000) | One transfer of this size or more needs review |
| `TRANSFER_RISK_FIRST_TIME_ABOVE` | `25000` ($250) | Most a new wallet or new recipient gets without review |
| `TRANSFER_RISK_NEW_WALLET_AGE` | `24h` | A receiving wallet younger than this is new |

## notification

| Variable | Default | Meaning |
|---|---|---|
| `NOTIFICATION_NATS_URL` | `nats://localhost:4222` | |
| `NOTIFICATION_AUTH_URL` | `https://localhost:9082` | Auth's internal port, for email addresses |
| `NOTIFICATION_SMTP_ADDR` | `localhost:1025` | Mail server; Mailpit in development |
| `NOTIFICATION_TLS_DIR` | `secrets/tls/notification` | mTLS certificate directory |

## webhook

| Variable | Default | Meaning |
|---|---|---|
| `WEBHOOK_AUTH_PUBLIC_KEY_FILE` | **required** | Public key that verifies access tokens |
| `WEBHOOK_NATS_URL` | `nats://localhost:4222` | |
| `WEBHOOK_RETRY_SCHEDULE` | `5s,5m,30m,2h,5h,10h,10h` | Wait before each retry. After the last one, the delivery fails |

## Ports

| Service | HTTP | gRPC (mTLS) | Internal (mTLS) |
|---|---|---|---|
| gateway | 8080 public, 9080 metrics and probes | – | 9088 |
| wallet | 8081 | 9081 | 9091 |
| auth | 8082 | – | 9082 |
| transfer | 8083 | – | 9083 |
| notification | 8084 | – | – |
| webhook | 8085 | – | – |

| Infrastructure | Port |
|---|---|
| Postgres | 5432 |
| Redis | 6379 |
| NATS | 4222, 8222 monitoring |
| Mailpit | 1025 SMTP, 8025 web |
| Jaeger | 4317 and 4318 OTLP, 16686 web |
| Prometheus | 9090 |
| Grafana | 3000 |
| Toxiproxy (`chaos` profile) | 8474 API |

Compose publishes every service's ports for development. In a real deployment, only the gateway's 8080 should be reachable from outside.

## Secrets

All of these are generated, and `secrets/` is git-ignored.

| Path | Made by | Used by |
|---|---|---|
| `secrets/auth_ed25519.pem` | `make keys` | auth only: signs tokens |
| `secrets/auth_ed25519.pub.pem` | `make keys` | gateway, wallet, transfer, webhook: verify tokens |
| `secrets/tls/<name>/{ca,cert,key}.pem` | `make certs` | That service's mTLS identity |
| `secrets/tls/ops/` | `make certs` | People and tools calling internal routes |

## Command-line flags

| Flag | Services | Does |
|---|---|---|
| `-migrate` | all but gateway | Applies the service's embedded migrations, then exits |
| `-healthcheck` | all | Exits 0 if the running service is ready. Used by Docker |
| `-replay-dead-letters` | notification | Sends dead letters again, then exits |
