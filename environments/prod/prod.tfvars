# Production environment. NO SECRETS IN THIS FILE.
environment = "prod"
location    = "switzerlandnorth"
owner       = "spinspot-team"
alert_email = "hourey-tiafi-wouya.samha-salwa-loua@student.junia.com"

# Public IPs of the teammates who run terraform (curl -4 ifconfig.me), no /32
admin_ip_addresses = ["176.165.57.161"]

# Step 1: false (no image in ACR yet). Step 2: true after pushing the image.
deploy_apps   = false
app_image_tag = "v1"
