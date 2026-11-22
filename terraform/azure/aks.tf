# The cluster's own identity, made before the cluster so its role is in place when the cluster first needs it:
# the nodes join a subnet of this network, and the load balancer takes the two public addresses in this group.
resource "azurerm_user_assigned_identity" "cluster" {
  name                = "${var.name}-aks"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_role_assignment" "cluster_network" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.cluster.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_kubernetes_cluster" "this" {
  name                = "${var.name}-aks"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  dns_prefix          = var.name
  kubernetes_version  = var.aks.kubernetes_version
  sku_tier            = var.aks.sku_tier
  tags                = var.tags

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  # The Worker's AzureAmbient credential: a ServiceAccount token exchanged for the worker identity's.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  default_node_pool {
    name                        = "system"
    vm_size                     = var.aks.vm_size
    auto_scaling_enabled        = true
    min_count                   = var.aks.min_count
    max_count                   = var.aks.max_count
    zones                       = local.zones
    vnet_subnet_id              = azurerm_subnet.nodes.id
    os_disk_size_gb             = var.aks.os_disk_size_gb
    temporary_name_for_rotation = "rotation"

    upgrade_settings {
      max_surge = "33%"
      # Longer than the Worker's termination grace (330 s), so an upgrade drains a node without cutting a run.
      drain_timeout_in_minutes = 30
    }
  }

  node_provisioning_profile {
    mode = "Manual"
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cluster.id]
  }

  # Azure CNI powered by Cilium, in overlay mode. The chart's NetworkPolicies need an enforcing data plane, and
  # Cilium is the one AKS develops. AKS 1.37 and later also turn LocalDNS on, which the chart_values output admits.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    pod_cidr            = var.network.pod_cidr
    service_cidr        = var.network.service_cidr
    dns_service_ip      = var.network.dns_service_ip
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"

    load_balancer_profile {
      outbound_ip_address_ids = [azurerm_public_ip.outbound.id]
    }
  }

  dynamic "api_server_access_profile" {
    for_each = length(var.aks.api_server_authorized_ip_ranges) > 0 ? [1] : []
    content {
      authorized_ip_ranges = var.aks.api_server_authorized_ip_ranges
    }
  }

  lifecycle {
    # The autoscaler owns the node count.
    ignore_changes = [default_node_pool[0].node_count]
  }

  depends_on = [azurerm_role_assignment.cluster_network]
}

# ── The services' identities ──
#
# Each one's ServiceAccount token, exchanged through the cluster's OIDC issuer. The Orchestrator's keeps transcripts
# and kept state in the orchestrator container. The Worker's is what AzureAmbient credentials run as: it holds no role
# beyond the tfstate container, so grant it the scopes its targets need.

resource "azurerm_user_assigned_identity" "service" {
  for_each            = local.service_accounts
  name                = "${var.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "service" {
  for_each                  = local.service_accounts
  name                      = "${var.name}-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.service[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.kubernetes.namespace}:${each.value}"
}

# The Orchestrator signs in as the Worker's identity too, when an AzureAmbient credential names it: an AKS cluster's
# token exchange happens in the Orchestrator, and the cluster grants access to whoever built it, which is the Worker.
resource "azurerm_federated_identity_credential" "worker_for_orchestrator" {
  name                      = "${var.name}-worker-for-orchestrator"
  user_assigned_identity_id = azurerm_user_assigned_identity.service["worker"].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.kubernetes.namespace}:${local.service_accounts.orchestrator}"
}
