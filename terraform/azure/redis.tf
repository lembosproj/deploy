resource "azurerm_managed_redis" "this" {
  name                      = "${var.name}-redis-${random_string.suffix.result}"
  location                  = azurerm_resource_group.this.location
  resource_group_name       = azurerm_resource_group.this.name
  sku_name                  = var.redis.sku_name
  high_availability_enabled = local.redis_high_availability
  public_network_access     = "Disabled"
  tags                      = var.tags

  default_database {
    # One endpoint for the whole database: the Portal's client speaks no cluster protocol.
    clustering_policy = "EnterpriseCluster"
    # The Data Protection key ring is not a cache entry: evicting it signs everyone out of the Portal.
    eviction_policy                    = "NoEviction"
    client_protocol                    = "Encrypted"
    access_keys_authentication_enabled = true
  }
}

resource "azurerm_private_endpoint" "redis" {
  name                = "${var.name}-redis"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = var.tags

  private_service_connection {
    name                           = "${var.name}-redis"
    private_connection_resource_id = azurerm_managed_redis.this.id
    subresource_names              = ["redisEnterprise"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis"
    private_dns_zone_ids = [azurerm_private_dns_zone.this["redis"].id]
  }
}
