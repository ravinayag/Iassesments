# Azure Cosmos DB for MongoDB API — aks-store-demo (Wave 2)
# Gated by enable_wave2 — all resources use count = var.enable_wave2 ? 1 : 0.
# Replaces in-cluster MongoDB. Wire-protocol compatible; only connection string changes.

resource "azurerm_cosmosdb_account" "store_demo" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-${var.env}-cosmos"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  offer_type          = "Standard"
  kind                = "MongoDB"

  capabilities { name = "EnableServerless" }
  capabilities { name = "MongoDBv3.4" }

  public_network_access_enabled = false
  minimal_tls_version           = "Tls12"

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = azurerm_resource_group.rg.location
    failover_priority = 0
  }
}

resource "azurerm_cosmosdb_mongo_database" "orderdb" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "orderdb"
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.store_demo[0].name
}

resource "azurerm_cosmosdb_mongo_collection" "orders" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "orders"
  resource_group_name = azurerm_resource_group.rg.name
  account_name        = azurerm_cosmosdb_account.store_demo[0].name
  database_name       = azurerm_cosmosdb_mongo_database.orderdb[0].name

  index {
    keys   = ["_id"]
    unique = true
  }
}

# ── Private endpoint ──────────────────────────────────────────────────────────
resource "azurerm_private_dns_zone" "cosmos" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "privatelink.mongo.cosmos.azure.com"
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "cosmos" {
  count                 = var.enable_wave2 ? 1 : 0
  name                  = "cosmos-dns-link"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.cosmos[0].name
  virtual_network_id    = azurerm_virtual_network.vnet.id
}

resource "azurerm_private_endpoint" "cosmos" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-cosmos-pe"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  subnet_id           = azurerm_subnet.store_demo_pe[0].id

  private_service_connection {
    name                           = "cosmos-psc"
    private_connection_resource_id = azurerm_cosmosdb_account.store_demo[0].id
    subresource_names              = ["MongoDB"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "cosmos-dns-zg"
    private_dns_zone_ids = [azurerm_private_dns_zone.cosmos[0].id]
  }
}
