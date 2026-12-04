# Solace AWS Playground — Implementation Plan

**Version:** 0.1 | **Purpose:** personal AWS sandbox / architecture validation spike

## 1. Instructions for Claude Code

Act as implementation engineer. Build incrementally in the current repository. Read this entire plan before changing files. Inspect existing files and tooling first; preserve unrelated work. Maintain `STATUS.md` with completed tasks, test evidence, unresolved questions and next steps. Record architectural deviations in `docs/decisions.md`. Do not silently substitute another broker or bypass Solace. Use synthetic data only. Never commit credentials, Terraform state, or generated secrets. Do not provision, modify or destroy AWS resources without explicit operator approval of the corresponding Terraform plan. Verify AWS account and region before any deployment. Stop at each milestone, report results and ask before moving to the next deployment milestone. Do not claim tests passed unless executed.

## 2. Objective and success criteria

Build a minimal but complete asynchronous workflow: a publisher page submits text; an HTTP API invokes a publisher Lambda; the Lambda publishes a guaranteed event to a Solace topic; a durable Solace queue receives the event; a Solace REST Delivery Point (RDP) forwards it to an AWS ingress endpoint; that endpoint writes to SQS; an SQS event source mapping invokes a consumer Lambda; the consumer persists a result in DynamoDB; an observer page displays the result automatically.

The experiment must demonstrate topic fan-out, durable buffering at both brokers, independent acknowledgement boundaries, at-least-once delivery, idempotency, retries, dead-letter handling and observable end-to-end correlation. SQS is mandatory in the processing path. No direct Solace-to-consumer-Lambda path.

## 3. Architecture

```mermaid
flowchart LR
    A[Publisher page] -->|POST /messages| G[Public demo HTTP API]
    G --> P[Publisher Lambda]
    P -->|Guaranteed publish| T[Solace topic]
    subgraph B[Solace Standard on EC2]
        T --> Q[Processing queue]
        T --> AQ[Audit queue]
        Q --> R[RDP]
    end
    R -->|Authenticated HTTPS POST| I[Ingress REST API]
    I -->|AWS service integration| S[SQS standard queue]
    S -->|Event source mapping| C[Consumer Lambda]
    S -. Redrive .-> DLQ[SQS DLQ]
    C --> D[DynamoDB]
    O[Observer page] -->|GET /messages| G
    G --> L[Query Lambda]
    L --> D
```

### Baseline decisions

- AWS: single region, dedicated sandbox VPC, one EC2 broker, no HA. Use a supported Solace PubSub+ Standard container image pinned to a tested version. Validate licensing, CPU, RAM, disk, architecture and RDP capabilities before selecting instance type.
- Application: C# on a currently supported AWS Lambda .NET runtime (prefer .NET 10 if supported in the selected region and tooling; otherwise .NET 8 only if still supported). Pin SDK and dependencies. Use Terraform and AWS provider version constraints.
- Publisher: Solace .NET SDK guaranteed/persistent messaging with explicit broker acknowledgement. Validate native library compatibility with Lambda Linux architecture and package format. A container-image Lambda is acceptable if needed. REST publishing with verified persistent delivery semantics is a documented fallback, not a silent substitution.
- Bridge: Solace RDP to a dedicated API Gateway **REST API** with AWS service integration for SQS SendMessage. No bridge Lambda by default. This avoids a continuously running custom consumer and avoids assuming a native Solace Lambda trigger or a licensed Solace connector.
- Frontend: two plain HTML/JS pages served locally over HTTP during the baseline. Observer polls every 2 seconds and highlights newly processed events. Polling is intentionally chosen over WebSockets to keep the spike focused; WebSockets are optional later.
- Persistence: DynamoDB on-demand. SQS Standard (not FIFO). No ordering guarantee. No exactly-once claims.
- Out of scope: enterprise SSO, Kong, Entra, production HA, CI/CD, Kubernetes, vendor integration, production UI, real customer data.

## 4. Integration feasibility gate (before full implementation)

Consult current official documentation and record links, tested versions and findings in `docs/integration-notes.md`:

- https://docs.solace.com/ (software broker setup, guaranteed messaging, REST delivery points, REST consumer authentication, queue bindings, retry and DMQ behavior)
- https://docs.aws.amazon.com/apigateway/ (REST API AWS service integration and mapping templates)
- https://docs.aws.amazon.com/lambda/latest/dg/with-sqs.html
- https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/welcome.html

