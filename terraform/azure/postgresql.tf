resource "random_password" "postgresql" {
  length  = 32
  special = false
}

resource "azurerm_postgresql_flexible_server" "this" {
  name                          = "${var.name}-pg-${random_string.suffix.result}"
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  version                       = var.postgresql.version
  sku_name                      = var.postgresql.sku_name
  storage_mb                    = var.postgresql.storage_mb
  auto_grow_enabled             = true
  backup_retention_days         = var.postgresql.backup_retention_days
  administrator_login           = var.postgresql.administrator_login
  administrator_password        = random_password.postgresql.result
  public_network_access_enabled = false
  zone                          = local.zones == null ? null : local.zones[0]
  tags                          = var.tags

  dynamic "high_availability" {
    for_each = local.postgresql_high_availability ? [1] : []
    content {
      mode                      = local.multi_zone ? "ZoneRedundant" : "SameZone"
      standby_availability_zone = local.multi_zone ? local.zones[1] : null
    }
  }

  lifecycle {
    # A failover swaps the primary and the standby, and with them the zones Azure reports.
    ignore_changes = [zone, high_availability[0].standby_availability_zone]

    precondition {
      condition     = !local.postgresql_high_availability || !startswith(var.postgresql.sku_name, "B_")
      error_message = "PostgreSQL high availability needs the General Purpose or Memory Optimized tier; ${var.postgresql.sku_name} is Burstable. Choose a GP_ or MO_ sku_name, or set postgresql.high_availability to false."
    }
  }
}

# Azure runs one operation at a time on a flexible server and answers ServerIsBusy to the next one. So everything
# that changes the server waits for the change before it: the settings, then the databases, then the private
# endpoint. A destroy goes the other way round; deleting a setting resets it, which can restart the server.

# Temporal's schema uses btree_gin, which Azure allows only once it is on this list.
resource "azurerm_postgresql_flexible_server_configuration" "extensions" {
  name      = "azure.extensions"
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = "BTREE_GIN"
}

resource "azurerm_postgresql_flexible_server_configuration" "max_connections" {
  name      = "max_connections"
  server_id = azurerm_postgresql_flexible_server.this.id
  value     = tostring(var.postgresql.max_connections)

  depends_on = [azurerm_postgresql_flexible_server_configuration.extensions]
}

# One database per service (ADR002), under the names chart_values gives the chart.
resource "azurerm_postgresql_flexible_server_database" "service" {
  for_each  = var.postgresql.databases
  name      = each.value
  server_id = azurerm_postgresql_flexible_server.this.id
  charset   = "UTF8"
  collation = "en_US.utf8"

  depends_on = [azurerm_postgresql_flexible_server_configuration.max_connections]
}

resource "azurerm_private_endpoint" "postgresql" {
  name                = "${var.name}-pg"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = var.tags

  private_service_connection {
    name                           = "${var.name}-pg"
    private_connection_resource_id = azurerm_postgresql_flexible_server.this.id
    subresource_names              = ["postgresqlServer"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "postgresql"
    private_dns_zone_ids = [azurerm_private_dns_zone.this["postgresql"].id]
  }

  depends_on = [azurerm_postgresql_flexible_server_database.service]
}
