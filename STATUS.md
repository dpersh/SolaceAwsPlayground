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
3. ~~Terraform~~: v1.17.2 installed via winget (2026-12-03). Docker is still optional, for local broker testing and container-image Lambda builds.
4. ~~D-004~~: option B, API key header plus Elastic IP resource policy, accepted.
5. ~~D-005~~: option A, encrypted env var, accepted.
6. ~~D-007~~: git repo initialized (branch `main`, no commits yet).

## Unresolved questions (verify in M1/M2)

- Whether RDP SigV4 (`aws` scheme) works against `execute-api` (docs show only `s3`).
- The `Content-Type` and body format of RDP POSTs.
- Whether the Solace .NET native library loads on Lambda dotnet10 x86_64.
- The pinned Solace Standard image tag, and the CA trust for API Gateway certificates.

## M1 — in progress (2026-12-03)

- [x] Terraform written in `infra/`: Region/account guard, VPC (1 public and 2 private subnets, no NAT, default SG locked), broker m7i-flex.large (IMDSv2, encrypted gp3 root, separate 10 GiB spool volume, EIP, no inbound ports), SSM-only admin, Secrets Manager admin password, 7-day log group, optional budget.
- [x] Broker bootstrap: `infra/templates/broker-user-data.sh.tftpl`. Image pinned to `solace-pubsub-standard:10.26.0.9280` by digest (lts as of 2026-11-24).
- [x] Helper script `scripts/broker.ps1` (start/stop/status/tunnel/bootstrap-log).
- [x] `terraform fmt`, `init` (aws 6.75.x, random 3.9.x, lock file) and `validate` pass. `terraform plan` gives **26 to add, 0 change, 0 destroy**, saved to `infra/m1.tfplan` (git-ignored). AZ us-east-2a, AMI ami-07c7e8b60dec8165c (AL2023).
- [x] Applied the approved plan on 2026-12-04: 26 resources. Broker `i-09ab1820901753970`, EIP 77.113.154.116, private IP 10.40.0.45. SSM Online, bootstrap done, spool mounted, admin ports on localhost only.
- [x] Found and fixed a container restart loop: the `nofile` hard limit was too low (see integration-notes). The hotfix was tested on the instance and the broker is healthy. The template is fixed.
- [x] Applied the approved fix plan on 2026-12-04: 3 added, 3 destroyed. New broker `i-0481f11b99752ab4e`, same EIP 77.113.154.116.
- [x] Fresh boot checked over SSM with no manual steps:
  - Bootstrap took 82 s (03:15:34 to 03:16:56 UTC).
  - Container `restarts=0`, `nofile=2448:524288`, 0 POST violations.
  - SEMP returns 401 without auth and 200 for admin; VPN `default` up; max spool 1500 MB.
- [x] **Spool persisted across instance replacement:** no reformat happened, and the broker DB history continued from the earlier instance (db.0000000d before, db.00000015 after).
- [x] `terraform plan -detailed-exitcode` after apply: **No changes** (exit 0), so there is no drift.
- [x] Written, not yet run (broker stopped): `broker/configure_vpn.py`, an idempotent SEMP config. It checks every attribute against the broker's own `/SEMP/v2/config/spec` first. `broker/m1_verify.py` does publish, list, config and purge. `scripts/broker-run.ps1` runs either one on the host through SSM. `py_compile` and the PowerShell parse both pass.
- [x] Terraform for the client credentials (`pg-publisher`, `pg-tester` secrets, IAM read): plan saved as `infra/m1-clients.tfplan`, 6 add, 1 in-place change (IAM policy), 0 destroy. **Waiting for approval.**
- Design decision: the processing queue NACKs the publisher when full (`reject…: always`); the audit queue never does, because a full audit queue would otherwise block or duplicate processing.
- Assumptions to prove in the verification run (Solace doc pages could not be fetched): REST messaging on port 9000 with `Solace-Delivery-Mode: persistent` returns 200 only after spooling, and `Solace-DMQ-Eligible: true` marks the message eligible.
### M1 broker configuration and evidence (2026-12-04) — COMPLETE

