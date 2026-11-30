# Costs

All prices are **AWS on-demand list prices for eu-north-1 (Stockholm)**, taken from the public
AWS Price List files on 2026-11-29. A month = 730 hours.

> **AWS Free plan note:** this account runs on AWS's Free plan ($100 credits, 6 months). "Free-tier
> eligible" EC2 types are the only ones allowed, but they still **consume the credits at the normal
> price**. Nothing below is actually free except where marked.

> **Cost changes are checked automatically** ([Infracost](https://www.infracost.io),
> `.github/workflows/cost.yml`): every pull request that touches `terraform/` gets a comment with the
> monthly cost before vs. after, and after the merge the [automatic estimate](#automatic-estimate-from-the-code)
> below is updated. It counts fixed resource costs only, so the table below stays the full estimate.

---

## What this project costs

| Resource | Size | Unit price | Per month |
|---|---|---|---:|
| EC2 k3s node | c7i-flex.large (2 vCPU, 4 GB) | $0.09077 / hour | **$66.26** |
| EBS root disk | 30 GB gp3 | $0.0836 / GB-month | $2.51 |
| Public IPv4 (Elastic IP) | 1 address | $0.005 / hour | $3.65 |
| RDS PostgreSQL | db.t4g.micro, Single-AZ | $0.016 / hour | **$11.68** |
| RDS storage | 20 GB gp3 | $0.12 / GB-month | $2.40 |
| RDS backups | 1 day retention | free up to DB size | $0.00 |
| KMS | 1 customer-managed key | $1 / key | $1.00 |
| Secrets Manager | 3 secrets (admin, api, collector) | $0.40 / secret | $1.20 |
| CloudWatch Logs | VPC flow logs, ~1 GB | ~$0.50 / GB ingested | ~$0.50 |
| ECR | 2 repos, < 1 GB of images | $0.10 / GB-month | ~$0.10 |
| S3 | Terraform state, a few KB | | ~$0.01 |
| CloudFront | < 1 TB and < 10M requests | **always free** tier | $0.00 |
| AWS WAF | 1 web ACL + 5 rules (rate limit + 4 managed groups) | $5 + $1 / rule + $0.60 / M requests | ~$10.00 |
| Data transfer out | served via CloudFront | included above | $0.00 |
| **Total, running 24/7** | | | **≈ $99 / month** |
| **Per day** | | | **≈ $3.25** |

### Keeping it inside the $100 credits
The EC2 node is about 75% of the bill, so the most effective saving is **not running it when nobody
is using it**:

```bash
# stop (compute billing stops; disk, IP and storage still cost ~$0.30/day)
aws ec2 stop-instances  --instance-ids <instance_id> --profile weather
aws rds stop-db-instance --db-instance-identifier weather --profile weather

# start again
aws rds start-db-instance --db-instance-identifier weather --profile weather
aws ec2 start-instances  --instance-ids <instance_id> --profile weather
```

RDS starts again automatically after 7 days stopped. The node's IP address doesn't change (Elastic
IP), so CloudFront keeps working after a restart.

| Usage pattern | Approx. cost |
|---|---:|
| Running 24/7 | ~$99 / month |
| Running only during the assignment and the interview (~10 days) | ~$33 |
| `terraform destroy` after the interview | $0 from then on |

---

## Automatic estimate from the code

Recalculated by Infracost every time a change to `terraform/` is merged to `main`. It covers
**fixed costs only** (no data transfer, requests or logs, no credits), so it's lower than the
full estimate above.

<!-- infracost:start -->
*Not generated yet: runs on the next merge to `main` that changes `terraform/` (or run the "Cost" workflow manually).*
<!-- infracost:end -->

---

## Deliberate cost decisions

| Decision | Saves / month | Trade-off accepted | What production would use |
|---|---:|---|---|
| **No NAT Gateway** | ~$34 per AZ + $0.046/GB | The node sits in a public subnet with a public IP, but **no inbound ports** except 80 from CloudFront's IP list. Nothing in the private subnets needs internet access (RDS never connects out). | Nodes in private subnets, one NAT per AZ, or **VPC endpoints** for ECR / S3 / SSM / Secrets Manager to keep AWS traffic off the internet |
| **No ALB** | ~$23 ($17.48 hourly + ~1 LCU) | With one node there's nothing to balance. CloudFront does TLS and DDoS protection, Traefik does routing, Kubernetes probes do health checks. The WAF is attached to CloudFront instead. | ALB across 3 AZs in front of the nodes |
| **Single node** (k3s) instead of EKS | ~$73 (EKS control plane) + extra nodes | No high availability: if the node fails, the app is down until it's replaced. Data is safe in RDS, and the node rebuilds itself from code. | EKS (or k3s HA) across 3 AZs with autoscaling |
| **RDS Single-AZ** | ~$14 | No automatic failover to a second AZ. | RDS Multi-AZ |
| **1-day backups** | (Free-plan limit) | Can only restore to within the last day. | 7–35 days + cross-region snapshot copy |
| **One KMS key** for everything | ~$3–4 | Coarser separation between data types. | Separate keys per data class / team |
| **RDS instead of Postgres in the cluster** | costs ~$14 *more* | Worth paying for: managed backups, patching, encryption and an easy path to Multi-AZ. Postgres on the single node would lose data with the node. | RDS / Aurora |
| **c7i-flex.large** (4 GB) instead of m7i-flex.large (8 GB) | ~$8 | Right-sized from estimated memory: k3s ~0.7 GB + Calico ~0.5 GB + OS ~0.3 GB + app ~0.3 GB ≈ 1.8 GB, leaving room for monitoring. t3.small (2 GB, $15.77) would save ~$50 more but run at ~90% memory, risking pods being killed (OOM) during a demo. | Right-sized node groups with autoscaling |
| **No Argo CD** (push deploy via one restricted SSM command) | ~0.5 GB RAM | No drift detection; CI can trigger exactly one predefined SSM document on the node (deploy a signed release by git SHA), nothing else. | Pull-based GitOps (Argo CD / Flux), so CI never touches the cluster |

### The production version, roughly
| Added for production | Approx. extra / month |
|---|---:|
| EKS control plane | ~$73 |
| 3 nodes across 3 AZs | ~$200+ |
| ALB + WAF | ~$35 |
| NAT Gateway × 3 AZs (or VPC endpoints) | ~$100 |
| RDS Multi-AZ + longer backups | ~$15+ |
| **Total** | **roughly $425+ / month** vs **~$99** here |

This project is built so each of those can be added without redesigning: the app is stateless,
data lives in RDS, and everything is defined in Terraform.
