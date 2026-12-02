# SpinSpot — Delivery report

**Course:** Cloud Computing — Final project · **Team:** TODO (names) · **Date:** December 2026

> Draft prepared at project start. Everything marked **TODO** must be completed with your own
> screenshots, links and measurements before submission.

---

## 1. Context and objectives

**SpinSpot** is a web app for a student residence. Residents see
every washer and dryer of their laundry room as **Available** or **"45 min left"**, start a
machine by picking a program, ask for a 🔔 reminder when it's done, and free a machine early.
Residents sign in with their first name, apartment number and the residence access code
posted in the laundry rooms; each running machine shows who started it, and only that person
can free it.
Everybody sees the same shared state, so nobody walks to the basement for nothing.

Each resident picks **their colour** (Pink, Blue or Green gingham, or No colour for a plain
white and grey interface) when signing in; the whole
interface, and their own running machines, use it. The choice belongs to the user (it is
never inferred), is kept in the signed session cookie and can be switched from the account
menu. A **"Best time to come"** card shows the quiet and busy hours of the room, from a usage
report rebuilt every hour.

The application itself is deliberately small. The objective was to deliver it the way a real
cloud workload is delivered:

- containerised (Docker) and stored in Azure Container Registry;
- every Azure resource created by Terraform, with remote state and locking;
- private networking for data services, least-privilege identities, no secrets in Git;
- CI on both repositories, protected `main` branches;
- monitoring with alerts and a dashboard.

## 2. Architecture overview

![Global architecture](diagrams/architecture.png)
*(TODO: export `diagrams/architecture.drawio` to PNG from draw.io)*

**Request path:** a user opens the public HTTPS URL → the Container Apps environment's public
load balancer and Envoy ingress → the Flask web app. The app reads and writes machine
states in Table Storage, appends each started cycle to a log table, and reads the latest
usage report from Blob Storage — all through private endpoints — and gets its secrets from
Key Vault.

**Background path:** every hour a Container Apps Job (same image, command
`python reporter.py`) reads the last 7 days of the cycle log, computes cycles per hour and
room, and writes `reports/latest.json` plus a dated copy. If the job fails, the page simply
shows the previous report: a failed job degrades freshness, not availability.

**Options considered**

| Option | Why not chosen |
|---|---|
| App Service + Azure Functions | Two different deployment models (container + function code); VNet integration needs a paid plan for each |
| AKS | Far too heavy for one small app: node pool cost and cluster operations |
| Single VM with Docker | We would patch the OS ourselves, no built-in autoscaling or managed ingress |
| Application Gateway as entry point | ~€150+/month on its own; Container Apps already provides a public load balancer with TLS |
| **Container Apps + Container Apps Job** ✅ | One image for both workloads, scale rules built in, VNet integration on the consumption plan, managed HTTPS |

## 3. Storage design

| Storage | Type | Content | Access |
|---|---|---|---|
| Table `machines` | Table (NoSQL key-value) | 1 entity per machine: PartitionKey = room, RowKey = machine id, `ends_at`, `program`, `started_by` | Web reads/writes |
| Table `cycles` | Table (NoSQL key-value) | append-only log: PartitionKey = date, 1 entity per started cycle (room, machine, minutes, hour) | Web appends, job reads |
| Blob container `reports` | Object | `latest.json` (usage report), `history/YYYY/MM/DD/HHMM.json` | Job writes, web reads |

- **Why these two services:** a generated report is a document, naturally an object (blob).
  Partitioning the cycle log **by date** means the job reads exactly 7 partitions. Machine state is a small
  set of rows always read per room, so Table Storage with *room* as partition key answers
  "status of this room" in one partition query — cheaper and simpler than a SQL database
  for ~10 rows.
- **No "machine finished" processing:** we store when a cycle **ends**, not a status. The
  remaining time is computed on each read, so nothing has to run when a cycle ends.
- **Concurrency:** starting a machine is a conditional write (ETag, `If-Match`). If two
  residents tap the same washer at the same second, the second write fails with 412 and the
  app answers *"already running"* (HTTP 409). Tested in `tests/test_app.py`.