- [x] Credentials plan applied: 6 added, 1 changed (IAM). Secrets `solace-playground/broker/client/{publisher,tester}`.
- [x] `configure_vpn.py` dry run: spec check against SEMP 10.26.0.9280 found 61 attributes, 0 problems. Applied: 13 created, 2 updated. A re-run first exposed a bug: composite topic-exception keys were URL-encoded including the comma. After the fix, a re-run gives 0 failures, with existing objects `ok`/`updated`, so the script is idempotent.
- [x] Resulting config:
  - VPN auth `internal`; `default` user disabled; users `pg-publisher` and `pg-tester` (client profile `pg-guaranteed`).
  - `demo.processing.v1`: 500 MB, maxRedelivery 10, DMQ `demo.dmq.v1`, reject-to-sender `always`.
  - `demo.audit.v1`: 200 MB, TTL 7 d, reject `never`, DMQ `#DEAD_MSG_QUEUE` (doesn't exist, so expired audit copies are dropped).
  - `demo.dmq.v1`: 100 MB.
- [x] **Fan-out:** one REST persistent publish (`eventId e34f723a-…`) returned HTTP 200. The same msgId 1 was spooled in **both** processing and audit, `dmqEligible=True`; DMQ empty.
- [x] **Security:** anonymous, the disabled `default` user, and a wrong password all got **403** (Solace REST uses 403, not 401, for auth failures). Out-of-ACL topics for `pg-tester` and `pg-publisher` got 403 "Publish ACL Denied". Queue counts were unchanged.
- [x] **Persistence across container restart:** the message was still present (msgId 1, spooled 04:42:47Z). Note: the first list right after restart showed 0 while the VPN counters already showed 1 message. SEMP answers before guaranteed messaging is active, so readiness must use `/health-check/guaranteed-active` (port 5550). `m1_verify.py list` now warns about this.
- [x] **Persistence across instance reboot:** guaranteed-active came up about 40 s after boot, the spool volume was remounted, and the same message was in both queues.
- [x] Test messages purged (both queues 0). Broker stopped.
- Assumptions now **proven**: REST `Solace-Delivery-Mode: persistent` → 200 with the message spooled; `Solace-DMQ-Eligible: true` → `dmqEligible=True`; default DMQ name `#DEAD_MSG_QUEUE`.
- Not covered in M1: a real SMF/.NET guaranteed publisher (M4), RDP and DMQ redrive behavior (M2).

- [x] M1 message VPN objects created through SEMP (publisher/consumer client users, ACL profile, `demo.processing.v1`, `demo.audit.v1`, DMQ with DMQ-eligibility, quotas and TTL), publish a guaranteed test event with broker tooling, check both queues, then restart the container and the instance to show messages persist.
- [ ] After apply: check bootstrap and SSM access, create the VPN, queues, ACLs and DMQ through SEMP, publish a guaranteed test event, and check that it survives a restart.

**Security finding (2026-12-04):** the broker's out-of-the-box `default` VPN has `authenticationBasicType: none`, so any username and password is accepted, and the `default` client username is enabled. This is only reachable through SSM today, but the M1 SEMP configuration must switch on internal basic auth and disable or restrict the `default` user before any port is opened (M4).

**GUI access:** Broker Manager is reached by an SSM tunnel to 8080. Try Me! also needs a second tunnel, `AWS-StartPortForwardingSessionToRemoteHost`, from `host=<container IP>` (172.17.0.2) port 8008 to `localhost:8008`. Port 8008 isn't published by the container. Optional later: publish `127.0.0.1:8008` in the user data (needs an instance replacement).

**M1 open items:** no budget email yet (budget not in plan). Session Manager plugin not installed (needed for `tunnel`). Not yet confirmed on a running broker: the `username_admin_passwordfilepath` config key.

## M2 — Solace → SQS (planned 2026-12-04, not applied)

- [x] Terraform written: `infra/queues.tf` and `infra/ingress.tf`.
  - SQS: events queue plus DLQ (maxReceiveCount 5), SSE-SQS, TLS-only policy.
  - REST API `POST /v1/events` → SQS SendMessage, with API key, broker-EIP-only resource policy, throttling 20/40 and access logs.
  - 200 only when a MessageId comes back, otherwise 502. `ingress_force_failure` switch.
- [x] RDP config added to `broker/configure_vpn.py` (`--rdp-host/--rdp-path/--rdp-enabled`). New `m1_verify.py` subcommands: `publish-special`, `rdp`, `probe-ingress`.
- [x] `terraform validate` OK. Plan saved as `infra/m2.tfplan`: **30 add, 1 in-place change (broker IAM policy), 0 destroy**. I checked that no API Gateway CloudWatch role or REST API existed before.
- [x] M2 plan applied on 2026-12-04: 30 added, 1 changed. Ingress `whgdtu1n0l…/v1/v1/events`.
- [x] RDP configured; spec check 78 attributes, 0 problems. **TLS works:** the consumer was up with 3/3 connections, and the broker's standard CA list trusts the API Gateway certificate.
- [x] Finding: the queue binding stayed down with "Permission Not Allowed" while `demo.processing.v1` had owner `pg-tester` and permission `no-access`. Fix: owner `#rdp/pg-ingress`. After that, binding up.
- [x] **Accidental bridge-failure test:** two events published (normal plus special-character), both HTTP 200 from Solace. RDP counters: **22 POSTs, 22 error responses, 0 successes**, i.e. each message got 11 attempts (1 + maxRedelivery 10). **Both messages landed in `demo.dmq.v1`, not lost.** Audit kept its own copies. SQS got 0 messages, so there was no false 200.
- [x] Cause: API Gateway returned 500 because it couldn't assume the integration role (`aws:SourceAccount` trust condition; D-013). Direct probes from the broker IP: JSON, text, no type, and JSON+charset all gave 500; `octet-stream` gave 415, so routing and auth were fine.
- [x] Trust fix applied (1 add, 3 change, 1 destroy).

### M2 test evidence (2026-12-04, after the trust fix) — Solace→SQS hop PROVEN

| Test | Evidence |
|---|---|
| Happy path | `c0ff4045…` published → RDP success → SQS `008dc91c…`, same eventId; processing queue drained to 0 |
| Fan-out | The audit queue kept an independent copy of every event; processing drained |
| Encoding | `e298a416…`: Unicode, emoji, CJK, `& + = %`, quotes, backslash, LF/CRLF → `special_text_exact: true` (339 bytes) |
| Latency | Spooled 07:32:52 → SQS 07:32:53.55 (about 1–2 s per hop) |
| Replay (Solace DMQ) | SEMP `copyMsgFromQueue` from DMQ to processing, then delete. `ac73d6ea…` and `cea39bed…` arrived with **original eventId/occurredAt** (07:16) at 07:33:48 |
| Unauthorized | Broker IP + no key → 403; broker IP + wrong key → 403; operator IP (not allowlisted) + **correct** key → 403; SQS count unchanged |
| Bridge failure | `ingress_force_failure=true`: TestInvokeMethod shows SQS `NonExistentQueue` → **502 `sqs_rejected`** (no false 200). Published `2cb1bc3d…`: **11 attempts in ~10 s** (bursts of 3), then moved to DMQ |
| Recovery | Fault switched off → replayed from DMQ → RDP +1 ok, event in SQS (`ad4f6afe…`) |
| Solace backlog | RDP disabled: 3 events accumulated in processing, send counter frozen (39). Re-enabled: drained in <10 s, +3 ok, 0 err |
| No duplicates | SQS ended with 9 distinct eventIds for 9 accepted events; SQS DLQ 0 |
| Cleanup | Solace audit purged (9), SQS purged, GUI tunnel closed, broker stopped |

**Findings**
1. **Retry window is about 10 s** with `maxRedeliveryCount: 10` and no redelivery delay: any ingress outage longer than that dead-letters messages (no loss, but manual replay). The broker supports `redeliveryDelay*` backoff, `maxRedeliveryCount 0` (forever) and `rejectedStatusCodeList` (decision proposal D-014).
2. **API Gateway deployment propagation lag:** 13 s after switching the stage, the old deployment still served (the test event reached the real queue). Allow propagation time in tests and rollbacks.
3. RDP queue needs owner or permission for `#rdp/<name>` ("Permission Not Allowed" otherwise).
4. The DMQ clears `dmqEligible` on dead-lettered messages, so there are no DMQ loops.
5. Solace's standard CA list trusts the API Gateway certificate; TLS name validation is on.
6. **Open:** the API Gateway access log stays empty even after the logging-role trust fix. Investigate in M3 (account-level role setting may need re-applying). Not blocking: RDP counters and SQS are the evidence.
7. Tooling: the PS 5.1 runner hung on non-ASCII output (fixed: text-mode queries).

**Latency (2026-12-04, 10 sequential msgs, ms clocks, chrony-synced EC2 vs SQS SentTimestamp):**
- REST publish → Solace ack (spooled): min 7 / **median 7** / max 9 ms.
- Publish → in SQS (Solace → RDP → HTTPS → API Gateway → SQS): min 51 / **median 56** / max 118 ms.
- The earlier "1–2 s" came from Solace's whole-second `spooledTime` and a single sample.

**Redelivery delay is incompatible with RDP (10.26):** setting `redeliveryDelayEnabled: true` on the processing queue (D-014 option B) took the RDP queue binding down with "Redelivery delay support required", so nothing was delivered while it was set. Reverted, and the 11 queued messages then delivered (11/11 ok). D-014 revised; backoff deferred (operator: happy-path focus).

- [x] Test sequence after the fix:
  1. Configure the RDP.
  2. Happy path with the consumer absent: Solace drains, SQS holds matching JSON, audit keeps its copy.
  3. Encoding test.
  4. Unauthorized: no key or wrong key from the broker IP, and the right key from a non-allowlisted IP. All must be 403 with no SQS write.
  5. Forced 502: Solace retains and retries; restore and confirm delivery.
  6. RDP disabled: backlog builds; re-enable and confirm it drains.
  7. Purge and stop.

## E2E demo build (D-015) — code done, plan awaiting approval (2026-12-04)

- [x] `src/Publisher`: C# Lambda (dotnet10) that validates the text and does a Solace REST persistent, DMQ-eligible publish as `pg-publisher`. Returns 202 with eventId and brokerAckMs, 400 for invalid input, 503 on reject or timeout ("uncertain").
- [x] `src/Consumer`: C# Lambda for SQS batches with ReportBatchItemFailures, conditional `PutItem` (insert / identical duplicate OK / conflict fails), storing occurredAtMs, sqsSentMs and processedAtMs for latency display.
- [x] `src/DemoServer`: localhost:5080, serves `web/publisher.html` and `web/observer.html`, invokes the publisher and scans DynamoDB using the operator's `aws login` session (AWSSDK.Signin).
- [x] `dotnet build`: 0 warnings, 0 errors. `dotnet test`: **24 passed** (16 contracts, 8 consumer: valid, invalid ×3, duplicate, conflict, partial batch, store failure).
- [x] Terraform `infra/demo.tf`: DynamoDB, both Lambdas, the SQS event source mapping (batch 5, window 0, max concurrency 2), the publisher-only security-group path to broker port 9000, and bootstrap changes (9000 on the private IP, 8008 on localhost).
- [x] Plan applied on 2026-12-04: 17 add, 3 destroy. New broker `i-0041fb310cd9b3f0d` (10.40.0.6). Port 9000 published on the private IP only. **Queues, users and RDP survived the replacement on the spool volume.** RDP up, 3/3 connections.
- [x] Smoke test (direct publisher invoke → DynamoDB): cold total 937 ms (SQS→Lambda 784), warm-publisher total 799 ms (consumer still cold).
- [x] **Button demo through the pages:** Publish → `202`, Solace ack 10 ms, round trip 278 ms. The Observer showed it on the next poll: **publish→SQS 56 ms, SQS→Lambda 59 ms, total 115 ms** (warm).
- [x] Runbook: `docs/runbook-e2e-demo.md`.

## Next steps

Once the decisions above are made: write the M1 Terraform (VPC, subnets, SG, EC2 broker with EBS spool, EIP, SSM role, budget alert, account/Region guard). Then run `terraform plan` and present it for approval. **Nothing gets applied before approval.**
