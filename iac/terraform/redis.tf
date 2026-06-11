# Azure Cache for Redis — aks-store-demo (Wave 2)
# Gated by enable_wave2 — all resources use count = var.enable_wave2 ? 1 : 0.
# TLS-only port 6380; access key stored in Key Vault via Secret Store CSI.

resource "azurerm_redis_cache" "store_demo" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-${var.env}-redis"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  capacity            = 1
  family              = "C"
  sku_name            = var.redis_sku
  non_ssl_port_enabled = false   # renamed from enable_non_ssl_port in azurerm 4.x
  minimum_tls_version = "1.2"
  redis_version       = "6"   # azurerm provider accepts "4" or "6" only

  public_network_access_enabled = false

  redis_configuration {
    maxmemory_policy = "allkeys-lru"
  }
}

# ── Private endpoint ──────────────────────────────────────────────────────────
resource "azurerm_private_dns_zone" "redis" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "privatelink.redis.cache.windows.net"
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "redis" {
  count                 = var.enable_wave2 ? 1 : 0
  name                  = "redis-dns-link"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.redis[0].name
  virtual_network_id    = azurerm_virtual_network.vnet.id
}

resource "azurerm_private_endpoint" "redis" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-redis-pe"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  subnet_id           = azurerm_subnet.store_demo_pe[0].id

  private_service_connection {
    name                           = "redis-psc"
    private_connection_resource_id = azurerm_redis_cache.store_demo[0].id
    subresource_names              = ["redisCache"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis-dns-zg"
    private_dns_zone_ids = [azurerm_private_dns_zone.redis[0].id]
  }
}

# ── Key Vault secret for Redis access key ─────────────────────────────────────
resource "azurerm_key_vault_secret" "redis_key" {
  count        = var.enable_wave2 ? 1 : 0
  name         = "redis-primary-key"
  value        = azurerm_redis_cache.store_demo[0].primary_access_key
  key_vault_id = azurerm_key_vault.kv.id
}
