# The smallest shape that runs Lembos: one node, Burstable PostgreSQL and the smallest Redis, no standby. It fits a
# subscription with 4 vCPUs in the region, such as a trial. Three zones here spread only PostgreSQL and Redis:
# PostgreSQL then needs a General Purpose sku_name, and one node still sits in one zone.

terraform {
  required_version = ">= 1.7"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.14, < 6.0"
    }
  }
}

variable "location" {
  type    = string
  default = "swedencentral"
}

variable "zones" {
  type    = list(string)
  default = ["1"]
}

variable "postgresql_sku_name" {
  type    = string
  default = "B_Standard_B1ms"
}

# The subscription comes from ARM_SUBSCRIPTION_ID, and the sign-in from az login or the ARM_ variables.
provider "azurerm" {
  features {}
  # The storage account takes no account keys.
  storage_use_azuread = true
}

module "lembos" {
  source = "../.."

  name     = "lembos"
  location = var.location
  zones    = var.zones

  aks = {
    sku_tier  = "Free"
    vm_size   = "Standard_D4s_v5"
    min_count = 1
    max_count = 1
  }

  postgresql = {
    sku_name        = var.postgresql_sku_name
    max_connections = 150
  }

  redis = {
    sku_name = "Balanced_B0"
  }
}

output "resource_group_name" { value = module.lembos.resource_group_name }
output "cluster_name" { value = module.lembos.cluster_name }
output "ingress_ip" { value = module.lembos.ingress_ip }
output "outbound_ip" { value = module.lembos.outbound_ip }
output "secret_names" { value = module.lembos.secret_names }
output "worker_identity" { value = module.lembos.worker_identity }
output "orchestrator_identity" { value = module.lembos.orchestrator_identity }
output "chart_values" { value = module.lembos.chart_values }
output "traefik_values" { value = module.lembos.traefik_values }

output "postgresql_password" {
  value     = module.lembos.postgresql_password
  sensitive = true
}

output "redis_password" {
  value     = module.lembos.redis_password
  sensitive = true
}
