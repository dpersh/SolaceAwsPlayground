# Cost estimate — us-east-2 (pending Region confirmation)

EC2 on-demand prices come from the AWS Price List API (2026-12-03, Linux, shared tenancy). Other prices are list-price assumptions to recheck in the Pricing Calculator. Credits ($120 left) pay for these charges; the Free plan ends when credits run out or on 2027-06-04.

| Item | Unit price | 24/7 per month (730 h) | "Stop when idle" (~40 h/month broker runtime) |
|---|---|---|---|
| EC2 broker **m7i-flex.large** (recommended) | $0.09576/h (verified) | $69.90 | $3.83 |
| — alt. c7i-flex.large (4 GiB, tight) | $0.08479/h (verified) | $61.90 | $3.39 |
| Public IPv4 / Elastic IP (charged even while the instance is stopped) | $0.005/h | $3.65 | $3.65 |
| EBS gp3 30 GiB (root + spool) | ~$0.08/GiB-mo | $2.40 | $2.40 |
| Secrets Manager, 2–3 secrets | $0.40/secret-mo | ~$1.20 | ~$1.20 |
| Interface VPC endpoint (only if publisher Lambda must reach Secrets Manager) | ~$0.01/h per AZ + data | ~$7.30 | ~$7.30 |
| Lambda, API Gateway, SQS, DynamoDB on-demand, CloudWatch Logs (7-day) | per request | < $1 at sandbox volume | < $1 |
| NAT Gateway | — | **avoided by design** | — |

**Totals (no VPC endpoint):**
- 24/7 broker: **~$78/month (~$0.107/h)**. That uses up the $120 credits in about 6 weeks.
- Stop-when-idle broker: **~$11–12/month**. The credits would last until the plan expires.

**Recommendation:** use m7i-flex.large. Start and stop the broker with a script, and add an AWS Budgets alert at $20/month. Budget alerts don't cap spend.

## Instance sizing

The Solace docs say a messaging node needs at least 2 CPUs and 3.4 GiB, plus memory for the OS.

| Type | vCPU / RAM | Free-plan eligible | Verdict |
|---|---|---|---|
| t3/t4g/t8i/t9g .small | 2 / 2 GiB | yes | too small |
| c7i-flex.large | 2 / 4 GiB | yes | only with swap, no headroom |
| **m7i-flex.large** | 2 / 8 GiB | yes | **recommended** |

Flex instances run at a 40% CPU baseline and can burst higher, which is plenty for this spike.