Verify that the chosen broker supports RDP with TLS and a usable authentication mechanism. Prefer SigV4 if the exact broker/version supports it for API Gateway with a manageable credential lifecycle. Otherwise use a dedicated high-entropy API key/header supported by RDP, with API Gateway resource policy restricting the broker's stable public egress IP, TLS and throttling. API keys alone are not strong authentication. If this cannot be configured safely, use an authenticated ingress Lambda/authorizer or another documented bridge and obtain approval. Do not expose an unauthenticated write endpoint. Do not embed AWS long-lived credentials in source.

Prove that the ingress API returns a success response **only after SQS accepts SendMessage**. Map integration errors to non-2xx responses; do not use a blanket 200 mapping. Test encoding of arbitrary JSON, Unicode, ampersands, plus signs and newlines. For the REST API SQS Query protocol, use `application/x-www-form-urlencoded` and URL-encode the raw body in the MessageBody parameter. Validate the queue path, region, IAM role and response mapping against current AWS documentation. Capture a successful and failed delivery trace. If the service integration cannot preserve these semantics, propose a small ingress Lambda using the AWS SDK as fallback.

## 5. Event contract

Topic: `demo/message/submitted/v1`

Processing queue: `demo.processing.v1`; audit queue: `demo.audit.v1`. Both subscribe to the exact topic. Provision a Solace dead-message queue if supported/configured for the selected broker. Use durable queues and guaranteed delivery. Audit queue has bounded quota and TTL; drain or purge explicitly during tests.

```json
{
  "eventId": "9b8f2631-81d1-4a52-a180-8c81c09e0912",
  "eventType": "demo.message.submitted",
  "schemaVersion": 1,
  "correlationId": "9b8f2631-81d1-4a52-a180-8c81c09e0912",
  "occurredAt": "2026-12-03T18:00:00Z",
  "data": { "text": "Hello from Solace" }
}
```

Use UTF-8 JSON and UTC timestamps. Validate nonblank text up to 1000 characters. Publisher generates UUIDs; optionally accept a validated client-generated event ID for repeatable retry tests. Preserve the original event ID across every hop. SQS message ID is transport metadata, not the business deduplication key. Document the event schema as JSON Schema. Never include secrets or personal data in payloads.

## 6. Component behavior

### Publisher API and Lambda

- `POST /messages` accepts `{ "text": "..." }`; return 400 for invalid input.
- Publish persistent event to topic; wait for positive broker acknowledgement within a bounded timeout. Return HTTP 202 with eventId and correlationId only after acknowledgement; return 503 on known failure or uncertain acknowledgement. Explain that 202 means accepted, not processed, and an uncertain timeout can still result in delivery.
- Reuse broker connection when safe across warm Lambda invocations; reconnect on failure. Bound connection and publish timeouts below Lambda/API timeout. No fire-and-forget publish.

### Solace broker and bridge

- Configure message VPN, separate management/publisher credentials, ACLs, TLS, durable processing/audit queues and RDP queue binding. Use supported management API/SEMP automation or documented reproducible bootstrap scripts; do not assume Terraform provider coverage.
- RDP sends the original JSON body to ingress. SQS acceptance is the handoff boundary: a successful HTTP response acknowledges Solace delivery, not downstream processing. Lost responses can cause duplicate SQS messages.
- Configure and document retry delay, redelivery limits, spool quotas and dead-message behavior; validate actual RDP behavior rather than assuming all queue settings apply identically. Do not allow silent message loss. Persist broker spool/config on EBS-backed storage across container restarts.

### SQS and consumer Lambda

- Initial settings: Standard queue, 4-day retention, 14-day DLQ retention, maxReceiveCount 5, batch size 5, batching window 0, Lambda timeout 30 seconds, visibility timeout 180 seconds (at least six times function timeout plus batching window). Enable encryption at rest and partial batch responses (`ReportBatchItemFailures`). Use bounded concurrency, e.g. event source maximum concurrency 2 and compatible function concurrency.
- Parse and validate each record independently. Persist event result with `PutItem` conditional on `attribute_not_exists(eventId)`. Treat an existing identical event as successful duplicate; conflicting payload under same ID is an error and must be logged and investigated. Return only failed SQS record identifiers in batch failures. Do not manually delete messages.
- A successful DynamoDB write is the business completion boundary. Lambda event source mapping deletes successful SQS records. If processing fails after persistence, retry must be harmless. Invalid messages fail and eventually redrive to DLQ.
- DynamoDB table primary key `eventId` (string); attributes: correlationId, original text, occurredAt, processedAt, status, payload hash, optional expiry TTL. Retain deduplication records longer than expected replay window; default 30 days. No external side effects in baseline.