- **Access tier:** Hot for the account (`latest.json` is read by the app every 5 minutes).
- **Lifecycle rule:** blobs under `reports/history/` move to **Cool after 30 days** and are
  **deleted after 90 days**. History is only kept for occasional analysis, so we stop paying
  Hot prices for it and don't keep it forever.
- **Soft delete:** 7-day blob delete retention.
- **Replication: LRS.** Machine state expires within an hour and reports are rebuilt every
  hour from the log, so losing data has little impact. ZRS/GRS would double the storage price for no real benefit. For
  a business-critical dataset we would choose ZRS (zone failure) or GZRS (regional disaster).
- **Security:** public endpoint `Deny` by default (only the operators' IPs for Terraform),
  private endpoints for `blob` and `table`, no public blob access, TLS 1.2 minimum, access
  through Entra ID (managed identity) — the app never uses an account key.

## 4. Compute design

| Component | Service | Purpose | Scaling |
|---|---|---|---|
| Web app | Azure Container App (consumption profile, 0.25 vCPU / 0.5 GiB) | Serves the page and API | HTTP rule: +1 replica per 50 concurrent requests, **1 to 3** replicas |
| Reporter | Azure Container Apps Job (schedule trigger `5 * * * *`) | Build the usage report, write it to Blob | 1 replica per run, stops after ~10 s, 1 retry, 120 s timeout |

- **Why two components:** the web app is latency-sensitive and must always answer; the report
  is a periodic batch computation over a week of data. Separating them follows 12-factor
  *admin processes* and keeps that work off the request path.
- **Why min 1 replica:** with scale-to-zero the first request after idle would take several
  seconds (cold start) and trigger the latency alert; 1 replica costs a few euros per month.
- **Health probes:** liveness and readiness on `/health`.

**Alternatives compared**

| | Container Apps | App Service | Functions | AKS | VM |
|---|---|---|---|---|---|
| Unit of deploy | container | container/code | code | container | anything |
| Scheduled jobs | Jobs (native) | WebJobs | Timer trigger | CronJob | cron |
| Autoscaling | built-in (KEDA) | plan-based | built-in | HPA (to configure) | manual / VMSS |
| VNet integration | consumption OK | Basic+ plan | Premium plan | yes | yes |
| Ops effort | low | low | low | high | high |

## 5. Network design

![Network](diagrams/network.png) *(TODO: export a network page from draw.io)*

**Address plan**

| Range | Name | Usage |
|---|---|---|
| 10.20.0.0/16 | `vnet-spinspot-prod` | whole VNet (room for future subnets) |
| 10.20.0.0/23 | `snet-app` | Container Apps environment, delegated to `Microsoft.App/environments` (/23 leaves room for scaling) |
| 10.20.2.0/27 | `snet-data` | private endpoints: blob, table, Key Vault (32 addresses, 3 used) |

**NSG `nsg-app` (snet-app)**

| Prio | Dir | Source | Destination | Port | Action | Why |
|---|---|---|---|---|---|---|
| 100 | In | Internet | snet-app | TCP 443 | Allow | public HTTPS |
| 110 | In | Internet | snet-app | TCP 80 | Allow | redirect to HTTPS |
| 120 | In | AzureLoadBalancer | snet-app | 30000-32767 | Allow | LB health probes (required by Container Apps) |
| 130 | In | snet-app | snet-app | any | Allow | traffic between environment nodes |
| 4000 | In | any | any | any | **Deny** | everything else |
| 100 | Out | snet-app | snet-data | TCP 443 | Allow | Storage + Key Vault private endpoints |
| 110 | Out | snet-app | snet-app | any | Allow | intra-environment |
| 120 | Out | snet-app | Internet | TCP 443 | Allow | ACR pulls, Entra ID, Azure Monitor |
| 130 | Out | snet-app | Internet | TCP 80 | Allow | certificate revocation checks |
| 4000 | Out | any | any | any | **Deny** | everything else |

**NSG `nsg-data` (snet-data)**

| Prio | Dir | Source | Destination | Port | Action |
|---|---|---|---|---|---|
| 100 | In | snet-app | snet-data | TCP 443 | Allow |
| 4000 | In | any | any | any | **Deny** |
| 4000 | Out | any | any | any | **Deny** |

Private DNS zones `privatelink.blob.core.windows.net`, `privatelink.table.core.windows.net` and
`privatelink.vaultcore.azure.net` are linked to the VNet, so the normal service host names
resolve to private IPs from inside the VNet.

**Traffic flow, user → data**

1. Browser → `https://ca-spinspot-prod-web.<id>.francecentral.azurecontainerapps.io` (DNS → public IP of the environment load balancer).
2. NSG rule 100 allows TCP 443 → Envoy ingress terminates TLS → web container on port 8000.
3. The app asks the managed identity endpoint for an Entra ID token.
4. `st<...>.blob.core.windows.net` resolves via private DNS to the blob private endpoint in snet-data; NSG app-out 100 and data-in 100 allow TCP 443.
5. Storage checks the token's RBAC role (Blob / Table Data Contributor) and answers.

## 6. Cloud-native engineering

**Repositories:** `spinspot-app` (code, Dockerfile, app CI) and `spinspot-infra`
(Terraform, infra CI, this report). TODO: links.

**Branching strategy — GitHub Flow:** `main` is always deployable and protected (PR required,
1 approval, CI checks must pass, no force-push). Work happens on short-lived branches
`feat/...`, `fix/...`, `infra/...`, `docs/...`, merged by squash. Commit messages follow
*Conventional Commits* (`feat: add pink/blue toggle`, `infra: add private endpoints`).

**Pipelines** (TODO: screenshots of green runs)

| Repo | Trigger | Steps |
|---|---|---|
| app — CI | PR + push to main | ruff lint/format → pytest (29 tests) → gitleaks → `docker build` |
| app — CD (optional) | push to main, manual | OIDC login → build → push to ACR → `az containerapp update` (TODO: enabled or not, and why) |
| infra — CI | PR + push to main | `terraform fmt -check` → `init -backend=false` → `validate` → tflint → gitleaks |

**IaC organisation:** one file per domain (network, storage, compute, security, monitoring),
variables + `environments/prod/prod.tfvars`, partial backend config in
`environments/prod/backend.hcl`. Remote state in Azure Storage with Entra ID auth; locking by
blob lease. Secrets are generated by Terraform (`random_password`) or read from other
resources and written straight to Key Vault — none in code or tfvars. Two-phase first deploy:
`deploy_apps=false` (infra + empty registry) then `true` once the image is pushed.

**12-factor**

| Factor | How |
|---|---|
| I. Codebase | one repo per deployable, many deploys from it |
| II. Dependencies | `requirements.txt`, isolated in the Docker image |
| III. Config | env vars only (storage name, identity client ID, secrets via Key Vault refs) |
| IV. Backing services | Storage, Key Vault, App Insights attached by URL/identity, swappable per environment |
| V. Build, release, run | CI builds the image, a tag is released, Container Apps runs it |
| VI. Processes | stateless web process; state lives in Blob/Table |
| VII. Port binding | gunicorn binds `$PORT` (8000) |
| VIII. Concurrency | scale out by replicas (HTTP rule) |
| IX. Disposability | fast start, health probes, replicas can be killed anytime |
| X. Dev/prod parity | same image locally (`docker run`) and in Azure |
| XI. Logs | stdout → Log Analytics |
| XII. Admin processes | the reporter runs as a separate job from the same image |

## 7. Security, governance and monitoring

**Identities and RBAC**

| Principal | Role | Scope |
|---|---|---|
| `id-spinspot-prod-app` (user-assigned MI, web + job) | AcrPull | container registry |
| same | Storage Blob Data Contributor | storage account |
| same | Storage Table Data Contributor | storage account |
| same | Key Vault Secrets User (read only) | key vault |
| Terraform deployer | Key Vault Secrets Officer | key vault |
| Teammates | Storage Blob Data Contributor | state storage account |

Every role is scoped to one resource, not the resource group or subscription. ACR admin user
is disabled.

**Secrets:** `flask-secret-key` (signs the login session cookie), `residence-code` (the
6-digit login code) — both generated by Terraform — and `appinsights-connection-string`
live in Key Vault (RBAC mode, firewall Deny + private endpoint, soft delete). Container Apps
pulls them with the managed identity through *Key Vault references*; the app only sees env vars.
Gitleaks scans the full history on every PR. Known limit: generated values are also in the
Terraform state, which is why the state account is private and Entra ID-protected.

**Governance:** tags `owner`, `project`, `environment` (+ `managed_by`) on every resource
through `local.tags`. Custom policy *Require owner, project and environment tags* assigned to
the resource group with effect **Audit** (Deny would block NICs Azure creates for private
endpoints). TODO: screenshot of the compliance page.

**Monitoring**

| Alert | Signal | Threshold | Severity |
|---|---|---|---|
| Availability | standard web test on `/health` from Paris, Amsterdam, Dublin every 5 min | fails from ≥ 2 locations | 1 |
| HTTP 5xx | Container App `Requests`, `statusCodeCategory = 5xx` | > 5 in 5 min | 2 |
| Latency | App Insights `requests/duration` | avg > 1.5 s over 5 min | 3 |
| Report failed | log query on `ContainerAppConsoleLogs_CL` | any "Report failed" in 1 h | 3 |

All alerts go to an email action group. **Dashboard:** Azure Monitor Workbook *SpinSpot -
operations dashboard* (requests by status, avg/p95 latency, availability per location, job
logs). TODO: screenshot.

## 8. Cost analysis

Estimate for France Central, ~730 h/month, low traffic. **TODO: confirm each line with the
[Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/) and paste the export.**

| Resource | Assumption | ≈ €/month |
|---|---|---|
| Container App (web) | 1 replica 0.25 vCPU / 0.5 GiB always on, minus monthly free grant | 10–14 |
| Container Apps Job | 24 runs/day × ~10 s | ~0 (free grant) |
| Private endpoints ×3 | ~€7 each + negligible data | ~21 |
| Private DNS zones ×3 | €0.50 each | 1.5 |
| Container Registry Basic | fixed | ~5 |
| Log Analytics + App Insights | < 1 GB/month ingestion | 0–3 |
| Availability test | 3 locations every 5 min | TODO check |
| Storage (blob + table, LRS) | a few MB | < 1 |
| Key Vault | a few thousand operations | < 0.5 |
| **Total** | | **≈ 40–45** |

**Savings options:** private endpoints are the biggest line — service endpoints would be free
but less isolated; scale-to-zero would save ~€12 at the price of cold starts; destroying the
environment outside demo periods (`terraform destroy`, redeploy in ~10 min) protects the
$100 student credit.

## 9. Limits and lessons learned

TODO: replace with what really happened. Starting points:

- **Not done / weaknesses:** single environment (prod); single region, no DR; login is a shared residence code, not
  individual accounts (Entra External ID would give real accounts and password resets) and
  there is no rate limit on login attempts; machine state
  is declared by residents, not read from the machines (a real product would use IoT sensors,
  e.g. Azure IoT Hub); reminders only work while the page is open (Web Push would fix it); Terraform state contains generated secrets; the storage account still allows shared
  key auth (the app never uses it — disabling it is the next step); CD optional (TODO: status).
- **Difficulties (expected):** Students subscription region/policy limits; RBAC propagation
  delays (first apply sometimes needs a re-run); chicken-and-egg between the registry and the
  Container App (solved with `deploy_apps`); firewalled Key Vault/Storage from home IPs.
- **What we'd do differently:** modules per domain with a dev environment, OIDC deployments
  from GitHub instead of laptops, Front Door + WAF in front of the app.

## 10. Annexes

- Application repo: TODO URL — Infrastructure repo: TODO URL — Public URL: TODO
- **Deploy from scratch:** see infra `README.md` → "Deploy from scratch" (bootstrap → tfvars →
  apply with `deploy_apps=false` → push image → apply with `deploy_apps=true`).
- **Destroy:** `terraform destroy -var-file=environments/prod/prod.tfvars`, then optionally
  `az group delete -n rg-spinspot-tfstate`.
- Manual (non-IaC) actions, as allowed by the brief: Terraform state bootstrap
  (`bootstrap/bootstrap-state.sh`), resource provider registration, branch protection rules,
  inviting teammates to the subscription.
