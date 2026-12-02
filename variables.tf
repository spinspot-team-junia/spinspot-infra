variable "project" {
  description = "Short project name, lowercase letters only (used in resource names)."
  type        = string
  default     = "spinspot"

  validation {
    condition     = can(regex("^[a-z]{3,14}$", var.project))
    error_message = "project must be 3-14 lowercase letters."
  }
}

variable "environment" {
  description = "Environment name (prod, dev...)."
  type        = string
}

variable "location" {
  description = "Azure region. Check which regions your Azure for Students subscription allows."
  type        = string
  default     = "switzerlandnorth"
}

variable "owner" {
  description = "Value of the mandatory 'owner' tag (team name or email)."
  type        = string
}

variable "alert_email" {
  description = "Email that receives monitoring alerts."
  type        = string
}

variable "admin_ip_addresses" {
  description = "Public IPv4 addresses (no /32) of the people running Terraform. They are allowed through the Storage and Key Vault firewalls."
  type        = list(string)
  default     = []
}

# ---------- network ----------
variable "vnet_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "app_subnet_cidr" {
  description = "Subnet of the Container Apps environment (min /27, /23 recommended)."
  type        = string
  default     = "10.20.0.0/23"
}

variable "data_subnet_cidr" {
  description = "Subnet for the private endpoints (Storage, Key Vault)."
  type        = string
  default     = "10.20.2.0/27"
}

# ---------- compute ----------
variable "deploy_apps" {
  description = "false on the very first apply (no image in ACR yet), true once the image is pushed."
  type        = bool
  default     = false
}

variable "app_image_tag" {
  description = "Tag of the spinspot image in ACR."
  type        = string
  default     = "v1"
}

variable "min_replicas" {
  type    = number
  default = 1
}

variable "max_replicas" {
  type    = number
  default = 3
}

variable "report_cron" {
  description = "Schedule of the usage reporter job (UTC). Minute 5 of every hour."
  type        = string
  default     = "5 * * * *"
}
