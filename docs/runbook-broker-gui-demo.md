# Runbook: Solace Broker Manager and "Try Me!" demo

How to start the sandbox broker, open its web console (Broker Manager) through SSM tunnels, and send test messages with **Try Me!**. Last verified 2026-12-04.

> **Cost:** the broker costs about $0.10/hour while running. When stopped, only the Elastic IP and disks bill, about $0.20/day. Always do [step 7](#7-shut-down).

## What you're connecting to

```
Your browser ──► localhost:8080 ──SSM tunnel──► EC2 broker 127.0.0.1:8080   (Broker Manager GUI)
Your browser ──► localhost:8008 ──SSM tunnel──► container 172.17.0.2:8008  (WebSocket messaging for Try Me!)
```

No broker ports are open to the internet. Both tunnels are encrypted SSM sessions authorized by your AWS sign-in.

## 0. One-time prerequisites

| Item | Check | Install |
|---|---|---|
| AWS CLI v2, signed in to the sandbox project | `aws sts get-caller-identity` | `aws login` |
| Terraform | `terraform version` | `winget install Hashicorp.Terraform` |
| AWS Session Manager plugin | `session-manager-plugin` | `winget install Amazon.SessionManagerPlugin` |
| Infrastructure deployed | `terraform -chdir=infra output broker_instance_id` | See README / M1 |

Open a **new** PowerShell window after any install so PATH picks it up.

`scripts/broker.ps1` wraps most of the steps below. Windows may block it ("running scripts is disabled"). The commands below work without it. To allow local scripts for your user only, run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

Run everything from the repo root (`Solace-Test`).

> **Every window needs the instance ID.** Steps 3 and 4 run in their own windows, so their commands look the ID up inline with `(terraform -chdir=infra output -raw broker_instance_id)` and need no earlier step. Other commands use `$id` from step 1. If you see `argument --target: expected one argument` or `--instance-ids: expected at least one argument`, `$id` is empty in that window. Run step 1 there.

## 1. Look up the broker instance ID

The ID changes if Terraform replaces the instance, so always read it from Terraform. It must print an ID like `i-0abc…`. If it prints nothing or "terraform is not recognized", fix that first (see prerequisites).

```powershell
$id = terraform -chdir=infra output -raw broker_instance_id; $id
```

## 2. Start the broker

```powershell
aws ec2 start-instances --region us-east-2 --instance-ids $id
```
```powershell
aws ec2 wait instance-running --region us-east-2 --instance-ids $id
```

Allow about 2 minutes after "running" for the Solace container to finish starting. It restarts automatically.

## 3. Open tunnel 1: Broker Manager (port 8080)

In a dedicated PowerShell window or tab at the repo root, and leave it open. The command is self-contained:

```powershell
aws ssm start-session --region us-east-2 --target (terraform -chdir=infra output -raw broker_instance_id) --document-name AWS-StartPortForwardingSession --parameters 'portNumber=8080,localPortNumber=8080'
```

Wait for `Waiting for connections...`.

## 4. Open tunnel 2: WebSocket messaging for Try Me! (port 8008)

Port 8008 isn't published by the container, so this tunnel goes to the container's internal IP. That's usually `172.17.0.2`, but it can change after a restart. [Check it](#troubleshooting) if this tunnel connects but Try Me! doesn't.

In a second window or tab at the repo root, and leave it open. Also self-contained:

```powershell
aws ssm start-session --region us-east-2 --target (terraform -chdir=infra output -raw broker_instance_id) --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters 'host=172.17.0.2,portNumber=8008,localPortNumber=8008'
```

Skip this tunnel if you only want to **watch** the broker. Broker Manager (tunnel 1) is enough for that.

## 5. Sign in to Broker Manager

1. Copy the admin password to the clipboard. It never shows on screen:
   ```powershell
   aws secretsmanager get-secret-value --region us-east-2 --secret-id solace-playground/broker/admin --query SecretString --output text | Set-Clipboard
   ```
2. Browse to **http://localhost:8080**.
3. Username `admin`, paste the password, then **Login**.
4. Clear the clipboard afterwards: `Set-Clipboard -Value ' '`.

## 6. Send test messages with Try Me!

Open **Try Me!** and fill in **both** the Publisher and Subscriber panels:

| Field | Value |
|---|---|
| Broker URL | `ws://localhost:8008` |
| Message VPN | `default` |
| Client Username | `pg-tester` (after M1 broker config). Before that: `default` |
| Password | Before M1 config: leave empty. After: copy it with `aws secretsmanager get-secret-value --region us-east-2 --secret-id solace-playground/broker/client/tester --query SecretString --output text \| Set-Clipboard` |

1. **Connect** both panels.
2. Subscriber: add the topic subscription `demo/tryme`, then **Subscribe**.
3. Publisher: set the same topic, type a message, then **Publish**. It appears in the Subscriber panel.

> **Since M2, don't use Try Me! with `demo/message/submitted/v1`.** Queues `demo.processing.v1` and `demo.audit.v1` subscribe to it, so a Try Me! message would be spooled, forwarded by the RDP to API Gateway, and land in SQS (and later DynamoDB) as a non-schema event. Use `demo/tryme` or any other `demo/...` topic.

## 6b. Watch the pipeline live in Broker Manager

With tunnel 1 open and signed in, under **Message VPNs → default**:

| Page | What you see |
|---|---|
| **Queues** → `demo.processing.v1` | Messages waiting for the RDP. Should drain to 0 seconds after a publish while the ingress is healthy. **Messages / Redelivered** counters grow during a forced failure. |
| **Queues** → `demo.audit.v1` | The independent audit copy. Grows by one per event and doesn't drain. |
| **Queues** → `demo.dmq.v1` | Messages that used up their redeliveries (11 attempts). Should be empty when healthy. |
| **Clients → REST** (or **REST Delivery Points**) → `pg-ingress` | RDP and REST consumer `apigw` up/down, connection count (3), requests sent, success and error responses, last failure reason. |
| **Clients** | Connected clients, such as a Try Me! session as `pg-tester`. |

Pages don't always refresh themselves. Use the refresh icon on each page.

Notes:
- Try Me! sends **direct** (non-persistent) messages by default. They only reach subscribers connected at that moment and are never stored. Guaranteed messaging through queues is configured in M1 (`demo.processing.v1`, `demo.audit.v1`).
- Before M1 config, the `default` VPN uses authentication type `none`, so any credentials work. `broker/configure_vpn.py` switches it to `internal` and disables the `default` user. From then on, Try Me! needs `pg-tester` (allowed topics: `demo/>`).
- Solace Standard edition allows only **one** configurable message VPN (`default`) and caps ingress at 10,000 msg/s.

## 7. Shut down

1. Press **Ctrl+C** in both tunnel windows.
2. Stop the broker:
   ```powershell
   aws ec2 stop-instances --region us-east-2 --instance-ids $id
   ```
   ```powershell
   aws ec2 wait instance-stopped --region us-east-2 --instance-ids $id
   ```
3. Optional check that it's stopped:
   ```powershell
   aws ec2 describe-instances --region us-east-2 --instance-ids $id --query 'Reservations[0].Instances[0].State.Name' --output text
   ```

Guaranteed messages and broker configuration survive the stop, because they live on the separate spool volume.

To remove **everything**, so nothing bills, run `terraform -chdir=infra plan -destroy`, review the plan, then apply it. Only do that deliberately: it deletes the spool volume and the admin secret immediately.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `SessionManagerPlugin is not found` | Plugin not installed, or the window was opened before installing. Open a new window. |
| `TargetNotConnected` when opening a tunnel | The instance isn't running, or the SSM agent hasn't registered yet. Wait about 1 minute after step 2. |
| `localhost:8080` doesn't load | Tunnel 1 isn't running, or the container is still starting. Wait 2 minutes and retry. |
| Try Me! fails on `ws://localhost:8008` | Tunnel 2 isn't running, or the container IP changed. Find the current IP (below) and reopen tunnel 2 with it. |
| Port already in use | An old tunnel is still running. Close it, or pick another `localPortNumber` (and use that port in the browser). |
| Login rejected | Re-copy the password (step 5). The secret ID is `solace-playground/broker/admin`. |

**Find the container IP** (read-only, runs on the instance through SSM Run Command):

```powershell
$cmd = aws ssm send-command --region us-east-2 --instance-ids $id --document-name AWS-RunShellScript --parameters 'commands=docker exec solace hostname -i' --query Command.CommandId --output text
```
Wait a few seconds, then:
```powershell
aws ssm get-command-invocation --region us-east-2 --command-id $cmd --instance-id $id --query StandardOutputContent --output text
```

**Check that the broker is healthy.** Expect the `solace` container to show `Up ...` and `HTTP/1.1 401 Unauthorized`, which means the management API is up and requires login:

```powershell
$cmd = aws ssm send-command --region us-east-2 --instance-ids $id --document-name AWS-RunShellScript --parameters 'commands=docker ps,curl -s -i http://127.0.0.1:8080/SEMP/v2/config/about/api | head -1' --query Command.CommandId --output text
```
```powershell
aws ssm get-command-invocation --region us-east-2 --command-id $cmd --instance-id $id --query StandardOutputContent --output text
```

Windows PowerShell 5.1 strips inner double quotes from arguments passed to native programs. Keep `--parameters` values free of `"` and `{}`, as above.
