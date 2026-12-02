#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# ONE-TIME manual bootstrap (allowed by the brief, documented in the report).
# Creates the storage account that holds the Terraform remote state.
# Run it ONCE, from the account that owns the Azure for Students subscription.
#
#   az login
#   az account set --subscription "<subscription id>"
#   ./bootstrap/bootstrap-state.sh "team-xx" "teammate1@junia.com teammate2@junia.com"
# ---------------------------------------------------------------------------
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash on Windows: keep /subscriptions/... paths intact

OWNER="${1:?usage: $0 <owner-tag> [\"teammate emails\"]}"
TEAMMATES="${2:-}"
LOCATION="${LOCATION:-switzerlandnorth}"
RG="rg-spinspot-tfstate"
SA="sttfstate$(openssl rand -hex 3)"   # must be globally unique
CONTAINER="tfstate"
TAGS="owner=$OWNER project=spinspot environment=shared managed_by=bootstrap"

echo ">> Registering resource providers used by the project (idempotent)"
for ns in Microsoft.App Microsoft.ContainerRegistry Microsoft.OperationalInsights \
          Microsoft.Insights Microsoft.KeyVault Microsoft.Storage Microsoft.Network \
          Microsoft.ManagedIdentity Microsoft.PolicyInsights; do
  az provider register --namespace "$ns" --output none
done

echo ">> Resource group $RG"
az group create -n "$RG" -l "$LOCATION" --tags $TAGS --output none

echo ">> Storage account $SA (versioning on, no public blobs, TLS 1.2)"
az storage account create -n "$SA" -g "$RG" -l "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false --tags $TAGS --output none
az storage account blob-service-properties update -n "$SA" -g "$RG" \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 14 --output none

SA_ID=$(az storage account show -n "$SA" -g "$RG" --query id -o tsv)

grant() {  # $1 = user principal name or object id
  echo ">> Storage Blob Data Contributor on the state account for $1"
  az role assignment create --assignee "$1" --role "Storage Blob Data Contributor" \
    --scope "$SA_ID" --output none
}

grant "$(az ad signed-in-user show --query id -o tsv)"
for mate in $TEAMMATES; do grant "$mate"; done

echo ">> Waiting 30 s for RBAC propagation"; sleep 30
az storage container create -n "$CONTAINER" --account-name "$SA" --auth-mode login --output none

cat <<OUT

Done. Put this in environments/prod/backend.hcl:

  resource_group_name  = "$RG"
  storage_account_name = "$SA"
  container_name       = "$CONTAINER"
  key                  = "prod.terraform.tfstate"
  use_azuread_auth     = true
OUT
