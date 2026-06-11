resource "azurerm_kubernetes_cluster" "aks" {
  name                = "${var.prefix}-${var.env}-aks"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  dns_prefix          = "${var.prefix}${var.env}"

  private_cluster_enabled = var.private_cluster
  oidc_issuer_enabled       = true   # required for workload identity
  workload_identity_enabled = true
  azure_policy_enabled      = true

  identity { type = "SystemAssigned" }

  # System node pool (control-plane add-ons only).
  default_node_pool {
    name                        = "system"
    vm_size                     = "Standard_D2s_v5"
    auto_scaling_enabled        = true
    min_count                   = 1
    max_count                   = 3
    vnet_subnet_id              = azurerm_subnet.aks.id
    only_critical_addons_enabled = true # taints CriticalAddonsOnly=true:NoSchedule
    orchestrator_version        = null
  }

  # Azure CNI powered by Cilium (dataplane + policy = cilium), overlay mode.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    #network_dataplane   = "cilium"
    network_data_plane = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    outbound_type       = "userDefinedRouting" # egress via Azure Firewall
    pod_cidr            = var.pod_cidr
    service_cidr        = var.service_cidr
    dns_service_ip      = var.dns_service_ip
  }

  azure_active_directory_role_based_access_control {
    azure_rbac_enabled     = true
    admin_group_object_ids = var.admin_group_object_ids
  }

  oms_agent {
    log_analytics_workspace_id = azurerm_log_analytics_workspace.law.id
  }

  key_vault_secrets_provider {
    secret_rotation_enabled = true # Secret Store CSI driver add-on
  }

  depends_on = [azurerm_subnet_route_table_association.aks] # UDR before cluster
}

# User node pool — petclinic (Wave 1).
resource "azurerm_kubernetes_cluster_node_pool" "user" {
  name                  = "user"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id
  vm_size               = "Standard_D4s_v5"
  mode                  = "User"
  auto_scaling_enabled  = true
  min_count             = 2
  max_count             = 6
  vnet_subnet_id        = azurerm_subnet.aks.id

  node_labels = {
    "workload" = "petclinic"
  }

  # Taint ensures only petclinic pods (with matching toleration) land here.
  # Toleration is set in helm/petclinic values-nonprod-aks.yaml and values-prod-aks.yaml.
  node_taints = ["workload=petclinic:NoSchedule"]
}

# User node pool — aks-store-demo (Wave 2 secondary workload).
# Gated by enable_wave2 — not created until Wave 2 is ready to deploy.
# Separate pool provides blast-radius isolation: a misbehaving store-demo pod
# cannot consume resources from the petclinic pool and vice versa.
resource "azurerm_kubernetes_cluster_node_pool" "storeapp" {
  count                 = var.enable_wave2 ? 1 : 0
  name                  = "storeapp"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id
  vm_size               = "Standard_D4s_v5"
  mode                  = "User"
  auto_scaling_enabled  = true
  min_count             = 2
  max_count             = 8
  vnet_subnet_id        = azurerm_subnet.aks.id

  node_labels = {
    "workload" = "store-demo"
  }

  node_taints = ["workload=store-demo:NoSchedule"]
}
