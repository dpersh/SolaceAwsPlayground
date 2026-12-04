# Solace AWS Playground

A personal sandbox that tests this async path: publisher page → API → Lambda → **Solace** (topic fan-out, durable queues) → **RDP** → API Gateway → **SQS** → consumer Lambda → DynamoDB → observer page. See [PLAN.md](PLAN.md), with progress in [STATUS.md](STATUS.md) and decisions in [docs/decisions.md](docs/decisions.md).

> Not production-ready. Synthetic data only.

## Prerequisites

- AWS CLI v2, signed in to the sandbox project (`aws login`)
- .NET SDK 10+ (targets `net10.0`)
- Terraform ≥ 1.9 (needed from M1)
- Docker (optional)

## Build and test (M0)

```powershell
dotnet test SolacePlayground.slnx
```

## Runbooks

- **[End-to-end messaging demo](docs/runbook-e2e-demo.md)**: press Publish on one page, see the processed event on another (about 115 ms warm).
- [Broker Manager GUI and Try Me! demo](docs/runbook-broker-gui-demo.md): start the broker, open SSM tunnels, sign in, send test messages, shut down.

## Layout

`infra/` Terraform · `broker/` broker bootstrap and SEMP scripts · `src/` Lambdas and contracts · `web/` pages · `scripts/` deploy, test and teardown helpers · `tests/` · `docs/`

Deployment, local UI startup and teardown steps will be added in later milestones.
