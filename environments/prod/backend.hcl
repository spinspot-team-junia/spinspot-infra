# Remote state created by bootstrap/bootstrap-state.sh (not secret: names only).
resource_group_name  = "rg-spinspot-tfstate"
storage_account_name = "sttfstateCHANGEME" # TODO: printed by the bootstrap script
container_name       = "tfstate"
key                  = "prod.terraform.tfstate"
use_azuread_auth     = true # Entra ID auth instead of an access key
