# Production environment. NO SECRETS IN THIS FILE.
# TODO: set owner (team name) and alert_email (a real team mailbox).
# Change location if your Students subscription blocks this region.
environment = "prod"
location    = "francecentral"
owner       = "team-xx"
alert_email = "team@example.com"

# Public IPs of the teammates who run `terraform apply` (https://ifconfig.me), no /32
admin_ip_addresses = [
  # "81.250.12.34",
]

# Step 1: false (no image in ACR yet). Step 2: true after pushing the image.
deploy_apps   = false
app_image_tag = "v1"
