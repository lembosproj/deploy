locals {
  resource_group_name = coalesce(var.resource_group_name, var.name)

  # Azure takes no zones as null, not as an empty list.
  zones = length(var.zones) > 0 ? var.zones : null

  # More than one zone is what makes a standby worth having: in one zone it shares the failure it guards against.
  multi_zone = length(var.zones) > 1

  postgresql_high_availability = coalesce(var.postgresql.high_availability, local.multi_zone)
  redis_high_availability      = coalesce(var.redis.high_availability, local.multi_zone)

  # The chart's names: <release>-<component> is each service's ServiceAccount, and the two Secrets are the ones
  # the outputs' chart values point existingSecret at.
  service_accounts = {
    orchestrator = "${var.kubernetes.release_name}-orchestrator"
    worker       = "${var.kubernetes.release_name}-worker"
  }
  postgresql_secret = "${var.kubernetes.release_name}-postgresql-external"
  redis_secret      = "${var.kubernetes.release_name}-redis-external"

  # The Orchestrator's own container, for transcripts and kept state. Kept apart from storage.containers: the chart's
  # values name it, so it cannot be left out.
  orchestrator_container = "orchestrator"

  # Azure Managed Redis with EnterpriseCluster answers on one endpoint, on this port.
  redis_port = 10000
}

resource "azurerm_resource_group" "this" {
  name     = local.resource_group_name
  location = var.location
  tags     = var.tags
}

# PostgreSQL, Redis and storage account names are global across Azure.
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}
