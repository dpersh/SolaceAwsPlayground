# Decision log

Format: ID — decision — status — rationale / trade-offs.

## D-001 Region and account guard — ACCEPTED 2026-12-03
Deploy only to the project's selected Region, **us-east-2** (confirmed by the operator). Terraform checks `data.aws_caller_identity` and `data.aws_region` against `expected_account_id` and `expected_region`, and fails before creating anything if they don't match. Resources in other Regions aren't allowed in this project.

## D-002 Broker instance m7i-flex.large, x86_64, stopped when idle — ACCEPTED 2026-12-03
This is the only Free-plan type that meets the Solace minimum (2 CPU, 3.4 GiB plus OS) with headroom. The operator approved the "stop when idle" mode, about $11–12/month; see `cost-estimate.md`. M1 must include start/stop scripts and a $20/month budget alert. The Elastic IP keeps billing while the instance is stopped.

## D-003 Lambda runtime dotnet10, x86_64 — PROPOSED
`dotnet10` is supported until 2028-11. Using x86_64 avoids having to check whether the Solace native library has an arm64 build. If the zip package can't load the native library, switch the publisher to a container-image Lambda. That would need ECR, which the Free plan allows.

## D-004 RDP → ingress authentication — ACCEPTED 2026-12-03: option B
The operator chose B for this POC. Known weakness to record in findings: the API key is a shared, static, non-expiring secret, so the `aws:SourceIp` allowlist on the broker's Elastic IP is the main control. Option C (Lambda authorizer) can be added later without changing the broker. Option A stays an optional experiment for after M2.
The RDP `aws` (SigV4) scheme accepts only a static access key ID and secret. That means an IAM user with **long-lived keys** stored on the broker. This goes against the plan's "no long-lived AWS credentials" rule and the managed-IAM model of this project, and nobody has checked it against `execute-api` yet.
Options:
- **A. SigV4 with IAM user keys.** Strongest request signing, but it needs long-lived keys and manual rotation. Not recommended.
- **B. `http-header` with an API Gateway API key (usage plan plus throttling), a resource policy allowing only the broker's Elastic IP (`aws:SourceIp`), and TLS.** No extra Lambda, and the request is still a pure service integration. **Recommended for the spike.**
- **C. `http-header` secret checked by a Lambda REQUEST authorizer** (constant-time compare, secret in Secrets Manager, plus the IP resource policy). Easier to rotate, and the authorizer is a separately auditable component. Adds a Lambda and a little latency.

## D-005 Publisher Lambda broker credentials without NAT — ACCEPTED 2026-12-03: option A
Terraform state therefore holds a broker credential. Keep state local (git-ignored) or in an encrypted backend, and never commit it.
The publisher Lambda runs in a private subnet with no route to AWS APIs.
- **A. Lambda environment variable** with the publisher-only broker password, encrypted at rest with KMS. It's visible to anyone who has `lambda:GetFunctionConfiguration`, and it ends up in Terraform state. Costs $0. **Recommended for the sandbox**, provided state stays local or in an encrypted backend and is never committed.
- **B. Secrets Manager interface endpoint** in one AZ: about $7.30/month. Production-style.

## D-006 Bridge = Solace RDP → API Gateway REST → SQS service integration — ACCEPTED (from PLAN.md)
Fallback is an ingress Lambda, only if M2 shows the service integration can't keep the 2xx-only-after-SendMessage behavior.

## D-008 Use VPN "default" with locked-down auth — ACCEPTED 2026-12-04
Standard edition allows only one configurable VPN, so the playground uses `default`. Basic auth is set to `internal`, the `default` client user is disabled, and there are dedicated users `pg-publisher` (publish to `demo/message/submitted/v1` only) and `pg-tester` (`demo/>`). Clients can't create endpoints.

## D-009 Queue discard behavior: protect processing, audit best-effort — ACCEPTED 2026-12-04
Both queues subscribe to one topic, so a rejection from either fails the publish. `demo.processing.v1` NACKs the publisher when it can't accept a message (`rejectMsgToSenderOnDiscardBehavior: always`), so there's no silent loss. `demo.audit.v1` never NACKs (`never`), because otherwise a full audit queue would block or duplicate the processing flow. Trade-off: audit copies can be dropped when the queue is full or past TTL. Raise this with the client.

## D-010 Publishers must mark messages DMQ-eligible — ACCEPTED 2026-12-04
DMQ eligibility is a per-message attribute set by the publisher (REST header `Solace-DMQ-Eligible: true`, verified). Messages without it are discarded, not dead-lettered, when they exceed max redelivery. The M4 .NET publisher must set it, and the client's publishers need the same check.

## D-007 Repository under version control — ACCEPTED 2026-12-03
`git init -b main` was run in `Solace-Test/`; no commits yet. Checked with `git check-ignore` that `*.tfstate`, `*.tfvars`, `.env` and `bin/` are ignored and that `*.tfvars.example` is still tracked.
