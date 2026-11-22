resource "azurerm_virtual_network" "this" {
  name                = "${var.name}-vnet"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.network.address_space]
  tags                = var.tags
}

# Pods take their addresses from network.pod_cidr (Azure CNI overlay), so this subnet holds only the nodes. Their
# way out is the cluster's load balancer and its fixed outbound address, not Azure's default outbound access.
resource "azurerm_subnet" "nodes" {
  name                            = "nodes"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [var.network.nodes_subnet]
  default_outbound_access_enabled = false
}

# PostgreSQL, Redis and the storage account have public access turned off and are reached here only.
resource "azurerm_subnet" "private_endpoints" {
  name                              = "private-endpoints"
  resource_group_name               = azurerm_resource_group.this.name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [var.network.private_endpoints_subnet]
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
}

# Only the cluster reaches the data services, and only on their ports. Pod traffic leaves a node with the node's
# address, but the pod range is admitted too so the rule does not depend on that.
resource "azurerm_network_security_group" "private_endpoints" {
  name                = "${var.name}-private-endpoints"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags

  security_rule {
    name                       = "cluster-to-data-services"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefixes    = [var.network.nodes_subnet, var.network.pod_cidr]
    source_port_range          = "*"
    destination_address_prefix = var.network.private_endpoints_subnet
    destination_port_ranges    = ["5432", tostring(local.redis_port), "443"]
  }

  # Azure's default rules admit the whole virtual network and everything peered with it.
  security_rule {
    name                       = "deny-rest-of-network"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.private_endpoints.id
}

# The names the services connect to stay the public ones, so certificates verify (sslMode VerifyFull); these zones
# answer them with the private endpoints' addresses inside the network.
locals {
  private_dns_zones = {
    postgresql = "privatelink.postgres.database.azure.com"
    redis      = "privatelink.redis.azure.net"
    blob       = "privatelink.blob.core.windows.net"
  }
}

resource "azurerm_private_dns_zone" "this" {
  for_each            = local.private_dns_zones
  name                = each.value
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each            = local.private_dns_zones
  name                = "${var.name}-${each.key}"
  private_dns_zone_id = azurerm_private_dns_zone.this[each.key].id
  virtual_network_id  = azurerm_virtual_network.this.id
  tags                = var.tags
}

# Both addresses outlive the cluster: DNS records and other parties' allow-lists name them, so recreating the
# cluster or reinstalling the ingress controller must not change them.

# The ingress controller's load balancer address: the domain's A records. See the traefik_values output.
resource "azurerm_public_ip" "ingress" {
  name                = "${var.name}-ingress"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = local.zones
  tags                = var.tags
}

# Where every call out of the cluster comes from: what a target's firewall or a registry's allow-list admits.
resource "azurerm_public_ip" "outbound" {
  name                = "${var.name}-outbound"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = local.zones
  tags                = var.tags
}
