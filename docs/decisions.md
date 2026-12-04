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

## D-011 API Gateway account-level CloudWatch role managed by Terraform — PROPOSED 2026-12-04
Access logs need the Region-wide `aws_api_gateway_account` CloudWatch role. Before planning, I checked that none was set in us-east-2 and that no REST APIs existed. Terraform now owns this setting, so `terraform destroy` won't reset it; the role ARN would just become stale. Document this in the teardown steps.

## D-012 Ingress mapping semantics — PROPOSED 2026-12-04
- SQS query protocol with `MessageBody=$util.urlEncode($input.body)`. AWS's own knowledge-center example uses `$input.body` without encoding, which would corrupt `&` and `+`.
- `passthrough_behavior = NEVER`, with templates for `application/json` and `text/plain` only. Other content types get 415. The RDP's actual Content-Type gets confirmed in M2.
- 200 only when SQS returns a `MessageId` (checked in VTL via `responseOverride`). Every other integration outcome → **502**, so the RDP counts it as a failure and the broker keeps and retries the message.
- No schema validation at ingress: it's a dumb, durable pipe. Malformed events are the consumer's job and end up in the SQS DLQ (poison-message test).
- Fault injection: `ingress_force_failure=true` targets a non-existent queue. It's off by default and switched through a reviewed Terraform plan.

## D-013 No aws:SourceAccount condition on API Gateway service-role trust — ACCEPTED 2026-12-04 (pending apply)
Observed: with `aws:SourceAccount` in the trust policy, every ingress call returned HTTP 500 with "API Gateway does not have permission to assume the provided role" (from TestInvokeMethod). The CloudWatch logging role had the same problem, so access logs stayed empty. Fix: plain `apigateway.amazonaws.com` trust. Mitigation: attaching a role to an API requires `iam:PassRole`, which other accounts can't get. A generic "always add SourceAccount" rule doesn't fit every AWS service. Test it.

## D-014 RDP redelivery policy — REVISED 2026-12-04: keep defaults (no redelivery delay), backoff deferred
The operator chose option B (backoff, 20 attempts), but on broker 10.26 an **RDP queue binding refuses to come up when the queue has `redeliveryDelayEnabled: true`**: binding `up=false`, `lastFailureReason: "Redelivery delay support required"`, 388 failed binds, nothing delivered. The SEMP spec accepted the setting, so only a running test showed this. Reverted to `maxRedeliveryCount 10`, no delay (about 10 s retry window, then DMQ, manual replay). The operator also deprioritized backoff for this POC (happy-path focus). Options for later: a larger `maxRedeliveryCount`, `maxRedeliveryCount 0` plus TTL, or check whether a newer broker version supports redelivery delay for RDPs.
Observed in M2: with `maxRedeliveryCount: 10` and no redelivery delay, a failing ingress got 11 attempts in about 10 s (bursts of 3, one per connection) and the message went to the DMQ. Any API Gateway blip or redeploy over about 10 s needs a manual replay.
Options, all supported by broker 10.26 (verified in its SEMP spec):
- **A. Backoff plus long bound (recommended):** `redeliveryDelayEnabled: true`, initial 1000 ms, multiplier 200 (x2), max 60000 ms; `maxRedeliveryCount: 0` (forever); `respectTtlEnabled: true`, `maxTtl: 86400`, so after 24 h a message expires to the DMQ. REST consumer `rejectedStatusCodeList: "413,415"` sends permanent ingress errors straight to the DMQ. Rides out outages up to 24 h without manual work. Trade-off: one permanently failing message is retried at most once a minute for a day.
- B. Backoff with a finite count, e.g. 20 attempts ≈ 15 min, then DMQ.
- C. Keep the current settings (fast DMQ, manual replay).

## D-015 Demo build path — ACCEPTED 2026-12-04 (operator)
Goal: a clickable end-to-end demo. Publish page button → Solace topic → `demo.processing.v1` → RDP → API Gateway → SQS → consumer Lambda → DynamoDB → observer page.
- **Publisher:** C# Lambda (dotnet10, x86_64) in the private subnets that publishes through **Solace REST messaging** (`POST /TOPIC/...`, `Solace-Delivery-Mode: persistent`, `Solace-DMQ-Eligible: true`) as `pg-publisher` to the broker's private IP on port 9000. This is the plan's documented REST fallback instead of the native .NET SMF SDK. The persistent semantics were verified in M1 and M2 (200 only after spooling, 7 ms median). Port 9000 is plaintext HTTP **inside the VPC only**, reachable solely from the publisher Lambda's security group. TLS (9443 with a broker server certificate) is deferred.
- **Web:** a **local demo server** (ASP.NET Core minimal API on localhost) serves `publisher.html` and `observer.html`. It invokes the publisher Lambda and reads DynamoDB using the operator's own AWS credentials. No public demo API, no query Lambda (deviation from PLAN §6 for demo simplicity).
- **Consumer:** C# Lambda with SQS event source mapping (batch 5, window 0, max concurrency 2, ReportBatchItemFailures), conditional `PutItem` on `eventId`, and duplicate tolerance, writing to a DynamoDB on-demand table (the observer's data source).
- **Language:** C#/.NET 10 throughout.

## D-007 Repository under version control — ACCEPTED 2026-12-03
`git init -b main` was run in `Solace-Test/`; no commits yet. Checked with `git check-ignore` that `*.tfstate`, `*.tfvars`, `.env` and `bin/` are ignored and that `*.tfvars.example` is still tracked.