### Query API and browser

- `GET /messages/{eventId}` returns processed result or 404 (not yet observed; not proof of loss).
- `GET /messages` returns recent processed events. For bounded sandbox data, paginate DynamoDB Scan, sort by processedAt, return up to 50; document that this is not production-scalable. Cap total scanned records or use a time-indexed query if needed.
- Publisher page: text input, submit, accepted event ID, errors. Observer page: poll, deduplicate display by eventId, show text and timestamps, flash newly observed rows, show last refresh and connection errors. Render text with textContent, not innerHTML. Poll with backoff on failure and avoid overlapping requests.
- Restrict CORS to the local development origin. Protect demo API with an operator-configured authentication mechanism (e.g. IAM-signed requests via a local development proxy, or Cognito JWT); never put privileged AWS credentials in browser code. A local proxy is acceptable and preferred for simplicity. Document how to start both pages.

## 7. Network and security

Use dedicated VPC, public subnet for broker with stable public egress IP if required by ingress allowlist, and private subnet(s) for publisher Lambda. Publisher connects to broker private IP/DNS; broker security group allows messaging TLS port only from publisher Lambda SG. No public broker messaging or management ports. Admin access through SSM Session Manager port forwarding, not open SSH. Broker outbound HTTPS reaches public API Gateway via internet gateway. Private publisher Lambda does not require NAT merely to reach broker; if runtime needs AWS APIs (e.g. Secrets Manager), explicitly design endpoint or other approved access and account for cost. Avoid NAT gateway by default. Consumer/query Lambdas need not join VPC. Use IAM least privilege for SQS SendMessage integration role, consumer queue access, DynamoDB and logging. Use Secrets Manager or another approved secure runtime configuration mechanism; never output secret values. Ensure Terraform state is protected and not committed. Use TLS certificate validation; no insecure skip-verify defaults. Configure budget alerts, tags and log retention (7 days initially). Budget alerts are not spending caps.

## 8. Repository layout

```text
PLAN.md
README.md
STATUS.md
.gitignore
infra/                 # Terraform, variables, outputs, example tfvars
broker/                # pinned compose/bootstrap, queue/RDP config scripts
src/Publisher/
src/Consumer/
src/Query/
src/Contracts/
web/                   # publisher.html, observer.html, shared JS
scripts/               # deploy helpers, smoke tests, failure tests, teardown
tests/                 # unit and integration tests
docs/                  # architecture.mmd, integration-notes.md, decisions.md, findings.md
```

Use a .NET solution and reproducible build/package commands. Provide `terraform fmt`, `validate`, `plan` instructions and `dotnet test`. Separate environment-specific variables from code. Outputs include endpoint URLs and nonsecret identifiers only. Pin container image and dependency versions. Use consistent resource prefix `solace-playground` and configurable region/account guard.

## 9. Implementation milestones

### M0 — Discovery and scaffold
- [ ] Check AWS CLI identity, region, Terraform, .NET SDK, Docker and supported runtime; no resource creation.
- [ ] Complete feasibility gate and estimated regional monthly/hourly costs including EC2, EBS, public IPv4, secrets and endpoints. Identify exact broker sizing. Ask operator to approve cost and region.
- [ ] Scaffold repo, event schema, diagrams, tests and decision log.

### M1 — Broker fundamentals
- [ ] Provision sandbox network and EC2 broker after approved plan. Bootstrap persistent storage, management access and credentials.
- [ ] Create topic subscriptions, durable queues, ACLs and quotas. Publish a guaranteed test event with broker tooling. Verify both queues receive it; verify restart persistence. Document screenshots or CLI evidence.

### M2 — Solace to SQS (critical integration spike)
- [ ] Deploy SQS/DLQ, ingress API and IAM role. Configure RDP and authenticate delivery.
- [ ] With consumer disabled, publish a test event. Confirm processing queue drains and SQS contains matching JSON; audit queue retains its independent copy.
- [ ] Force ingress failure and verify Solace retains/retries message; restore ingress and verify delivery. Confirm no false success mapping. Test special characters and unauthorized requests.
- [ ] Do not proceed until this hop is proven or a documented alternative is approved.

