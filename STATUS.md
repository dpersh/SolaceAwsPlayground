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
- [ ] Next M1 step: create the message VPN objects through SEMP (publisher/consumer client users, ACL profile, `demo.processing.v1`, `demo.audit.v1`, DMQ with DMQ-eligibility, quotas and TTL), publish a guaranteed test event with broker tooling, check both queues, then restart the container and the instance to show messages persist.
- [ ] After apply: check bootstrap and SSM access, create the VPN, queues, ACLs and DMQ through SEMP, publish a guaranteed test event, and check that it survives a restart.

**Security finding (2026-12-04):** the broker's out-of-the-box `default` VPN has `authenticationBasicType: none`, so any username and password is accepted, and the `default` client username is enabled. This is only reachable through SSM today, but the M1 SEMP configuration must switch on internal basic auth and disable or restrict the `default` user before any port is opened (M4).

**GUI access:** Broker Manager is reached by an SSM tunnel to 8080. Try Me! also needs a second tunnel, `AWS-StartPortForwardingSessionToRemoteHost`, from `host=<container IP>` (172.17.0.2) port 8008 to `localhost:8008`. Port 8008 isn't published by the container. Optional later: publish `127.0.0.1:8008` in the user data (needs an instance replacement).

**M1 open items:** no budget email yet (budget not in plan). Session Manager plugin not installed (needed for `tunnel`). Not yet confirmed on a running broker: the `username_admin_passwordfilepath` config key.

## Next steps

Once the decisions above are made: write the M1 Terraform (VPC, subnets, SG, EC2 broker with EBS spool, EIP, SSM role, budget alert, account/Region guard). Then run `terraform plan` and present it for approval. **Nothing gets applied before approval.**
