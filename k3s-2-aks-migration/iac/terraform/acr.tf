resource "azurerm_container_registry" "acr" {
  name                = "aksmigrationlab" # globally unique, alphanumeric
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  sku                 = "Premium" # Premium = private endpoints + geo-replication
  admin_enabled       = false     # no admin creds; use identity
}

# Attach ACR to the kubelet identity -> pods pull with NO stored credentials.
resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
}
