# Azure Service Bus — aks-store-demo (Wave 2)
# Gated by enable_wave2 — all resources use count = var.enable_wave2 ? 1 : 0.
# Replaces in-cluster RabbitMQ. AMQP 1.0 over TLS (port 5671) is wire-compatible
# with the existing order-service and makeline-service clients.

resource "azurerm_servicebus_namespace" "store_demo" {
  count               = var.enable_wave2 ? 1 : 0
  name                = "${var.prefix}-${var.env}-sb"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "Standard"
  minimum_tls_version = "1.2"
  local_auth_enabled  = false   # Managed Identity / RBAC only
}

resource "azurerm_servicebus_queue" "orders" {
  count        = var.enable_wave2 ? 1 : 0
  name         = "orders"
  namespace_id = azurerm_servicebus_namespace.store_demo[0].id

  dead_lettering_on_message_expiration = true
  max_delivery_count                   = 5
  default_message_ttl                  = "PT24H"   # renamed from message_ttl in azurerm 4.x
  lock_duration                        = "PT1M"
}

# order-service: Azure Service Bus Data Sender
resource "azurerm_role_assignment" "order_service_sb_sender" {
  count                = var.enable_wave2 ? 1 : 0
  scope                = azurerm_servicebus_namespace.store_demo[0].id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = azurerm_user_assigned_identity.order_service[0].principal_id
}

# makeline-service: Azure Service Bus Data Receiver
resource "azurerm_role_assignment" "makeline_service_sb_receiver" {
  count                = var.enable_wave2 ? 1 : 0
  scope                = azurerm_servicebus_namespace.store_demo[0].id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = azurerm_user_assigned_identity.makeline_service[0].principal_id
}
