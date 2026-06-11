resource "azurerm_mysql_flexible_server" "db" {
  name                   = "petclinic-mysql"
  resource_group_name    = azurerm_resource_group.rg.name
  location               = azurerm_resource_group.rg.location
  administrator_login    = var.mysql_admin_user
  administrator_password = var.mysql_admin_password
  sku_name               = "GP_Standard_D2ds_v4"
  version                = "8.0.21"
  # NOTE: public_network_access_enabled is COMPUTED on this resource — the
  # provider decides it; you cannot set it. Private reachability comes from the
  # azurerm_private_endpoint below. To actually disable public access, manage it
  # post-create (az CLI / azapi) or accept the PE-only network path in practice.
  storage { size_gb = 32 }
}

resource "azurerm_mysql_flexible_database" "petclinic" {
  name                = "petclinic"
  resource_group_name = azurerm_resource_group.rg.name
  server_name         = azurerm_mysql_flexible_server.db.name
  charset             = "utf8mb4"
  collation           = "utf8mb4_unicode_ci"
}

# Private DNS zone so the privatelink FQDN resolves to the PE private IP.
resource "azurerm_private_dns_zone" "mysql" {
  name                = "privatelink.mysql.database.azure.com"
  resource_group_name = azurerm_resource_group.rg.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "mysql" {
  name                  = "mysql-dns-link"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.mysql.name
  virtual_network_id    = azurerm_virtual_network.vnet.id
}

resource "azurerm_private_endpoint" "mysql" {
  name                = "petclinic-mysql-pe"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  subnet_id           = azurerm_subnet.mysql_pe.id

  private_service_connection {
    name                           = "mysql-psc"
    private_connection_resource_id = azurerm_mysql_flexible_server.db.id
    subresource_names              = ["mysqlServer"]
    is_manual_connection           = false
  }
  private_dns_zone_group {
    name                 = "mysql-dns-zg"
    private_dns_zone_ids = [azurerm_private_dns_zone.mysql.id]
  }
}
