# Security

**Contents:** [Users and tokens](#users-and-tokens) · [Service identity](#service-identity-mtls) · [Authorization](#authorization) · [Database roles](#database-roles) · [Edge protection](#edge-protection) · [Webhooks](#webhooks) · [Audit](#audit) · [Containers](#containers-and-supply-chain) · [Before production](#before-production)

## Users and tokens

- **Passwords** are 12–128 characters, hashed with Argon2id (64 MiB, 3 passes, 4 lanes). Parameters are stored in each hash, so they can be raised later.
- **Login** gives the same answer for an unknown email and a wrong password, and takes similar time.
- **Access tokens** are JWTs signed with Ed25519, valid for 15 minutes. Services verify them with the public key; only auth holds the private key.
- **Refresh tokens** are random, stored as SHA-256 hashes, and work once. Using a retired one again revokes every token from that login.
- **Logout** revokes the refresh tokens. Access tokens already issued work until they expire.

## Service identity (mTLS)

Being on the network proves nothing. Each service has a certificate containing its name, and internal ports require one, over TLS 1.3.

| Port | Routes | Allowed certificate |
|---|---|---|
| wallet 9081 | `WalletService` | `gateway` |
| wallet 9081 | `HoldService` | `transfer` |
| wallet 9091 | Trial balance, profiler | `ops` |
| auth 9082 | User lookup | `notification` |
| transfer 9083 | Review API | `ops`, **and** a token with the `reviewer` role |
| transfer 9083 | Profiler | `ops` |
| gateway 9088 | Profiler | `ops` |

- The gateway never routes `/internal/`, and those routes refuse any request that didn't arrive over mTLS.
- REST calls from the gateway to services, and the Postgres, Redis and NATS connections, are **plain text**. They rely on a private network.
- `make certs` creates a new CA each time and discards its key, so all certificates are replaced together. They last 7 days.

## Authorization

- Wallets, transfers, webhook endpoints and deliveries belong to a user. Anyone else gets `404`, not `403`, so IDs can't be probed.
- The gateway verifies the token, and each service verifies it again.
- `reviewer` is the only role. It is [granted by hand](operations.md#review-a-transfer) in the database; the auth service itself can't grant it.

## Database roles

| Role | Used by | Can |
|---|---|---|
| `<service>_owner` | Migrations | Change the schema |
| `<service>_app` | The running service | Read and write data, in its own database only |

Tighter still for some tables:

- `wallet_app` can't update or delete `transactions` or `entries`
- `auth_app` can't update `users`
- `transfer_app` can only insert into `audit_log`, and can't change `transfer_steps` or `risk_decisions`

The `payments` superuser is for development tools. The `make run-*` targets use it too, so these limits aren't exercised when services run outside Compose.

## Edge protection

- Rate limits: 20 requests a minute per IP address on public auth routes, 120 per user elsewhere
- Request bodies up to 64 KiB; unknown JSON fields are refused
- Timeouts on every phase of a request, and a deadline passed on to each service
- CORS allowlist, and strict security headers
- Internal errors are logged in full; clients see only a generic message and a request ID

## Webhooks

- Deliveries are signed with HMAC-SHA256 over ID, timestamp and body. The secret is shown once, on creation.
- The address is checked when connecting, after DNS, so a hostname can't be pointed at an internal address later.
- Link-local addresses, including cloud metadata, are always refused. Private and loopback ones are refused in production.
- Signing secrets are stored unencrypted in the `webhook` database, because they're needed to sign.

## Audit

Approving or rejecting a transfer writes to `audit_log`, in the same transaction as the decision: who, what, which transfer, from which service, and the request and trace IDs. The application can add rows but not read or change them.

## Containers and supply chain

- Distroless images, with no shell and a non-root user
- Read-only file system, all Linux capabilities dropped
- CI runs `govulncheck`, `go mod verify` and `staticcheck`, daily on `main` too; actions are pinned to commits
- `.dockerignore` is an allowlist, so secrets can't end up in an image

## Before production

- [ ] Replace every password in `deploy/postgres/00-roles.sql` and `make k8s-secrets`
- [ ] Issue certificates from a managed CA, with automatic renewal
- [ ] Use TLS for Postgres, Redis and NATS, and turn on their authentication
- [ ] Expose only the gateway, behind a load balancer that ends HTTPS
- [ ] Remove Grafana's anonymous admin access
- [ ] Work through the [known limitations](operations.md#known-limitations)
