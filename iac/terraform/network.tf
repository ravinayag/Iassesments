resource "azurerm_resource_group" "rg" {
  name     = "${var.prefix}-${var.env}-rg"
  location = var.location
}

resource "azurerm_virtual_network" "vnet" {
  name                = "${var.prefix}-vnet"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  address_space       = [var.vnet_cidr]
}

resource "azurerm_subnet" "aks" {
  name                 = "snet-aks"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.aks_subnet_cidr]
}

resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet" # name is mandatory/literal
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.fw_subnet_cidr]
}

resource "azurerm_subnet" "mysql_pe" {
  name                 = "snet-mysql-pe"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.mysql_pe_cidr]
}

# Private endpoint subnet for aks-store-demo managed services (Wave 2).
# Gated by enable_wave2.
resource "azurerm_subnet" "store_demo_pe" {
  count                = var.enable_wave2 ? 1 : 0
  name                 = "snet-store-demo-pe"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.store_demo_pe_cidr]
}

# --- Azure Firewall = controlled egress (outbound_type=userDefinedRouting).
#     FQDN application rule realises the Module 5 allowlist at the network layer.
resource "azurerm_public_ip" "fw" {
  name                = "${var.prefix}-fw-pip"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_firewall" "fw" {
  name                = "${var.prefix}-fw"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku_name            = "AZFW_VNet"
  sku_tier            = "Standard"
  ip_configuration {
    name                 = "fw-ipcfg"
    subnet_id            = azurerm_subnet.firewall.id
    public_ip_address_id = azurerm_public_ip.fw.id
  }
}

# Wave 1 — petclinic egress rules (priority 200)
resource "azurerm_firewall_application_rule_collection" "egress" {
  name                = "petclinic-egress"
  azure_firewall_name = azurerm_firewall.fw.name
  resource_group_name = azurerm_resource_group.rg.name
  priority            = 200
  action              = "Allow"
  rule {
    name             = "partner-api"
    source_addresses = [var.aks_subnet_cidr]
    target_fqdns     = ["partner-api.aksmigrationlab.com"]
    protocol {
      type = "Https"
      port = 443
    }
  }
  rule {
    name             = "acr-and-mcr" # image pulls, AKS deps
    source_addresses = [var.aks_subnet_cidr]
    target_fqdns     = ["*.azurecr.io", "mcr.microsoft.com", "*.data.mcr.microsoft.com"]
    protocol {
      type = "Https"
      port = 443
    }
  }
}

# Wave 2 — aks-store-demo egress rules (priority 210). Gated by enable_wave2.
resource "azurerm_firewall_application_rule_collection" "store_demo_egress_https" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "store-demo-egress-https"
  azure_firewall_name = azurerm_firewall.fw.name
  resource_group_name = azurerm_resource_group.rg.name
  priority            = 210
  action              = "Allow"

  rule {
    name             = "azure-openai"                    # ai-service
    source_addresses = [var.aks_subnet_cidr]
    target_fqdns     = ["*.openai.azure.com", "*.cognitiveservices.azure.com"]
    protocol {
      type = "Https"
      port = 443
    }
  }

  rule {
    name             = "azure-monitor-otel"              # observability
    source_addresses = [var.aks_subnet_cidr]
    target_fqdns     = ["*.monitor.azure.com", "*.ods.opinsights.azure.com"]
    protocol {
      type = "Https"
      port = 443
    }
  }
}

# Network rule collection for AMQP (port 5671) — Azure Service Bus. Gated by enable_wave2.
resource "azurerm_firewall_network_rule_collection" "store_demo_amqp" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "store-demo-amqp"
  azure_firewall_name = azurerm_firewall.fw.name
  resource_group_name = azurerm_resource_group.rg.name
  priority            = 220
  action              = "Allow"

  rule {
    name                  = "service-bus-amqp"           # order-service + makeline-service
    source_addresses      = [var.aks_subnet_cidr]
    destination_addresses = ["ServiceBus"]               # AzureServiceBus service tag
    destination_ports     = ["5671"]
    protocols             = ["TCP"]
  }
}

resource "azurerm_route_table" "aks" {
  name                = "${var.prefix}-rt-aks"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  route {
    name                   = "to-firewall"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = azurerm_firewall.fw.ip_configuration[0].private_ip_address
  }
}

resource "azurerm_subnet_route_table_association" "aks" {
  subnet_id      = azurerm_subnet.aks.id
  route_table_id = azurerm_route_table.aks.id
}
