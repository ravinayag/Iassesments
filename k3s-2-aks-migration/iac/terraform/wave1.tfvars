# Wave 1 — petclinic production infrastructure.
# Provisions: AKS cluster + petclinic node pool, ACR, Key Vault,
# MySQL Flexible Server (private endpoint), Azure Firewall,
# petclinic workload identity, Log Analytics workspace.
# Wave 2 resources are NOT created (enable_wave2=false).
#
# Apply:
#   terraform apply -var-file="wave1.tfvars" -var="mysql_admin_password=<secret>"

enable_wave2 = false

prefix   = "aksmigrationlab"
env      = "prod"
location = "centralindia"

# Network (matches README §2 fixture and CiliumNetworkPolicy CIDRs)
vnet_cidr          = "10.20.0.0/16"
aks_subnet_cidr    = "10.20.0.0/24"
fw_subnet_cidr     = "10.20.1.0/26"
mysql_pe_cidr      = "10.20.30.0/28"
store_demo_pe_cidr = "10.20.40.0/28"   # pre-allocated; subnet not created until Wave 2

pod_cidr       = "10.244.0.0/16"
service_cidr   = "10.96.0.0/16"
dns_service_ip = "10.96.0.10"

private_cluster = true
mysql_admin_user = "pcadmin"
# mysql_admin_password — supply via:
#   export TF_VAR_mysql_admin_password="<secret>"
#   or -var="mysql_admin_password=<secret>" at apply time
#   Never commit this value to source control.

redis_sku = "Basic"   # unused in Wave 1; required to satisfy variable validation
