# World Weather

A small web app that shows the **current weather in 8 cities around the world** and keeps a
**history** of it, with a temperature chart for the last 24 hours, 7 days or 30 days. It runs on AWS,
on Kubernetes, defined in Terraform and delivered by GitHub Actions.

**Live:** https://d2ye05gawk28p1.cloudfront.net

The app is simple on purpose. The point of this project is **how** a service like this is built and
operated: securely, reproducibly, at a sensible cost, with every decision written down. It is written
as if I own the architecture and security posture, and a junior developer and a junior DevOps engineer
are building it with me, so each section says what was decided, why, and what the team should follow.

---

## For reviewers: where to find what

| Assignment requirement | Where it is |
|---|---|
| Frontend, backend, database | [`frontend/`](frontend/), [`backend/`](backend/), RDS PostgreSQL ([`terraform/infra/database.tf`](terraform/infra/database.tf)) |
| Current weather for multiple locations + history | 8 cities, collected every 15 minutes, 30 days of history ([How it works](#how-it-works)) |
| AWS | Everything in [`terraform/infra/`](terraform/infra/) (region `eu-north-1`) |
| Kubernetes | k3s + Calico on EC2, manifests in [`k8s/`](k8s/) |
| Terraform | [`terraform/`](terraform/) + [its README](terraform/README.md) |
| GitHub Actions | [`.github/workflows/`](.github/workflows/) ([CI/CD](#cicd-and-supply-chain)) |
| Security first | [Security, layer by layer](#security-layer-by-layer) |
| Resilience, scale, high availability | [Resilience, scale and HA](#resilience-scale-and-high-availability) |
| Cost | [Cost](#cost) + [`docs/costs.md`](docs/costs.md) |
| Monitoring | [Monitoring](#monitoring) |
| Production readiness | [What would change for production](#what-would-change-for-production) |

**A 10-minute tour:** open the live site → look at the [architecture](#architecture) → read the
[key decisions](#key-decisions-and-trade-offs) → skim [`k8s/networkpolicy.yaml`](k8s/networkpolicy.yaml),
[`.github/workflows/build-push.yml`](.github/workflows/build-push.yml) and
[`scripts/deploy.sh`](scripts/deploy.sh).

---

## Architecture

**What is deployed today:**

![Architecture](docs/architecture.png)

A request goes: **browser → CloudFront (HTTPS) + AWS WAF → EC2 node (port 80, from CloudFront only)
→ Traefik → frontend (nginx) → api (FastAPI) → RDS PostgreSQL** in private subnets.
Separately, the **collector** CronJob fetches the weather from Open-Meteo every 15 minutes and writes
it to the database.

**The production-grade target** (everything in red is what production adds):

![Production-grade target](docs/architecture-production.png)

Both diagrams are in [`docs/architecture.excalidraw`](docs/architecture.excalidraw) (open it at
[excalidraw.com](https://excalidraw.com)).

---

## Principles for the team

Every decision in this repo follows these rules. They're what I'd agree with the team before
anyone writes code.

1. **Security is part of every decision**, not a phase at the end.
2. **No long-lived credentials anywhere**: not in GitHub, not on the server, not on laptops.
3. **Least privilege** at every level: AWS IAM, the network, Kubernetes and the database.
4. **Everything as code**: nothing is created by clicking in the console. Every change goes through Git.
5. **Verify, don't assume**: a control isn't done until it has been tested (see [Verified](#verified-not-just-configured)).
6. **Cost-aware**: every trade-off is written down, together with what production would use instead.

---

## Key decisions and trade-offs

| Decision | Why | What we gave up / production alternative |
|---|---|---|
| **k3s on one EC2 node** instead of EKS | Real, certified Kubernetes for a fraction of the cost: the EKS control plane alone is ~$73/month. Half the memory of kubeadm, built-in ingress (Traefik), rebuilds itself from `user_data` in minutes. | No HA. Production: EKS across 3 AZs. |
| **Calico** as the network plugin | Enforces Kubernetes NetworkPolicies (default deny). | |
| **RDS** instead of Postgres in the cluster | Data lives apart from the node: if the node dies or is rebuilt, nothing is lost. Managed backups, patching, encryption. | Costs ~$14/month more. Production: Multi-AZ / Aurora. |
| **CloudFront + WAF** in front, **no ALB** | HTTPS, DDoS protection and WAF at the edge, for free or close to it. With one node there's nothing to load-balance. | Production: ALB across 3 AZs behind CloudFront. |
| **Node in a public subnet, no NAT Gateway** | A NAT Gateway would add ~$34/month (about a third of the bill). The node has **no open ports** except 80 from CloudFront's IP list, no SSH, and pods' egress is restricted by Calico. | Production: private subnets + NAT / VPC endpoints + CloudFront VPC origin. |
| **API and collector separated** | The API never calls the internet: it only reads the DB. If Open-Meteo is down, the site keeps serving the latest data. A compromised API can't send data out. | |
| **Deploy through one locked-down SSM document**, not ArgoCD | CI can only pass a git SHA; the node verifies signatures and deploys by digest. No cluster credentials in GitHub, no extra component to run on a 4 GB node. | No drift detection. Production: ArgoCD (pull-based GitOps). |
| **cosign signing with a KMS key**, not keyless | The private key never leaves KMS. Keyless signing would publish the private repo's details to a public transparency log. | |
| **Region `eu-north-1`** | The account's SCP only allows this region (the CloudFront WAF lives in `us-east-1`, which is allowed). | |
| **`c7i-flex.large`** (4 GB) | The smallest allowed type that runs k3s + Calico + the app safely (~45% memory). [Full reasoning](terraform/README.md#why-c7i-flexlarge-for-the-node). | |

---

## How it works

```mermaid
flowchart LR
    user([Browser]) -->|HTTPS| cf[CloudFront + WAF]
    cf -->|HTTP :80| fe[frontend<br/>nginx + static HTML/JS]
    fe -->|GET /api/*| api[api<br/>FastAPI, read-only]
    api -->|SELECT| db[(PostgreSQL)]
    col[collector<br/>every 15 min] -->|INSERT| db
    col -->|HTTPS| om[Open-Meteo API]
    mig[migrate<br/>once per deploy] -->|tables + users| db
```

| Component | What it does |
|---|---|
| **frontend** | nginx serves the page (plain HTML/CSS/JS, no frameworks) and forwards `GET /api/*` to the API. |
| **api** | Reads weather from the database and returns JSON. It never calls the internet. |
| **collector** | Every 15 minutes it fetches the current weather for all cities from [Open-Meteo](https://open-meteo.com) (free, no API key) and saves it. On its first run it loads 30 days of hourly history so the charts aren't empty. Retries with backoff; inserts are idempotent, so a re-run never creates duplicates. |
| **migrate** | Runs once per deployment. Creates the tables, adds the cities and creates the least-privilege DB users. |
| **PostgreSQL** | Two tables: `locations` (the cities) and `observations` (one reading per city per timestamp). |

The api, collector and migrate are **one Docker image with three start commands**, so there's one
thing to build, scan and sign.

### API

| Endpoint | Returns |
|---|---|
| `GET /api/weather/current` | Every city with its latest reading |
| `GET /api/locations/{id}/history?hours=24` | Readings for one city over the last *N* hours (1–720) |
| `GET /healthz` | Liveness: the process is running |
| `GET /readyz` | Readiness: the database is reachable |

`/healthz` and `/readyz` are for Kubernetes only: nginx doesn't forward them, so they aren't reachable
from the internet.

---

## Security, layer by layer

### Edge
- **AWS WAF** on CloudFront: per-IP rate limit (500 requests / 5 min → `429`), IP reputation list, and
  AWS managed rules for OWASP-style attacks (XSS, path traversal), SQL injection and known exploit
  payloads such as Log4Shell. Rolled out in **count mode first**, tested, then switched to blocking.
- **CloudFront**: HTTPS only (HTTP redirects), `GET`/`HEAD` only, HSTS, DDoS protection (Shield Standard).

### Network and node
- **No inbound ports except 80, and only from CloudFront's IP list** (AWS-managed prefix list).
  No SSH, no Kubernetes API (6443) exposed. Admin access is through **SSM Session Manager** (IAM-authenticated,
  logged in CloudTrail).
- **IMDSv2 required with hop limit 1**: containers can't reach the node's AWS credentials.
- **RDS in private subnets** with no route to the internet; port 5432 open only to the node's security group;
  TLS enforced (`rds.force_ssl=1`).
- **VPC flow logs** for every connection, accepted and rejected.

### Kubernetes
- **Default-deny NetworkPolicies** (Calico), then one rule per allowed flow:
  Traefik → frontend → api → RDS. Only the collector may reach the internet (HTTPS), and even it can't
  reach the node's metadata/credentials address.
- **Pod Security `restricted`** enforced on the namespace. Every pod: non-root, read-only root filesystem,
  all Linux capabilities dropped, no privilege escalation, seccomp, **no Kubernetes API token**.
- **Images deployed by digest** (`@sha256:...`) after their signature is verified.
- **k3s hardening**: Kubernetes Secrets encrypted at rest, API audit log, `protect-kernel-defaults` (CIS),
  admin kubeconfig readable by root only.

### Identities and secrets
- **No AWS access keys anywhere.** GitHub Actions gets 1-hour credentials through **OIDC**, only from the
  `main` branch of this repo, matched by the **immutable owner and repo IDs** (a deleted and re-created
  repo with the same name gets nothing).
- The CI role can only push images to our 2 repos, sign with the cosign key, and run the one deploy document.
- **Three database users**:

  | User | Can |
  |---|---|
  | `weather_api` | read only |
  | `weather_collector` | read + add rows (**cannot** change or delete history) |
  | admin | used only by the `migrate` Job; password managed and rotated by RDS |

- **No secrets in Terraform state**: app passwords are ephemeral values written with write-only
  attributes straight to Secrets Manager. The deploy runbook passes them to Kubernetes through a
  memory-only (tmpfs) directory.
- **One customer-managed KMS key** encrypts RDS, Secrets Manager, EBS, ECR and logs.

### Application
- All SQL goes through SQLAlchemy with bound parameters; the one place that builds SQL (creating
  DB users) uses `psycopg.sql` for safe quoting.
- Input is bounded (history ≤ 30 days, invalid input → `422`); API docs (`/docs`, `/openapi.json`) are disabled.
- Data from Open-Meteo is treated as untrusted and converted to the expected types before it's stored.
- **Strict Content-Security-Policy** (only our own scripts and styles, no inline JavaScript), and API data
  is always rendered with `textContent`, never `innerHTML`.

### Containers and supply chain
- Non-root images (uid 10001 / 101), code owned by root, `pip` removed from the final image.
- **Base images pinned by digest**, OS packages patched at build time.
- `requirements.txt` pins **exact versions with SHA-256 hashes** (`pip install --require-hashes`).
- **14-day cooldown** on new versions (dependency lock, Dependabot, tool versions), so brand-new and
  possibly malicious releases are kept out.
- GitHub Actions pinned to **full commit SHAs**; scanning tools run as version-pinned containers.

---

## CI/CD and supply chain

```mermaid
flowchart LR
    push([push / PR]) --> ci[CI<br/>no AWS access]
    ci -->|success on main| bp[Build, push & deploy]
    bp --> ecr[(ECR<br/>signed images)]
    bp -->|ImageTag = git SHA| ssm[SSM document<br/>weather-deploy]
    ssm --> node[k3s node:<br/>verify signature → migrate → deploy by digest]
    node --> live[check live site]
```

| Workflow | When | What it does |
|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | every PR and push | **No AWS access.** Secret scan of the full git history (gitleaks), lint + security rules (ruff), dependency CVEs (pip-audit), workflow lint (actionlint), Terraform fmt/validate, IaC scan (Trivy config), image CVE scan (Trivy image), and an **end-to-end smoke test** of the real images that also checks the security controls (422 on bad input, 404 on internal paths, 403 on POST, CSP present). |
| [`build-push.yml`](.github/workflows/build-push.yml) | only after CI **succeeds** on `main` | Rebuilds the tested commit, scans again, creates an **SBOM** (CycloneDX), pushes to ECR via OIDC (immutable tag = git SHA), **signs with cosign + KMS**, then runs the deploy document and checks the live site. |
| [`cost.yml`](.github/workflows/cost.yml) | changes to `terraform/` | On a PR: comments with the monthly cost before vs. after. After merge to `main`: recalculates the cost and updates the generated block in [`docs/costs.md`](docs/costs.md). Infracost, no AWS access. |
| Dependabot | weekly | Updates pinned versions (pip, Docker, Actions, Terraform) with a 14-day cooldown. |

**The deploy** ([`scripts/deploy.sh`](scripts/deploy.sh), packaged with the manifests into the SSM
document by [`terraform/infra/deploy.tf`](terraform/infra/deploy.tf)):
1. CI can pass **one parameter only**: a 40-character git SHA (enforced by `allowedPattern`).
2. The node **verifies the cosign signatures**. If verification fails, nothing is deployed.
3. It loads the DB secrets from Secrets Manager, runs the migration Job, and rolls out the app **by digest**.
4. Changing the manifests or the runbook requires a reviewed `terraform apply`. CI can choose *which signed
   image* runs, nothing more.

**Rollback:** run the deploy document with the previous SHA (`terraform output deploy_command`), or `git revert`.

---

## Resilience, scale and high availability

**What's resilient today:**
- **api and frontend: 2 replicas each** with readiness and liveness probes, so rolling updates have no
  downtime and one crashed pod doesn't take the site down.
- **The API doesn't depend on Open-Meteo.** If it's down, the collector retries with backoff, the
  Job retries, and the site keeps serving the latest data.
- **The collector is idempotent** (`ON CONFLICT DO NOTHING`) and never runs twice at the same time.
- **Data lives in RDS**, separate from the node. The node holds no state and **rebuilds itself from code**
  (`user_data`) in a few minutes.

**Honest limits:** this is **not highly available**. There's one node and a Single-AZ database. If the
node fails, the site is down until it's replaced (minutes). This is a deliberate cost decision, documented
in [`docs/costs.md`](docs/costs.md).

**Scaling path** (no redesign needed, because the app is stateless and data is in RDS): EKS across 3 AZs
with HPA + Karpenter, RDS Multi-AZ or Aurora with read replicas for the read-only API, and CloudFront
caching for the API (the data only changes every 15 minutes).

---

## Monitoring

**What exists today:**
- Kubernetes **readiness/liveness probes** (`/readyz` checks the DB).
- **Failed collector runs stay visible** (`failedJobsHistoryLimit: 3`).
- **VPC flow logs**, **k3s API audit log**, **CloudTrail** (all AWS API calls, including every SSM session).
- **WAF metrics** and sampled requests in CloudWatch, per rule.
- **ECR scan on push**, and the pipeline's live-site check after every deploy.
- An AWS Budgets alert on the account.

**The biggest gap, stated first:** there's **no alerting** yet. The first thing I'd add is a
**data-freshness metric** (time since the last successful collection), because the API can be up and
healthy while the collector has been failing for hours. Then: Prometheus + Grafana (or CloudWatch
Container Insights), alerts on error rate and latency, and full WAF logs to S3.

---

## Cost

About **$99/month** running 24/7 (**~$3.25/day**), 75% of it the EC2 node. Stopping the node and the
database when not in use brings it down to a few dollars. Every cost decision (no NAT, no ALB, single
node, Single-AZ) is listed with what it saves and what production would use:
**[docs/costs.md](docs/costs.md)**. A production-grade version would be roughly **$425+/month**.

Every PR that changes the infrastructure gets an automatic cost-diff comment, and after the merge the
estimate in `docs/costs.md` is updated automatically ([`cost.yml`](.github/workflows/cost.yml)).

---

## Verified, not just configured

Each control was tested against the running system:

| Check | Result |
|---|---|
| Direct access to the node on ports 80, 22, 6443 | blocked (only CloudFront gets through) |
| From inside an api pod: RDS / internet / node credentials (169.254.169.254) / Kubernetes API | reachable / blocked / blocked / blocked |
| DB roles: the api user trying to write, the collector trying to delete | denied |
| WAF in count mode: normal app traffic | 0 false positives |
| WAF in block mode: XSS, path traversal, SQL injection, Log4Shell, missing User-Agent | `403` at CloudFront (never reaches the node) |
| WAF rate limit: burst of 650 requests | `429` |
| Internal paths, API docs, `POST` | `404` / `404` / `403` |
| Deploy with a failing signature check | refused to deploy |
| Running images vs. signed images in ECR | same digests |
| `terraform plan` against the live account | no changes (no drift) |

Testing the WAF also found a real gap: the Common rule set did **not** catch SQL injection, so the SQLi
rule set was added. That's why rule 5 above ("verify, don't assume") matters.

---

## What would change for production

The right-hand diagram above, in short:
- **Edge:** Route 53 + ACM (own domain, TLS all the way to the origin), ALB across 3 AZs as a **CloudFront
  VPC origin** (no public IP at all).
- **Compute:** EKS with nodes in private subnets, NAT per AZ + VPC endpoints, Karpenter + HPA,
  IAM roles per workload (Pod Identity / IRSA).
- **Data:** Aurora PostgreSQL with automatic failover, 7–35 day backups, deletion protection
  (`protect_data = true`).
- **In the cluster:** ArgoCD (GitOps), **Kyverno** (only signed images and compliant pods can run, enforced
  at admission), **Falco** (runtime detection), Prometheus/Grafana with a data-freshness alert.
- **Accounts:** separate dev / staging / prod AWS accounts under AWS Organizations, centralized CloudTrail,
  GuardDuty (blocked in this sandbox account).

---

## Project structure

```
backend/
  weather/
    db.py              database connection + the two tables
    api.py             REST API
    collector.py       fetches + stores weather, backfills history
    migrate.py         creates tables, cities and least-privilege DB users
  requirements.in      libraries we use (edit this)
  requirements.txt     exact versions + hashes (generated, don't edit)
  Dockerfile
frontend/
  public/              index.html, app.js, style.css
  nginx.conf           web server config + security headers
  Dockerfile
k8s/                   Kubernetes manifests, one file per kind
  namespace.yaml         namespace with Pod Security "restricted"
  networkpolicy.yaml     default deny + the only allowed flows (Calico)
  configmap.yaml         non-secret config
  job.yaml               migrate Job
  deployment.yaml        api + frontend (2 replicas each)
  service.yaml           internal Services
  ingress.yaml           Traefik ingress -> frontend
  cronjob.yaml           collector, every 15 minutes
terraform/             AWS infrastructure (see terraform/README.md)
  bootstrap/             S3 bucket for Terraform state (once)
  infra/                 everything else
scripts/
  bootstrap-k3s.sh     installs k3s + Calico on the node's first boot
  deploy.sh            deploy runbook (verify signatures -> secrets -> migrate -> app)
  smoke-test.sh        end-to-end test of the real images (used by CI)
docs/
  costs.md             cost breakdown and trade-offs
  architecture.*       diagrams (Excalidraw + PNG)
.github/
  workflows/           ci.yml, build-push.yml, cost.yml
  dependabot.yml
docker-compose.yml     the whole stack locally, with the same hardening
```

---

## Run it locally

Requirements: Docker with Compose.

```bash
docker compose up --build -d
```

Open **http://localhost:8080**. The first collector run loads 30 days of history, so the charts fill
within a few seconds.

```bash
docker compose logs -f collector   # watch data collection
./scripts/smoke-test.sh            # the same end-to-end test CI runs
docker compose down -v             # stop and delete the database
```

The passwords in `docker-compose.yml` are throwaway local values. In AWS, secrets come from
Secrets Manager and are never stored in Git.

## Deploy it to AWS

Step by step in **[terraform/README.md](terraform/README.md#how-to-deploy)**: bootstrap the state bucket,
`terraform apply`, and the node installs k3s + Calico by itself. After that, every push to `main`
is built, signed and deployed by GitHub Actions.

## Updating dependencies

```bash
# 1. edit backend/requirements.in
# 2. regenerate the lock file (date = 14 days ago)
uv pip compile backend/requirements.in --generate-hashes --python-version 3.14 \
  --exclude-newer <date 14 days ago> -o backend/requirements.txt
# 3. commit both files
```