### M3 — SQS to Lambda to DynamoDB
- [ ] Implement consumer, conditional persistence, partial batch response and event source mapping. Unit-test valid, invalid, duplicate and conflicting events.
- [ ] Enable consumer and verify existing backlog drains into DynamoDB. Verify failed records retry independently and eventually reach DLQ.

### M4 — Complete browser workflow
- [ ] Implement publisher Lambda and demo API, then query API and both pages.
- [ ] Publish from Page A and observe Page B without manual refresh. Correlate eventId across logs and DynamoDB. Record end-to-end latency for at least 10 sequential messages (not a production benchmark).

### M5 — Failure injection and findings
- [ ] Execute test matrix below, restore all modified settings, record evidence and unresolved issues.
- [ ] Produce `docs/findings.md` comparing acknowledgement boundaries, retry ownership, duplicate behavior, operational burden and suitability for enterprise integration. Distinguish observed facts from assumptions.

### M6 — Reproducibility and teardown
- [ ] Document clean deployment, bootstrap, local UI startup, tests and destruction. Verify Terraform plan after deployment and identify unmanaged resources.
- [ ] Provide teardown instructions including broker volumes, EIPs, logs, secrets, image repositories and any resources created outside Terraform. Require explicit approval before destruction. Confirm remaining billable resources after teardown.

## 10. Acceptance test matrix

| Test | Action | Expected evidence |
|---|---|---|
| Happy path | Submit text in browser | 202, same event ID in broker/SQS/consumer logs where available, DynamoDB result, observer update |
| Fan-out | Publish one event | Independent audit copy and processing delivery |
| Solace backlog | Disable RDP, publish, re-enable | Durable queue grows then drains into SQS |
| Bridge failure | Force ingress non-2xx | Solace retains/retries according to verified configuration; recovery delivers |
| SQS backlog | Disable event source mapping, publish, re-enable | SQS accumulates then drains; Solace need not retain accepted events |
| Duplicate | Publish identical event twice | One DynamoDB result, duplicate log, successful acknowledgement |
| Partial batch | Send valid and invalid records together | Valid records complete; failed records retry; verify actual batch composition |
| Poison message | Send malformed event | Eventually arrives in SQS DLQ; no processed result |
| Post-write failure | Inject controlled failure after persistence | Retry does not create a second result |
| Encoding | Publish Unicode, ampersand, plus and newline | Exact original text preserved |
| Unauthorized ingress | Call without required auth | Rejected, no SQS write |
| Broker restart | Restart with pending guaranteed messages | Persisted messages survive and resume delivery |
| Replay | Redrive corrected/recoverable DLQ message | Successful processing or harmless deduplication |

Failure injection must be sandbox-only, explicit, reversible and disabled by default. SQS metrics are approximate and eventually consistent; do not rely on a single instantaneous metric as proof. Direct SQS test injection is permitted for isolated consumer tests only, not end-to-end acceptance.

## 11. Observability

Use structured JSON logs with eventId, correlationId, component, outcome, duration and transport message ID where available. Avoid logging credentials or full payloads by default. Monitor Solace queue depth, spool utilization, RDP connectivity and delivery failures; API Gateway request/error counts; SQS visible/in-flight messages, oldest age and DLQ depth; Lambda errors/throttles/duration; DynamoDB conditional failures. Provide a small CloudWatch dashboard or documented console queries. Capture timestamps at publish, ingress (where available) and consumer completion. Add DLQ and backlog alarms with sandbox-appropriate thresholds. No claim of distributed tracing across Solace unless implemented and verified.

## 12. Definition of done

A fresh operator can deploy from README, publish text from one page and see it processed on another, inspect independent queues, reproduce retry and duplicate behavior, and tear down safely. Source, infrastructure and broker bootstrap are versioned; tests and findings are documented. All deviations and unverified assumptions are explicitly listed. No production readiness claim.

## 13. First Claude Code task

Start with M0 only. Inspect repository and local tooling, verify current official documentation for the proposed RDP/API Gateway/SQS integration and broker sizing, scaffold the project, produce the decision log and a cost estimate, and report any blockers. Do not deploy AWS infrastructure yet. Present the proposed M1 Terraform plan and wait for operator approval before applying it.
