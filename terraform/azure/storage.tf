# Entra sign-in only, no account keys: nothing here hands out a key that outlives the person or pod using it. The
# provider that applies this module therefore needs storage_use_azuread = true (see the README).
resource "azurerm_storage_account" "this" {
  name                            = substr("${replace(var.name, "-", "")}${random_string.suffix.result}", 0, 24)
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  account_kind                    = "StorageV2"
  account_tier                    = "Standard"
  account_replication_type        = local.multi_zone ? "ZRS" : "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  public_network_access           = "Disabled"
  tags                            = var.tags

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 14
    }

    container_delete_retention_policy {
      days = 14
    }
  }
}

resource "azurerm_storage_container" "this" {
  for_each              = toset(var.storage.containers)
  name                  = each.value
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "worker_tfstate" {
  count                = contains(var.storage.containers, "tfstate") ? 1 : 0
  scope                = azurerm_storage_container.this["tfstate"].id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.service["worker"].principal_id
  principal_type       = "ServicePrincipal"
}

# The Orchestrator writes transcripts and kept state here itself, encrypted under its own key ring, so the role on
# the container is not read access to what they hold.
resource "azurerm_storage_container" "orchestrator" {
  name                  = local.orchestrator_container
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "orchestrator_container" {
  scope                = azurerm_storage_container.orchestrator.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.service["orchestrator"].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_private_endpoint" "blob" {
  name                = "${var.name}-blob"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = var.tags

  private_service_connection {
    name                           = "${var.name}-blob"
    private_connection_resource_id = azurerm_storage_account.this.id
    subresource_names              = ["blob"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "blob"
    private_dns_zone_ids = [azurerm_private_dns_zone.this["blob"].id]
  }
}
