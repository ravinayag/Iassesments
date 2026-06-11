# Wave 2 — aks-store-demo production infrastructure (additive on top of Wave 1).
# Pre-requisite: Wave 1 applied and petclinic hypercare exit criteria met
# (see runbooks/hypercare_plan.md — P95 latency < 500ms, error rate < 0.1% for 48h).
#
# Adds: storeapp node pool, Azure Service Bus (Standard), Cosmos DB (MongoDB API,
# serverless), Azure Cache for Redis (Standard C1 — HA replica for prod),
# private endpoints, workload identities, firewall rules.
#
# Apply:
#   terraform apply -var-file="wave2.tfvars" -var="mysql_admin_password=<secret>"

enable_wave2 = true

prefix   = "aksmigrationlab"
env      = "prod"
location = "centralindia"

# Network — same values as Wave 1 (Terraform compares against existing state)
vnet_cidr          = "10.20.0.0/16"
aks_subnet_cidr    = "10.20.0.0/24"
fw_subnet_cidr     = "10.20.1.0/26"
mysql_pe_cidr      = "10.20.30.0/28"
store_demo_pe_cidr = "10.20.40.0/28"   # subnet created in this wave

pod_cidr       = "10.244.0.0/16"
service_cidr   = "10.96.0.0/16"
dns_service_ip = "10.96.0.10"

private_cluster  = true
mysql_admin_user = "pcadmin"

# Standard tier: replicated cache (HA) — required for production SLA
redis_sku = "Standard"
