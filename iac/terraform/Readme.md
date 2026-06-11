# #############################################################################
# Module 7 — AKS target IaC (Terraform, azurerm ~> 4.0)
# Split each FILE block into iac/terraform/<name>.tf
#
# Validate (no apply needed for the assessment):
#   terraform init -backend=false
#   terraform fmt -check
#   terraform validate
#   terraform plan -var-file=dev.tfvars        # if you have a subscription
#
# Provisions: VNet + subnets, Azure Firewall + UDR (outbound), AKS (Azure CNI
# powered by Cilium), system+user node pools, ACR (attached), Log Analytics,
# workload identity + federated credential, Key Vault + CSI, MySQL Flexible
# Server behind a Private Endpoint + private DNS zone.
# =======================================================

## Wave 1 
# Plan — shows only Wave 1 resources (storeapp pool, Service Bus, Cosmos, Redis = null/skipped)
terraform plan \
  -var-file="wave1.tfvars" \
  -var="mysql_admin_password=<secret>" \
  -out=wave1.tfplan

# Review the plan — Ensure Wave 2 resources not created
terraform show wave1.tfplan

# Apply Wave 1
terraform apply wave1.tfplan

# Verify Wave 1 outputs (Wave 2 outputs will be null — expected)
terraform output

# =======================================================

## Wave 2
# Incremental plan — ONLY the delta (Wave 2 additions)
terraform plan \
  -var-file="wave2.tfvars" \
  -var="mysql_admin_password=<secret>" \
  -out=wave2.tfplan

# Review — Wave 2 resources are added, Wave 1 resources show "no changes"
terraform show wave2.tfplan

# Apply Wave 2
terraform apply wave2.tfplan

# Verify all outputs including Wave 2
terraform output
terraform output servicebus_namespace_fqdn
terraform output cosmosdb_account_name
terraform output redis_hostname
# ========================================================

## Rollback / Destroy
# Remove Wave 2 only (flip flag back to false)
terraform apply \
  -var-file="wave1.tfvars" \
  -var="mysql_admin_password=<secret>"

# Full destroy (both waves)
terraform destroy \
  -var-file="wave2.tfvars" \
  -var="mysql_admin_password=<secret>"
