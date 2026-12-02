terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.20"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }

  # Remote state in Azure Storage. Locking is automatic (blob lease).
  # Values are in environments/<env>/backend.hcl:
  #   terraform init -backend-config=environments/prod/backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }
  # subscription_id comes from the ARM_SUBSCRIPTION_ID environment variable
  # (or `az account set`), so nothing account-specific is committed.
}
