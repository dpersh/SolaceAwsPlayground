# STATUS

**Current milestone:** M0 — Discovery and scaffold (no AWS resources created)
**Last updated:** 2026-12-03

## Completed (M0)

- [x] Inspected the repo. Only PLAN.md existed, so nothing was overwritten.
- [x] Checked local tools: AWS CLI 2.43.2 ✅, .NET SDK 11.0.100 ✅, Terraform ❌, Docker ❌, git ✅ (folder isn't a repo yet).
- [x] Checked AWS identity (read-only): project 808122334098, **Free plan**, $120 credits, expires 2027-06-04.
- [x] Feasibility gate (docs). See `docs/integration-notes.md`. Every required service is on the Free plan.
- [x] Broker sizing and cost estimate. See `docs/cost-estimate.md`. Recommended **m7i-flex.large**: ~$78/month running 24/7, ~$11–12/month if stopped when idle.
- [x] Scaffold: `.gitignore`, folder layout, `SolacePlayground.slnx`, the `src/Contracts` event record and validator, the JSON Schema, `docs/architecture.mmd`, and `docs/decisions.md`.

## Test evidence

- `dotnet test SolacePlayground.slnx` on 2026-12-03: **16 passed, 0 failed**. Covers the plan's sample event, round-trip encoding (Unicode, `&`, `+`, CRLF/LF, HTML), the 1000-char limit, and invalid or malformed bodies. Payload-hash tests also check that conflicting duplicates are detected.
- No AWS integration tests have run. None are claimed.

## Blockers / operator decisions needed before M1

1. ~~Region~~: us-east-2 confirmed (D-001).
2. ~~Cost~~: m7i-flex.large, stopped when idle, approved (D-002).
3. **Install Terraform** (needed for M1). Docker is optional, for local broker testing and container-image Lambda builds.
4. ~~D-004~~: option B, API key header plus Elastic IP resource policy, accepted.
5. ~~D-005~~: option A, encrypted env var, accepted.
6. ~~D-007~~: git repo initialized (branch `main`, no commits yet).

## Unresolved questions (verify in M1/M2)

- Whether RDP SigV4 (`aws` scheme) works against `execute-api` (docs show only `s3`).
- The `Content-Type` and body format of RDP POSTs.
- Whether the Solace .NET native library loads on Lambda dotnet10 x86_64.
- The pinned Solace Standard image tag, and the CA trust for API Gateway certificates.

## Next steps

Once the decisions above are made: write the M1 Terraform (VPC, subnets, SG, EC2 broker with EBS spool, EIP, SSM role, budget alert, account/Region guard). Then run `terraform plan` and present it for approval. **Nothing gets applied before approval.**
