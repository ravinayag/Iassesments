variable "prefix"   { 
  type = string  
  default = "aksmigrationlab" 
}
variable "location" { 
  type = string  
  default = "centralindia" 
}
variable "env"      { 
  type = string  
  default = "prod" 
}

# Subnet sizing rationale in design notes (overlay => node subnet stays small).
variable "vnet_cidr"          { 
  type = string 
  default = "10.20.0.0/16" 
}
variable "aks_subnet_cidr"    { 
  type = string 
  default = "10.20.0.0/24" 
}   # nodes + ILB
variable "fw_subnet_cidr"     { 
  type = string 
  default = "10.20.1.0/26" 
}   # AzureFirewallSubnet min /26
variable "mysql_pe_cidr"      {
  type = string
  default = "10.20.30.0/28"
}  # matches NetworkPolicy CIDR (Module 5)
variable "store_demo_pe_cidr" {
  type = string
  default = "10.20.40.0/28"
}  # store-demo private endpoints (Cosmos DB, Redis) — matches CiliumNetworkPolicy CIDR

variable "pod_cidr"           { 
  type = string 
  default = "10.244.0.0/16" 
}  # overlay pods
variable "service_cidr"       { 
  type = string 
  default = "10.96.0.0/16" 
}
variable "dns_service_ip"     { 
  type = string 
  default = "10.96.0.10" 
}

variable "private_cluster"    { 
  type = bool   
  default = true 
}
variable "mysql_admin_user"   { 
  type = string 
  default = "pcadmin" 
}
variable "mysql_admin_password" {
  type      = string
  sensitive = true
  # supply via TF_VAR_mysql_admin_password / Key Vault, never in a committed tfvars
}
variable "admin_group_object_ids" {
  type    = list(string)
  default = []
} # AAD admin groups

# ── Wave 2: aks-store-demo variables ─────────────────────────────────────────
variable "redis_sku" {
  type        = string
  default     = "Basic"   # "Basic" for nonprod, "Standard" for prod (HA replica)
  description = "Azure Cache for Redis SKU. Basic = no HA. Standard = replicated."
  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.redis_sku)
    error_message = "redis_sku must be Basic, Standard, or Premium."
  }
}

variable "enable_wave2" {
  type        = bool
  default     = false
  description = <<-EOT
    Feature flag — set true to provision aks-store-demo managed services (Wave 2).
    Wave 2 resources: storeapp node pool, Azure Service Bus, Cosmos DB, Redis,
    workload identities, private endpoints, and firewall rules.
    Apply Wave 1 first (enable_wave2=false), validate hypercare exit criteria,
    then re-apply with enable_wave2=true to bring up Wave 2.
  EOT
}