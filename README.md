# World Weather

A small web app that shows the **current weather** for cities around the world and keeps a
**historical record** of it over time, with a temperature chart for the last 24 hours, 7 days or 30 days.

---

## Documentation

| Doc | What's in it |
|---|---|
| [terraform/README.md](terraform/README.md) | AWS infrastructure: what's created, security decisions, how to deploy |
| [docs/costs.md](docs/costs.md) | Monthly cost breakdown and the cost trade-offs (no NAT, no ALB, single node) |
| [docs/architecture.excalidraw](docs/architecture.excalidraw) | Editable architecture diagram ([excalidraw.com](https://excalidraw.com)) |

![Architecture](docs/architecture.png)

---

## How it works

```mermaid
flowchart LR
    user([Browser]) -->|HTTPS| fe[frontend<br/>nginx + static HTML/JS]
    fe -->|GET /api/*| api[api<br/>FastAPI, read-only]
    api -->|SELECT| db[(PostgreSQL)]
    col[collector<br/>every 15 min] -->|INSERT| db
    col -->|HTTPS| om[Open-Meteo API]
    mig[migrate<br/>runs once per deploy] -->|tables + users| db
```

| Component | What it does |
|---|---|
| **frontend** | nginx serves the web page (plain HTML/CSS/JS, no frameworks) and forwards `GET /api/*` to the API. |
| **api** | Reads weather from the database and returns JSON. It never calls the internet. |
| **collector** | Every 15 minutes it fetches the current weather for all cities from [Open-Meteo](https://open-meteo.com) (free, no API key) and saves it. On its first run it also loads 30 days of hourly history so the charts aren't empty. |
| **migrate** | Runs once per deployment. Creates the tables, adds the cities, and creates the database users. |
| **PostgreSQL** | Stores two tables: `locations` (the cities) and `observations` (one weather reading per city per timestamp). |

The **api**, **collector** and **migrate** are one Docker image with three different start commands,
so there's one thing to build, scan and sign.

---

## API

| Endpoint | Returns |
|---|---|
| `GET /api/weather/current` | Every city with its latest reading |
| `GET /api/locations/{id}/history?hours=24` | Readings for one city over the last *N* hours (1–720) |
| `GET /healthz` | Liveness: the process is running |
| `GET /readyz` | Readiness: the database is reachable |

`/healthz` and `/readyz` are for Kubernetes only. The frontend doesn't forward them, so they aren't
reachable from the internet.

---

## Project structure

```
backend/
  weather/
    db.py            database connection + the two tables
    api.py           REST API
    collector.py     fetches + stores weather, backfills history
    migrate.py       creates tables, cities and least-privilege DB users
  requirements.in    libraries we use (edit this)
  requirements.txt   exact versions + hashes (generated, don't edit)
  Dockerfile
frontend/
  public/            index.html, app.js, style.css
  nginx.conf         web server config + security headers
  Dockerfile
docker-compose.yml   runs the whole stack locally
scripts/
  smoke-test.sh      end-to-end test of the real images (used by CI)
  bootstrap-k3s.sh   installs k3s + Calico on the node's first boot
k8s/                 Kubernetes manifests, one file per kind:
  namespace.yaml       namespace with Pod Security "restricted"
  networkpolicy.yaml   default-deny + the only allowed flows (Calico)
  configmap.yaml       non-secret config
  job.yaml             migrate Job (tables, cities, least-privilege DB users)
  deployment.yaml      api + frontend (2 replicas each)
  service.yaml         internal Services
  ingress.yaml         Traefik ingress -> frontend
  cronjob.yaml         collector, every 15 minutes
scripts/deploy.sh    deploy runbook (verify signatures -> secrets -> migrate -> app)
terraform/           AWS infrastructure (see terraform/README.md)
.github/             CI workflow + Dependabot
```

---

## Run it locally

Requirements: Docker with Compose.

```bash
docker compose up --build -d
```

Open **http://localhost:8080**. The first collector run loads 30 days of history, so charts are filled
within a few seconds.

```bash
docker compose logs -f collector   # watch data collection
docker compose down                # stop (data is kept)
docker compose down -v             # stop and delete the database
```

The passwords in `docker-compose.yml` are throwaway local values. In production, secrets come from
AWS Secrets Manager and are never stored in Git.

---

## Security

Security is built into each layer rather than added at the end.

### Application
- **Least-privilege database users.** Each component has its own DB user:
  | User | Can |
  |---|---|
  | `weather_api` | read only |
  | `weather_collector` | read + add new rows (**cannot** change or delete history) |
  | admin | used only by the `migrate` job |

  A compromised API pod can't modify data, and a compromised collector can't erase history.
- **Smallest possible network exposure.** Only the collector talks to the internet (Open-Meteo). The API
  only talks to the database.
- **TLS to the database is required by default**. It's switched off only in local docker-compose.
- **External data is untrusted.** Every value from Open-Meteo is converted to its expected type before
  it's saved, and the collector fails loudly on unexpected data.
- **Safe SQL.** All queries go through SQLAlchemy with bound parameters. The one place that builds SQL
  (creating DB users) uses `psycopg.sql` for safe quoting.
- **Bounded input.** History requests are limited to 30 days; invalid input returns `422`.
- **No public API docs** (`/docs` and `/openapi.json` are disabled).

### Web / frontend
- **AWS WAF** in front of everything (on CloudFront): per-IP rate limiting, IP reputation list, and
  AWS managed rules for XSS, path traversal, SQL injection and known exploit payloads (e.g. Log4Shell).
- **Strict Content-Security-Policy:** only our own scripts and styles, no inline JavaScript, no
  third-party code. API data is always written with `textContent`, never `innerHTML`, so it can't be
  run as HTML (XSS-safe by design).
- Security headers: `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy`,
  `frame-ancestors 'none'` (no clickjacking), and the nginx version is hidden.
- Only `GET` is allowed. Unknown paths return `404`.

### Containers
- **Non-root users** (uid 10001 for Python, 101 for nginx). Code is owned by root, so the running
  process can't modify itself.
- Designed for a **read-only root filesystem** with **all Linux capabilities dropped**. The local
  docker-compose already runs this way.
- **Base images are pinned by digest** (`@sha256:...`), not just by tag, because tags can be re-pointed.
- `pip` is removed from the final image.

### Supply chain
- `requirements.txt` pins **exact versions with SHA-256 hashes**. The Docker build uses
  `pip install --require-hashes`, so a tampered package is rejected.
- Dependencies are locked with a **14-day cooldown** (`--exclude-newer`), which keeps out brand-new and
  possibly malicious releases.

---

## Updating dependencies

```bash
# 1. edit backend/requirements.in
# 2. regenerate the lock file (date = 14 days ago)
uv pip compile backend/requirements.in --generate-hashes --python-version 3.14 \
  --exclude-newer 2026-11-15 -o backend/requirements.txt
# 3. commit both files
```

---

## Status and roadmap

**Done**
- [x] App: frontend, API, collector, migration
- [x] Local stack with production-like hardening (docker-compose)

**Production on AWS** (region `eu-north-1`)
- [x] **Terraform:** VPC, EC2 (k3s), RDS PostgreSQL (private, encrypted), ECR, KMS, Secrets Manager,
      CloudFront + AWS WAF in front, remote state in S3 (applied: see [terraform/README.md](terraform/README.md))
- [x] **Kubernetes (k3s + Calico)** ([`k8s/`](k8s/)): default-deny network policies (verified: the api
      pod can reach only its database), Pod Security `restricted`, collector as a CronJob, migrate as a
      Job, secrets from Secrets Manager, no Kubernetes API tokens in pods
- [x] **GitHub Actions:**
      - [`ci.yml`](.github/workflows/ci.yml) (every PR and push, **no AWS access**): secret scan (gitleaks),
        lint + security rules (ruff), dependency CVEs (pip-audit), workflow lint (actionlint), Terraform
        fmt/validate, IaC + image CVE scans (Trivy), end-to-end smoke test
      - [`build-push.yml`](.github/workflows/build-push.yml) (only after CI **succeeds** on `main`): rebuild
        the tested commit, scan again, SBOM, push to ECR via OIDC (no stored keys), tag = git SHA,
        **sign with cosign** using a KMS key (private key never leaves AWS)
      - [`cost.yml`](.github/workflows/cost.yml): every PR that changes `terraform/` gets a comment with the
        monthly cost before vs. after (Infracost, no AWS access)
      - Dependabot keeps pinned versions fresh (14-day cooldown)
- [x] **Deploy** ([`scripts/deploy.sh`](scripts/deploy.sh), run through the SSM document `weather-deploy`):
      CI can only pass a git SHA; the node **verifies the cosign signatures**, then deploys **by digest**,
      runs the migration and checks the rollout; CI then checks the live site through CloudFront
- [ ] Monitoring and alerts

**Production roadmap (beyond this assignment)**
- Multi-AZ high availability (EKS across 3 AZs, RDS Multi-AZ)
- GuardDuty, AWS Config, runtime threat detection (Falco)
- Separate dev / staging / prod accounts under AWS Organizations
