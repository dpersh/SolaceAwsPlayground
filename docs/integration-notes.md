# Integration notes (M0 feasibility gate)

Checked 2026-12-03. Separate **verified** facts (read in official docs or observed) from **unverified** ones (still to be proven in M1/M2).

## Environment observed

| Item | Value | How verified |
|---|---|---|
| AWS project (account) | 808122334098 | `sts:GetCallerIdentity` |
| Plan | **FREE**, $120 credits left, expires 2027-06-04 | `freetier:GetAccountPlanState` |
| Region | us-east-2 (from `~/.aws/config`) | **Operator must confirm** in AWS Settings > View all projects > Overview > Additional Info > Region |
| AWS CLI | 2.43.2 | local |
| .NET SDK | 11.0.100 (can target net10.0) | local |
| Terraform | **not installed** | local |
| Docker | **not installed** | local |
| Git | installed; the folder is **not** a git repo | local |

## AWS services on the Free plan — verified

Source: https://docs.aws.amazon.com/accounts/latest/reference/supported-services-sign-up-new.html

API Gateway, Lambda (no Lambda@Edge), SQS, DynamoDB, EC2, EBS, VPC, Secrets Manager, Systems Manager, CloudWatch/Logs, KMS, IAM, Budgets, and PrivateLink (VPC endpoints) are all on the Free plan list. **Nothing in the architecture is blocked.**

Free-plan EC2 instance types in us-east-2 (from `ec2:DescribeInstanceTypes` with `free-tier-eligible=true`):
t3/t4g/t8i/t9g `.micro` and `.small` (1–2 GiB), `c7i-flex.large` (2 vCPU / 4 GiB), and `m7i-flex.large` (2 vCPU / 8 GiB).
Source: https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-free-tier-usage.html

## Lambda runtime — verified

`dotnet10` (Amazon Linux 2023) is supported. Deprecation is forecast for 2028-11-14.
Source: https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtimes.html

## Solace broker sizing — verified (docs), not yet tested

- Current minimum for a **messaging** node: 2 CPUs and 3.4 GiB, on top of what the host OS needs (up to 2 GB of that can be swap). Source: https://docs.solace.com/Software-Broker/System-Resource-Requirements.htm
- The default install allows 100 client connections; Standard tops out at 1,000. Source: https://docs.solace.com/Software-Broker/System-Scaling-Parameters.htm
- Docker setup on Amazon Linux on EC2: https://docs.solace.com/Software-Broker/SW-Broker-Set-Up/Containers/Set-Up-Docker-Container-AMI-EC2.htm
- **What this means:** every `.micro`/`.small` type is too small. `c7i-flex.large` (4 GiB) only works with swap and leaves no headroom. **`m7i-flex.large` (8 GiB) is the only comfortable Free-plan fit.**
- *Unverified:* the exact image tag to pin (`solace/solace-pubsub-standard`) and its architecture (assume x86_64). Pin the tag at the start of M1.

## Solace broker on EC2 — observed (M1, 2026-12-04)

- **Image 10.26.0.9280 requires a hard `nofile` limit ≥ 524288.** With `--ulimit nofile=2448:6592` the container restart-looped (14 restarts) on `POST Violation [022]: Required system resource missing, Hard resource limit nofile 524288 is required, 6592 detected`. `--ulimit nofile=2448:524288` fixed it. The template is updated.
- `username_admin_passwordfilepath=/run/secrets/admin_password` **works**: SEMP v2 returned 401 without credentials and 200 for `admin` with the password from the file.
- On m7i-flex.large the broker reports platform VMR 10.26.0.9280, VPN `default` up, max spool 1500 MB, and about 7 GiB of memory still available.

## Solace guaranteed messaging — observed (M1, 2026-12-04)

