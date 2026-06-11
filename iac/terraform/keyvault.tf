resource "azurerm_key_vault" "kv" {
  name                      = "${var.prefix}-kv"
  location                  = azurerm_resource_group.rg.location
  resource_group_name       = azurerm_resource_group.rg.name
  tenant_id                 = data.azurerm_client_config.current.tenant_id
  sku_name                  = "standard"
  rbac_authorization_enabled = true  # RBAC, not access policies
  purge_protection_enabled  = true
}

# App's workload identity may READ secrets.
resource "azurerm_role_assignment" "petclinic_kv_read" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.petclinic.principal_id
}

# Terraform principal needs to WRITE the secret (RBAC mode).
resource "azurerm_role_assignment" "tf_kv_write" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_secret" "db_password" {
  name         = "petclinic-db-password"
  value        = var.mysql_admin_password
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.tf_kv_write]
}
