# Infrastructure (Terraform)

Everything the app runs on in AWS is defined here. Nothing is created by hand in the console.

> **Status**
> - ✅ Terraform code written, `terraform validate` passes, `trivy config` scan clean (in CI)
> - ✅ Applied (2026-11-29): 42 resources; node bootstrapped (k3s v1.34 Ready, Calico healthy, ~1.5 GB of 3.8 GB RAM used)
> - ✅ CI written: [`ci.yml`](../.github/workflows/ci.yml) scans this code on every push / PR (no AWS access);
>   [`build-push.yml`](../.github/workflows/build-push.yml) pushes images to ECR only after CI succeeds on `main`
> - ✅ App deployed on k3s ([`k8s/`](../k8s/)) through the SSM deploy runbook ([`deploy.tf`](infra/deploy.tf)); live at the CloudFront URL

![Architecture](../docs/architecture.png)

*The diagram shows what is deployed today. The production-grade target is under [Production differences](#production-differences).
Editable version: [`docs/architecture.excalidraw`](../docs/architecture.excalidraw) (open it at
[excalidraw.com](https://excalidraw.com)).*

---

## Layout

```
terraform/
  bootstrap/        one-time: S3 bucket for Terraform state (applied once, local state)
  infra/            everything else (state stored in that S3 bucket)
    versions.tf       Terraform + provider versions (pinned), S3 backend
    variables.tf      region, sizes, k3s/Calico versions, protect_data switch
    network.tf        VPC, subnets, internet gateway, routes
    security.tf       security groups (firewall rules)
    kms.tf            encryption key
    compute.tf        EC2 node, its IAM role, Elastic IP
    database.tf       RDS PostgreSQL + app DB passwords in Secrets Manager
    ecr.tf            container image repositories
    github-oidc.tf    role GitHub Actions uses to push images (no stored keys)
    cdn.tf            CloudFront (public HTTPS entry point)
    waf.tf            AWS WAF on CloudFront (us-east-1): rate limit + managed rules
    logging.tf        VPC flow logs
    signing.tf        KMS key for cosign image signatures
    deploy.tf         SSM deploy document (runbook + manifests) + CI/node permissions
    outputs.tf        URLs, IDs and ready-to-use commands
scripts/
  bootstrap-k3s.sh  runs on the node's first boot: installs k3s + Calico
```

The files are **flat** (no modules) on purpose: this is a single environment, and one file per
concern is easier to read and review. With several environments (dev/staging/prod), these would
become modules.

---

## What gets created

| Area | Resources |
|---|---|
| **Network** | VPC `10.0.0.0/16`; 1 public subnet for the node; 2 private subnets (2 AZs) for RDS with **no route to the internet**; the default security group stripped of all rules |
| **Compute** | 1 EC2 `c7i-flex.large` (2 vCPU, 4 GB), Amazon Linux 2023, encrypted disk, IMDSv2 only, Elastic IP. On first boot it installs **k3s v1.34** + **Calico v3.33** |
| **Database** | RDS PostgreSQL 17 `db.t4g.micro`: private, encrypted, TLS forced, admin password managed by RDS |
| **Secrets** | Secrets Manager: passwords for the `weather_api` and `weather_collector` DB users |
| **Registry** | 2 ECR repos (`weather/backend`, `weather/frontend`): immutable tags, scan on push, keep the last 40 artifacts (~20 signed releases: each image has a signature) |
| **Edge** | CloudFront: HTTPS with the default `*.cloudfront.net` certificate, security headers, GET/HEAD only, caching off |
| **WAF** | AWS WAF on CloudFront: per-IP rate limit (429), IP reputation list, Common rule set (XSS, path traversal, bad bots), known bad inputs (Log4Shell), SQL injection. Tested in count mode against the real app (no false positives) before blocking |
| **CI access** | GitHub OIDC provider + a role only the `main` branch of `NaamaBiton/weather-app` can assume (matched by immutable owner/repo IDs). It can only push images, sign them with the cosign key, and run the one deploy document |
| **Encryption** | 1 customer-managed KMS key (yearly rotation) for RDS, Secrets Manager, EBS, ECR, logs |
| **Image signing** | 1 asymmetric KMS key (ECDSA P-256) for cosign; CI may only `kms:Sign` with it, the private key can't be exported |
| **Logging** | VPC flow logs → CloudWatch Logs (30 days, encrypted) |

---

## Why `c7i-flex.large` for the node

**1. The account limits the options.** The AWS Free plan only allows free-tier-eligible instance
types (prices: eu-north-1, on-demand):

| Type | vCPU | RAM | $/month (24/7) |
|---|---|---|---:|
| t3.micro / t4g.micro | 2 | 1 GB | ~$8–10 |
| t3.small / t4g.small | 2 | 2 GB | $15.77 / $12.56 |
| **c7i-flex.large** | 2 | **4 GB** | **$66.26** |
| m7i-flex.large | 2 | 8 GB | $74.28 |

**2. Memory decides, not CPU.** The workload is light on CPU (a few requests, a collector run every
15 minutes), but Kubernetes itself needs memory:

| Component | Memory |
|---|---|
| OS | ~0.3 GB |
| k3s (API server, kubelet, containerd, Traefik, CoreDNS) | ~0.7 GB |
| Calico | ~0.5 GB |
| The app (api ×2, frontend ×2, collector) | ~0.3 GB |
| **Total** | **≈ 1.8 GB** |

- **1 GB types:** impossible.
- **2 GB types:** ~90% memory used. Kubernetes starts killing pods (OOM) under pressure, with no
  room for monitoring. Too risky.
- **4 GB (`c7i-flex.large`):** ~45% used, leaving headroom for spikes and a monitoring stack. ✅
- **8 GB (`m7i-flex.large`):** ~25% used, about $8/month for memory that isn't needed.

So `c7i-flex.large` is **the smallest allowed type that runs the stack safely** (right-sizing).

**3. Why this family**
- **c7i:** compute-optimized, 7th-generation Intel (better price/performance than older t3/m5).
  "c" gives 2 GB per vCPU vs 4 GB for "m"; we need 4 GB in total, so "c" is the cheaper fit.
- **flex:** ~5% cheaper than regular c7i. It guarantees a 40% CPU baseline and can use the full CPU
  most of the time. That suits a mostly idle web app, and unlike t3 there are no CPU credits to run out of.
- **x86, not ARM (Graviton):** Graviton is usually ~20% cheaper, but the Free plan only allows ARM
  types up to 2 GB (t4g). x86 also keeps the CI image builds single-architecture.

**4. In production** you wouldn't pick one instance by hand: EKS node groups on Graviton (e.g.
m7g/c7g) with autoscaling (Karpenter), sized from real metrics (resource requests/limits and
observed usage) rather than estimates.

The instance type is a variable (`instance_type` in `variables.tf`), so changing it is a one-line
edit. Full cost breakdown: [docs/costs.md](../docs/costs.md).

---

## Security decisions

| Decision | Why |
|---|---|
| **No SSH, no open admin ports** | The node's only inbound rule is port 80 from **CloudFront's IP list** (an AWS-managed prefix list). Shell access and `kubectl` go through **AWS SSM Session Manager**: no keys to leak, every session logged by IAM/CloudTrail. |
| **Kubernetes API not exposed** | Port 6443 is closed. `kubectl` reaches it through an SSM port-forwarding tunnel. |
| **Egress limited** | The node can only open HTTPS (443) to the internet and 5432 to the database. Inside the cluster, Calico network policies (default deny) restrict egress per pod: only the collector can reach the internet, and no pod can reach the node's credentials (169.254.169.254). Tested from inside the api pod. |
| **Database unreachable from the internet** | Private subnets with no internet route; security group allows 5432 **only from the node's security group**; `rds.force_ssl=1`. |
| **No secrets in Terraform state** | RDS generates and stores its own admin password (`manage_master_user_password`). App passwords are **ephemeral** values written with **write-only** attributes (Terraform ≥ 1.11), so they go straight to Secrets Manager and never into state. |
| **IMDSv2 required, hop limit 1** | Blocks SSRF-style credential theft, and pods can't reach the node's AWS credentials. |
| **Least-privilege IAM** | Node role: SSM + pull **our** 2 image repos + read **our** 3 secrets + decrypt with **our** key. CI role: push to our 2 repos, sign with the cosign key, run only the `weather-deploy` SSM document on the k3s node; `main` branch only, 1-hour sessions. |
| **Private registry pulls without passwords** | The kubelet uses the official ECR credential provider with the node's IAM role. The binary is pinned by SHA-256 in the bootstrap script. |
| **Encryption everywhere** | One customer-managed KMS key, rotated yearly. Terraform state is encrypted, versioned, TLS-only and private. |
| **k3s hardening** | Secrets encrypted at rest in the datastore, API audit log (metadata level, so no secret values in logs), `protect-kernel-defaults` (CIS), kubeconfig readable by root only. |
| **Pinned versions** | Terraform providers, k3s, Calico and the ECR credential provider are pinned to exact versions at least 14 days old. |
| **Replaceable node** | The node holds no state. Changing the bootstrap script rebuilds it from scratch (`user_data_replace_on_change`). |

### Scan findings we accept
This code is scanned with [Trivy](https://trivy.dev) (`trivy config`). Findings that are known and
accepted are listed in [`.trivyignore`](../.trivyignore), each with its reason (for example "RDS
backups only 1 day: Free-plan limit"). Everything else was fixed; the scan currently passes.

Run it yourself:
```bash
docker run --rm -v "$PWD":/src:ro -w /src aquasec/trivy:0.76.2 \
  config --severity MEDIUM,HIGH,CRITICAL --ignorefile .trivyignore --exit-code 1 .
```

The CI pipeline (`iac-scan` job) runs this same command on every pull request and push to `main`,
so any **new** finding fails the build.

---

## Account constraints (AWS Free plan)
This sandbox account sits in an AWS-managed Organization whose Service Control Policy:
- allows regional services **only in `eu-north-1`**: that's why everything is in Stockholm. The
  CloudFront WAF (which AWS requires in us-east-1) **is** allowed: verified with a test create/delete
  before building it,
- **blocks GuardDuty** and the Pricing API,
- allows only free-tier-eligible instance types, and limits RDS backup retention.

---

## How to deploy

### Prerequisites
- Terraform ≥ 1.11, AWS CLI v2 with the **Session Manager plugin**
- AWS credentials: `aws login --profile weather` (short-lived, no access keys)

```bash
export AWS_PROFILE=weather
```

### 1. Bootstrap (once)
```bash
cd terraform/bootstrap
terraform init
terraform apply          # creates the S3 state bucket
```

### 2. Infrastructure
```bash
cd terraform/infra
terraform init -backend-config=backend.hcl
terraform plan -out=tfplan
terraform apply tfplan   # RDS takes ~10 minutes
terraform output
```

The node installs k3s + Calico by itself in ~3–5 minutes after it starts. Progress:
```bash
aws ssm start-session --target <instance_id>
sudo tail -f /var/log/k3s-bootstrap.log
```

### 3. Use kubectl from your laptop (through SSM, no open ports)
```bash
# terminal 1: forward the Kubernetes API to localhost:6443
$(terraform output -raw ssm_kubectl_tunnel)

# terminal 2: get the kubeconfig once (admin credentials: keep it private, chmod 600)
aws ssm start-session --target <instance_id>
sudo cat /etc/rancher/k3s/k3s.yaml     # copy to ~/.kube/weather.yaml on your laptop
export KUBECONFIG=~/.kube/weather.yaml # server: https://127.0.0.1:6443
kubectl get nodes
```

### Outputs
| Output | Use |
|---|---|
| `app_url` | The public HTTPS address (CloudFront) |
| `instance_id`, `ssm_shell`, `ssm_kubectl_tunnel` | Access the node |
| `ecr_repositories` | Where CI pushes images |
| `github_ci_role_arn` | Role for the GitHub Actions workflow |
| `db_endpoint`, `secrets` | Used by the deploy runbook (embedded in the SSM document) |
| `deploy_command` | Deploy a release manually (the same command CI runs) |

---

## Costs
About **$3.25 per day / $99 per month** when running 24/7, mostly the EC2 node. Stop the node and
the database when not in use. Full breakdown and the reasoning behind each cost decision (no NAT,
no ALB, single node): **[docs/costs.md](../docs/costs.md)**.

## Tear down
```bash
cd terraform/infra && terraform destroy
```
With `protect_data = false` (the default here) this removes everything including the database and
images. The state bucket in `bootstrap/` is protected (`prevent_destroy`) and must be emptied and
removed separately.

## Production differences

![Production-grade target](../docs/architecture-production.png)

*Everything in red is what a production deployment adds (also in `docs/architecture.excalidraw`, right side).*

Set `protect_data = true` (deletion protection, final snapshot, 7-day secret recovery) and see the
"production version" table in [docs/costs.md](../docs/costs.md): EKS across 3 AZs, ALB + WAF,
private nodes with NAT or VPC endpoints, RDS Multi-AZ with longer backups, separate AWS accounts per
environment.