- REST messaging (container port 9000, `POST /TOPIC/<topic>`, HTTP basic as a client username): `Solace-Delivery-Mode: persistent` returned 200 and the message was spooled to every subscribed queue. `Solace-DMQ-Eligible: true` set `dmqEligible=True`.
- Auth and ACL failures on REST return **403** (including bad or missing credentials), with an XML `solace-error-response` body.
- The default DMQ name is `#DEAD_MSG_QUEUE`.
- After a broker restart, SEMP answers before the spool is loaded. Use `/health-check/guaranteed-active` (port 5550) for readiness. It took about 40 s after an EC2 reboot.
- The SEMP spec at `/SEMP/v2/config/spec` is the authoritative attribute reference for the running version. `configure_vpn.py` validates against it.

## Solace RDP — verified (docs)

Sources: https://docs.solace.com/Services/Managing-RDPs.htm, and the SEMP v2 `authenticationScheme` enum at https://solacelabs.github.io/solace-tools-typescript/tsdocs/enums/SempV2_Config_OpenAPI_Node.MsgVpnRestDeliveryPointRestConsumer.authenticationScheme.html

- **Auth schemes:** `none | http-basic | client-certificate | http-header | oauth-client | oauth-jwt | transparent | aws`.
- **`aws` (SigV4, AWS4-HMAC-SHA256):** takes a **static** `access-key-id` + `secret-access-key`, plus `region` and `service`. The docs only show `s3` as an example; `execute-api` is *unverified*. The docs mention no instance-profile or temporary-credential support. Minimum version is not stated in the docs; a 2022 Solace blog says 9.13.
- **`http-header`:** header name (an RFC 7230 token, up to 50 chars) plus a value (up to 2,100 chars).
- **TLS:** server-name validation (against SAN) is on by default. Trusted CAs are set up separately on the broker; the Amazon Trust Services roots must be trusted for `*.execute-api.us-east-2.amazonaws.com`.
- **Failure handling:** by default every 4xx/5xx counts as a delivery failure, and the broker redelivers based on the queue's `max-redelivery` and `max-ttl`. Once max delivery count is reached, a message goes to the DMQ if it's DMQ-eligible and a DMQ is configured; **otherwise it's discarded**. So both the DMQ and DMQ-eligibility must be configured. From 10.12.0, `status-codes rejected <codes>` sends a message straight to the DMQ without retrying.
- **Other settings:** `retry delay` (1–300 s, default 3) is documented for *connection* retries. `max-post-wait-time` defaults to 30 s, and a timeout counts as a delivery attempt. `outgoing-connection-count` defaults to 3. `http-method` defaults to POST. `post-request-target` is set per queue binding.
- *Unverified:* the `Content-Type` the RDP sends with the body. This decides which API Gateway mapping template fires. Capture a real request in M2.

## API Gateway → SQS — design to validate in M2

- REST API, AWS service integration, `POST` to `arn:aws:apigateway:us-east-2:sqs:path/{account}/{queue}`. The integration request header is `Content-Type: application/x-www-form-urlencoded` and the mapping template is `Action=SendMessage&MessageBody=$util.urlEncode($input.body)`. Set passthrough behavior to `NEVER`.
- Integration responses: return 2xx **only** when the SQS response contains `SendMessageResponse`. Map 4xx/5xx and missing results to non-2xx; no blanket 200.
- Encoding tests: Unicode, `&`, `+`, newline.
- Fallback if those semantics can't be kept: a small ingress Lambda that calls `SendMessage` through the AWS SDK.
- Docs: https://docs.aws.amazon.com/apigateway/latest/developerguide/integration-request-basic-setup.html, https://docs.aws.amazon.com/lambda/latest/dg/with-sqs.html

## Still to verify (tracked in STATUS.md)

1. That RDP `aws` auth works against `execute-api`, and whether it needs long-lived keys (it appears to).
2. The RDP request `Content-Type`, and whether the body is the unmodified payload.
3. That the Solace .NET API native library loads on Lambda `dotnet10` x86_64 (zip vs container image).
4. The broker image tag and the RDP CA trust setup.
