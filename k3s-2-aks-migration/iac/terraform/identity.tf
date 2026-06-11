# ── Wave 1: petclinic workload identity ──────────────────────────────────────
resource "azurerm_user_assigned_identity" "petclinic" {
  name                = "${var.prefix}-petclinic-wi"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_federated_identity_credential" "petclinic" {
  name                = "petclinic-fed"
  resource_group_name = azurerm_resource_group.rg.name
  parent_id           = azurerm_user_assigned_identity.petclinic.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject             = "system:serviceaccount:petclinic:petclinic"
}

# ── Wave 2: aks-store-demo workload identities (gated by enable_wave2) ────────

resource "azurerm_user_assigned_identity" "order_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-order-service-wi"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_federated_identity_credential" "order_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "order-service-fed"
  resource_group_name = azurerm_resource_group.rg.name
  parent_id           = azurerm_user_assigned_identity.order_service[0].id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject             = "system:serviceaccount:aks-store-demo:order-service"
}

resource "azurerm_user_assigned_identity" "makeline_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-makeline-service-wi"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_federated_identity_credential" "makeline_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "makeline-service-fed"
  resource_group_name = azurerm_resource_group.rg.name
  parent_id           = azurerm_user_assigned_identity.makeline_service[0].id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject             = "system:serviceaccount:aks-store-demo:makeline-service"
}

resource "azurerm_user_assigned_identity" "ai_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-ai-service-wi"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_federated_identity_credential" "ai_service" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "ai-service-fed"
  resource_group_name = azurerm_resource_group.rg.name
  parent_id           = azurerm_user_assigned_identity.ai_service[0].id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject             = "system:serviceaccount:aks-store-demo:ai-service"
}

# Role assignments co-located with their resource files:
#   Service Bus roles → servicebus.tf
#   Cosmos DB         → cosmosdb.tf
#   Key Vault roles   → keyvault.tf (existing petclinic pattern)
