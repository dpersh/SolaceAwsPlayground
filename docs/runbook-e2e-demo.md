# Runbook: end-to-end messaging demo

Press **Publish** on one page and watch the event appear, processed, on another page.

```
publisher.html → local demo server → publisher Lambda ──REST (private VPC, :9000)──► Solace topic demo/message/submitted/v1
  → queue demo.processing.v1 → RDP ──HTTPS──► API Gateway → SQS → consumer Lambda → DynamoDB → observer.html
                       └─► queue demo.audit.v1 (independent copy)
```

Last verified 2026-12-04. Warm path: **button to processed result ≈ 115 ms** (Solace ack ≈ 10 ms, publish→SQS ≈ 55 ms, SQS→Lambda ≈ 60 ms). Expect about 1 s for the first message after idle (Lambda cold starts).

> **Cost:** the broker costs about $0.10/hour while running. Everything else is pay-per-use, about $0 at demo volume. Stop the broker afterwards ([step 5](#5-shut-down)).

## Prerequisites (one-time)

- AWS CLI v2 signed in to the sandbox project: `aws login` (the demo server uses this session; no keys needed).
- .NET SDK 10+ and Terraform (see README).
- Infrastructure deployed (`infra/`, M1 + M2 + `demo.tf`).

Run commands from the repo root (`Solace-Test`).

## 1. Start the broker

```powershell
aws ec2 start-instances --region us-east-2 --instance-ids (terraform -chdir=infra output -raw broker_instance_id)
```

Wait **about 2–3 minutes**. The Solace container starts automatically. Its queues, users and RDP configuration live on the spool volume and survive stops and replacements.

**Optional readiness check.** `200` means guaranteed messaging is active:

```powershell
$id = terraform -chdir=infra output -raw broker_instance_id
```
```powershell
$cmd = aws ssm send-command --region us-east-2 --instance-ids $id --document-name AWS-RunShellScript --parameters 'commands=docker exec solace curl -s -o /dev/null -w %{http_code} http://127.0.0.1:5550/health-check/guaranteed-active' --query Command.CommandId --output text
```
```powershell
aws ssm get-command-invocation --region us-east-2 --command-id $cmd --instance-id $id --query StandardOutputContent --output text
```

## 2. Start the local demo server

In its own terminal, and leave it running:

```powershell
dotnet run --project src/DemoServer -c Release
```

Wait for `Now listening on: http://localhost:5080`. It listens on localhost only.

## 3. Open the two pages

- **Publisher:** http://localhost:5080/publisher.html
- **Observer:** http://localhost:5080/observer.html (open it side by side)

## 4. Demo

1. Type a message on the Publisher page and press **Publish**.
2. The Publisher shows `202 accepted`, the eventId, **Solace ack** (time for the broker to persist the event) and **Round trip** (button → Lambda → Solace → back).
3. Within about 2 s (the Observer polls every 2 s) the event **flashes** on the Observer with per-hop latency:
   - **Publish→SQS:** publisher timestamp → SQS accepted it (Solace queue → RDP → API Gateway → SQS).
   - **SQS→Lambda:** SQS → consumer Lambda started processing.
   - **Total:** button-side publish → processed.

What `202` means: the broker **stored** the event (accepted). Processing is asynchronous; the Observer shows when it's done.

**Optional:** watch the broker in Broker Manager while publishing (`demo.processing.v1` drains, `demo.audit.v1` grows, RDP counters rise). See [runbook-broker-gui-demo.md](runbook-broker-gui-demo.md).

## 5. Shut down

1. Press `Ctrl+C` in the demo server terminal.
2. Stop the broker:
   ```powershell
   aws ec2 stop-instances --region us-east-2 --instance-ids (terraform -chdir=infra output -raw broker_instance_id)
   ```

Processed events stay in DynamoDB (30-day TTL) and show again next time. Audit copies accumulate in `demo.audit.v1` (7-day TTL). Purge them with `broker/m1_verify.py purge demo.audit.v1` through SSM if wanted.

## After code changes

Rebuild the Lambda packages, then review and apply a Terraform plan:

```powershell
dotnet publish src/Publisher -c Release -r linux-x64 --self-contained false -o artifacts/publisher
```
```powershell
dotnet publish src/Consumer -c Release -r linux-x64 --self-contained false -o artifacts/consumer
```
```powershell
terraform -chdir=infra plan -out demo.tfplan
```

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Publisher shows `503 … delivery uncertain` | Broker not running or still starting. Start it (step 1) and wait. |
| Publisher shows `502 publisher Lambda failed` | Check CloudWatch log group `/aws/lambda/solace-playground-publisher`. |
| `202` but nothing on Observer after about 10 s | RDP not delivering. Check Broker Manager → `pg-ingress` (binding must be up). Events stay queued in Solace until fixed. Note: `redeliveryDelayEnabled` on the queue takes the RDP binding down (D-014). |
| Observer says `error: HTTP 500` | AWS session expired. Run `aws login` and restart the demo server. |
| Observer shows `—` for a latency | That event came from test tooling without the full timestamps. |
