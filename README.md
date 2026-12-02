# SpinSpot — infrastructure repository

Terraform code that deploys the **SpinSpot** app (washer/dryer status for a student residence; repo `spinspot-app`) on
**Microsoft Azure**. Every Azure resource is created by code, except the Terraform state
storage (one-time bootstrap script, see step 2).

```
Internet ──HTTPS──► Container Apps env (snet-app, public LB) ──► Web app: machine status + login (1-3 replicas)
                                   │                             Reporter job (cron hourly)
                                   │ private endpoints (snet-data)
                                   ├──► Storage: Tables "machines", "cycles" + Blob "reports"
                                   └──► Key Vault (session key, residence code, App Insights)
                     ACR (image) · Log Analytics · App Insights · 4 alerts · workbook dashboard
```

## Repository layout

| File | Domain |
|---|---|
| `providers.tf` | Terraform/provider versions, remote backend |
| `variables.tf` / `locals.tf` | inputs, naming, mandatory tags, resource group |
| `network.tf` | VNet, 2 subnets, 2 NSGs, private DNS zones |
| `storage.tf` | storage account, blob container, lifecycle rule, private endpoints |
| `compute.tf` | ACR, Container Apps environment, web app, scheduled job |
| `security.tf` | managed identity, RBAC, Key Vault + secrets, tag policy |
| `monitoring.tf` | Log Analytics, App Insights, availability test, 4 alerts, workbook dashboard |
| `outputs.tf` | app URL, resource group, registry, ... |
| `environments/prod/` | `prod.tfvars` (no secrets) + `backend.hcl` |
| `bootstrap/` | one-time script creating the remote state storage |
| `docs/` | delivery report + draw.io diagrams |

## Prerequisites (each teammate)

- Azure CLI (`az`), Terraform ≥ 1.6, Docker, Git
- Access to the team's Azure for Students subscription (see "Team access" below)

---

## Deploy from scratch

### 1. Log in

```bash
az login
az account set --subscription "<subscription id>"
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)   # PowerShell: $env:ARM_SUBSCRIPTION_ID = ...
```

### 2. Bootstrap the remote state (ONCE for the whole team)

```bash
./bootstrap/bootstrap-state.sh "team-xx" "mate1@junia.com mate2@junia.com"
```
It registers the resource providers, creates `rg-spinspot-tfstate` + a storage account +
container `tfstate`, gives each teammate *Storage Blob Data Contributor* on it, and prints
the values to paste into `environments/prod/backend.hcl`. Commit that file (it has names only).

State **locking** is automatic: the azurerm backend takes a blob lease during `plan`/`apply`,
so two teammates can't apply at the same time.

### 3. Fill `environments/prod/prod.tfvars`

`owner`, `alert_email`, and `admin_ip_addresses` (public IPs of whoever runs apply —
`curl ifconfig.me`). Those IPs are let through the Storage and Key Vault firewalls.

### 4. First apply (infrastructure, no app yet)

```bash
terraform init -backend-config=environments/prod/backend.hcl
terraform plan  -var-file=environments/prod/prod.tfvars
terraform apply -var-file=environments/prod/prod.tfvars
```
`deploy_apps = false` → everything is created except the Container App and Job (the registry
is still empty).

### 5. Build and push the image (from the app repo)

```bash
ACR=$(terraform output -raw acr_name)
LOGIN=$(terraform output -raw acr_login_server)
az acr login --name $ACR
cd ../spinspot-app
docker build --platform linux/amd64 -t $LOGIN/spinspot:v1 .
docker push $LOGIN/spinspot:v1
```

### 6. Second apply (deploy the apps)

Set `deploy_apps = true` (and `app_image_tag = "v1"`) in `prod.tfvars`, then:
```bash
terraform apply -var-file=environments/prod/prod.tfvars
terraform output app_url
terraform output -raw residence_code   # code to sign in (print it on the laundry room doors)
```

### 7. Check

- Open `app_url`, start a washer, switch Pink / Blue, open the page on a second phone to see the same state.
- Portal → Container Apps Job → *Execution history* (or run it now:
  `az containerapp job start -g <rg> -n <job>`).
- Portal → Monitor → Workbooks → *SpinSpot - operations dashboard*.

### New app version

Push a new tag (`v2`), set `app_image_tag = "v2"`, `terraform apply`.

## Destroy

```bash
terraform destroy -var-file=environments/prod/prod.tfvars
# optional, the state storage too:
az group delete -n rg-spinspot-tfstate
```

## Team access

- The subscription owner gives each teammate **Contributor** + **User Access Administrator**
  (or **Owner**) on the subscription so they can create resources *and* role assignments.
  Portal → Subscriptions → Access control (IAM) → Add role assignment.
- Pick **one deployer** who runs `terraform apply` (the Key Vault *Secrets Officer* role is
  given to whoever runs Terraform, so switching people re-creates that assignment). The state
  lock prevents simultaneous applies anyway; everyone else works through PRs and `plan`.

## CI

`.github/workflows/ci.yml` on every PR and push to `main`: `terraform fmt -check`,
`terraform init -backend=false`, `terraform validate`, `tflint`, `gitleaks` (secret scan of the
whole history). `main` is protected: PR + passing checks required.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `403 ... This request is not authorized` on Storage / Key Vault | your current IP is not in `admin_ip_addresses` |
| `RequestDisallowedByPolicy` with a location | the Students subscription restricts regions: change `location` |
| Key Vault secret 403 right after creation | RBAC propagation: run `terraform apply` again |
| Container App revision fails with image pull error | image tag not pushed, or pushed from an ARM Mac without `--platform linux/amd64` |
| `MissingSubscriptionRegistration` | `az provider register --namespace Microsoft.App` (done by bootstrap) |
