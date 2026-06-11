# ── Wave 1: petclinic ────────────────────────────────────────────────────────
output "acr_login_server"        { value = azurerm_container_registry.acr.login_server }
output "oidc_issuer_url"         { value = azurerm_kubernetes_cluster.aks.oidc_issuer_url }
output "petclinic_wi_client_id"  { value = azurerm_user_assigned_identity.petclinic.client_id }
output "mysql_fqdn"              { value = azurerm_mysql_flexible_server.db.fqdn }
output "key_vault_name"          { value = azurerm_key_vault.kv.name }
output "firewall_public_ip"      { value = azurerm_public_ip.fw.ip_address }

# ── Wave 2: aks-store-demo (null when enable_wave2=false) ────────────────────
# try() returns null safely when the resource has count=0 and no instance exists.

output "storeapp_node_pool_name" {
  value = try(azurerm_kubernetes_cluster_node_pool.storeapp[0].name, null)
}

output "servicebus_namespace_fqdn" {
  value       = try("${azurerm_servicebus_namespace.store_demo[0].name}.servicebus.windows.net", null)
  description = "FQDN for AMQP connection string in helm-overrides/values-nonprod-aks.yaml"
}
output "servicebus_orders_queue" {
  value = try(azurerm_servicebus_queue.orders[0].name, null)
}

output "cosmosdb_endpoint" {
  # connection_strings removed in azurerm 4.x — use endpoint + primary_key separately.
  # Primary key is stored in Key Vault by cosmosdb.tf; pod reads it via CSI driver.
  value     = try(azurerm_cosmosdb_account.store_demo[0].endpoint, null)
  sensitive = false
}
output "cosmosdb_primary_key" {
  value     = try(azurerm_cosmosdb_account.store_demo[0].primary_key, null)
  sensitive = true
}
output "cosmosdb_account_name" {
  value = try(azurerm_cosmosdb_account.store_demo[0].name, null)
}

output "redis_hostname" {
  value       = try(azurerm_redis_cache.store_demo[0].hostname, null)
  description = "Private endpoint resolves this to 10.20.40.0/28 within the VNet"
}

output "order_service_wi_client_id" {
  value = try(azurerm_user_assigned_identity.order_service[0].client_id, null)
}
output "makeline_service_wi_client_id" {
  value = try(azurerm_user_assigned_identity.makeline_service[0].client_id, null)
}
output "ai_service_wi_client_id" {
  value = try(azurerm_user_assigned_identity.ai_service[0].client_id, null)
}