# Operations

**Contents:** [Docker Compose](#docker-compose) · [Kubernetes](#kubernetes-with-kind) · [Health](#health-and-shutdown) · [Monitoring](#monitoring) · [Runbooks](#runbooks) · [Known limitations](#known-limitations)

Run every command from the repository root.

## Docker Compose

| Command | Starts |
|---|---|
| `docker compose up -d` | Infrastructure only, for [running services on your machine](development.md#run-services-on-your-machine) |
| `docker compose --profile app up -d --build --wait` | Everything |
| `make loadtest-up` | Everything, with limits raised for load tests |
| `make chaos-up` | Everything, with Toxiproxy between services |

- Each service's migrations run first, in a one-off `<service>-migrate` container.
- Database roles come from `deploy/postgres/`, which runs **only when the data volume is created**. After changing those files, start again with `docker compose --profile app down -v`. This deletes all data.
- Compose reconciles the ledger every 15 seconds, instead of nightly.

## Kubernetes, with kind

You need `kind`, `kubectl` and `helm`, plus the keys and certificates from the [quick start](../README.md#quick-start). Stop Compose first: both use port 8080.

```sh
kind create cluster --config deploy/kind/cluster.yaml
kubectl create namespace payments

# Postgres roles and databases, then the Secrets, then the infrastructure
kubectl create configmap postgres-init -n payments --from-file=deploy/postgres
make k8s-secrets
kubectl apply -n payments -f deploy/kind/infra.yaml

make images    # build all six, and load them into the cluster
make deploy    # install, or upgrade
```

The API is on `http://localhost:8080`. To read emails: `kubectl port-forward -n payments deploy/mailpit 8025`.

- **Image tag:** `make images` and `make deploy` use `git describe --always --dirty`. Run both from the same commit, or pass the same `TAG=`.
- **Migrations** run in an init container, as the schema's owner.
- **Upgrades** add one new pod before removing an old one, so migrations must work with the previous version's code too.
- **Autoscaling** applies to the wallet only: 2–4 replicas at 70% CPU. It needs metrics-server, which this repository doesn't install.
- **After changing Secrets**, restart: `kubectl rollout restart -n payments deployment`.
- **Remove it all:** `kind delete cluster --name payments`.

Settings are in `deploy/helm/payments/values.yaml`; `values-kind.yaml` holds what's different locally.

## Health and shutdown

| Probe | Checks |
|---|---|
| `/healthz` | The process answers. Deliberately nothing else: restarting won't fix a database |
| `/readyz` | Postgres; for notification and webhook, NATS too. The gateway checks nothing |

On `SIGTERM`, a service fails readiness, waits for the drain delay, finishes in-flight requests, stops background work, and closes its connections last.

## Monitoring

**Metrics** (Prometheus):

| Metric | Watch for |
|---|---|
| `reconciliation_discrepancies` | **Anything but 0.** Money may be wrong |
| `outbox_lag_seconds`, `outbox_pending_events` | Growth: NATS or a relay is stuck |
| `notification_dead_letters_total` | Any increase |
| `transfer_step_retries_total` | A spike: the wallet is struggling |
| `transfers_finished_total` | `failed` or `reversed` rising against `completed` |
| `risk_decisions_total` | A jump in `review`: Redis may be down |
| `http_request_duration_seconds` | Errors and latency, by route |
| `webhook_attempts_total` | `failed`: deliveries given up on |
| `db_pool_waits_total`, `db_pool_wait_seconds_total` | Requests waiting for a connection |
| `job_runs_total`, `jobs_leader` | Failed jobs, or a leader count other than 1 |

The Grafana dashboard covers the main ones. **No alert rules are included.**

**Traces** follow a transfer through the gateway, services, saga, events and email. A saga may run long after its request, and still appears in the same trace.

**Logs** carry `request_id` and a trace ID, and `user_id` where there is one. Start from the `X-Request-ID` a user reports:

```sh
docker compose --profile app logs | grep '<request id>'
```

## Runbooks

### Reconciliation found something

```sh
make reconciliation    # which check, which account or transaction, expected and actual
```

1. `outbox_lag` is a delivery delay, not wrong money: see [below](#events-arent-being-delivered).
2. For anything else, treat it as an incident. Find the transaction by its `ref`, and the code or person that wrote it.
3. **Never edit the ledger.** Post a reversing transaction once you understand the cause.

### A transfer is stuck

```sh
docker compose exec -T postgres psql -U payments -d transfer -c \
  "SELECT step, outcome, detail, created_at FROM transfer_steps WHERE transfer_id = '<id>' ORDER BY id"
```

- `failed` steps retry on their own; `detail` says why. Usually the wallet is unreachable.
- `in_review` is waiting for a person.
- Don't change `state` by hand: the held money wouldn't follow.

### Review a transfer

Reviewers need the `ops` certificate **and** an account with the `reviewer` role.

```sh
# Grant the role once. The user must log in again, or refresh, to get it.
docker compose exec -T postgres psql -U payments -d auth -c \
  "UPDATE users SET roles = '{reviewer}' WHERE email = 'dana@example.com'"

# What's waiting, and why
docker compose exec -T postgres psql -U payments -d transfer -c \
  "SELECT DISTINCT ON (t.id) t.id, t.amount, t.currency, d.reasons, t.next_attempt_at AS times_out
   FROM transfers t JOIN risk_decisions d ON d.transfer_id = t.id
   WHERE t.state = 'in_review' AND d.decision = 'review'"

# Decide: approve or reject. TOKEN is the reviewer's access token.
curl --cacert secrets/tls/ops/ca.pem --cert secrets/tls/ops/cert.pem --key secrets/tls/ops/key.pem \
  --connect-to ::localhost: -H "Authorization: Bearer $TOKEN" \
  -d '{"note": "Called the customer, it is genuine."}' \
  https://transfer:9083/internal/transfers/<id>/approve
```

The hostname must be `transfer`, to match the certificate; `--connect-to` sends the request to your machine.

### Events aren't being delivered

1. Is NATS up? `curl 'http://localhost:8222/healthz?js-enabled-only=true'`
2. Look for `publish failed` in the wallet's and transfer's logs.
3. Once NATS is back, the backlog clears without help. Don't delete outbox rows.

### Dead letters

```sh
make dead-letters           # what failed, and why
make replay-dead-letters    # after fixing the cause
```

Replaying is safe: events already emailed are skipped.

### Certificates expired

Development certificates last 7 days. Calls between services then fail with TLS errors, and the gateway answers 502.

```sh
make certs
docker compose restart gateway wallet auth transfer notification webhook
```

Restart only the services: recreating NATS would discard events that haven't been handled yet.

### Pull the trial balance

```sh
curl --cacert secrets/tls/ops/ca.pem --cert secrets/tls/ops/cert.pem --key secrets/tls/ops/key.pem \
  --connect-to ::localhost: "https://wallet:9091/internal/trial-balance.csv?date=$(date -u +%F)"
```

Each currency's `total` line must have a balance of zero.

### Something is slow

```sh
make slow-queries    # slowest on average, all databases
make sagas           # how long transfers created in the last two minutes took

# A 10-second CPU profile of the wallet
curl --cacert secrets/tls/ops/ca.pem --cert secrets/tls/ops/cert.pem --key secrets/tls/ops/key.pem \
  --connect-to ::localhost: -o cpu.pprof 'https://wallet:9091/internal/debug/pprof/profile?seconds=10'
go tool pprof -http=: cpu.pprof
```

## Known limitations

Found by reading the code while writing these docs.

**Blocks production**

- **No real exchange rates.** The only provider is `internal/fx/devrates.json`, refused when `APP_ENV=production`, so wallet and transfer exit at startup. The Helm chart's default is `production`; `values-kind.yaml` overrides it. Implement `fx.Provider` first.
- **Deposits aren't connected to a bank.** Any signed-in user can credit their own wallet.

**Behaviour to know about**

- **Long statements can be cut off.** The gateway allows a statement one minute, but its server's `WriteTimeout` is 15 seconds, which ends the response first.
- **IP limits don't see through a load balancer.** The gateway uses the connection's address and ignores `X-Forwarded-For`, so behind a proxy that hides client addresses, all clients share one limit.
- **Browsers can't delete webhook endpoints.** CORS allows only `GET` and `POST`. Servers aren't affected.
- **Deposit errors are less specific.** A reused key answers `failed_precondition` instead of `idempotency_key_reused`, because the code is lost between gRPC and REST.
- **Balances slow down as wallets grow.** Every balance adds up all of a wallet's entries, and there are no snapshots.
- **Some tables only grow.** Published `outbox` rows, `webhook_deliveries` and `job_runs` are never cleaned up.
- **Freezing a wallet** has no API: it's the `accounts.frozen` column. It stops transfers and conversions, but not deposits.
- **NATS has no volume in Compose.** Removing its container discards undelivered events, and wallet and transfer must restart to recreate their streams. The kind setup does keep them on disk.
