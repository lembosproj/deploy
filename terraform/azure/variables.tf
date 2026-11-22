variable "name" {
  description = "Prefix of every resource's name. The globally unique names (PostgreSQL, Redis, storage) add a random suffix."
  type        = string
  default     = "lembos"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,14}$", var.name))
    error_message = "name is 2 to 15 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "location" {
  description = "The Azure region, for example swedencentral."
  type        = string
}

variable "resource_group_name" {
  description = "The resource group the module creates. Empty uses name."
  type        = string
  default     = null
}

variable "zones" {
  description = <<-EOT
    The availability zones to spread over. Three zones put the nodes in all three, make PostgreSQL zone-redundant
    and turn on Redis high availability. One zone, or none in a region without zones, is the small install: no
    standby anywhere. See the README for what each choice costs.
  EOT
  type        = list(string)
  default     = ["1", "2", "3"]

  validation {
    condition     = length(var.zones) == length(distinct(var.zones)) && alltrue([for zone in var.zones : contains(["1", "2", "3"], zone)])
    error_message = "zones lists distinct zones out of \"1\", \"2\" and \"3\"; an empty list means the region has none."
  }
}

variable "tags" {
  description = "Tags on every resource."
  type        = map(string)
  default     = {}
}

variable "network" {
  description = <<-EOT
    The virtual network and the ranges inside the cluster. The pod and service ranges must not overlap the network
    or anything it is peered with. pod_cidr is also the chart's global.forwardedHeaders.knownNetworks: the ingress
    controller's pods have addresses in it.
  EOT
  type = object({
    address_space            = optional(string, "10.40.0.0/16")
    nodes_subnet             = optional(string, "10.40.0.0/22")
    private_endpoints_subnet = optional(string, "10.40.4.0/27")
    pod_cidr                 = optional(string, "10.244.0.0/16")
    service_cidr             = optional(string, "10.41.0.0/16")
    dns_service_ip           = optional(string, "10.41.0.10")
  })
  default = {}
}

variable "aks" {
  description = <<-EOT
    The cluster. One node pool, autoscaled between min_count and max_count, across var.zones. Lembos and its
    Temporal need about 4 vCPUs and 8 GiB at rest; give the Worker room on top for the runs it executes at once.
    api_server_authorized_ip_ranges empty leaves the API server open to every address, behind its sign-in.
  EOT
  type = object({
    kubernetes_version              = optional(string)
    sku_tier                        = optional(string, "Standard")
    vm_size                         = optional(string, "Standard_D4s_v5")
    min_count                       = optional(number, 3)
    max_count                       = optional(number, 6)
    os_disk_size_gb                 = optional(number, 128)
    api_server_authorized_ip_ranges = optional(list(string), [])
  })
  default = {}

  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.aks.sku_tier)
    error_message = "aks.sku_tier is Free, Standard or Premium. Free has no uptime SLA."
  }

  validation {
    condition     = var.aks.min_count >= 1 && var.aks.max_count >= var.aks.min_count
    error_message = "aks.min_count is at least 1, and aks.max_count at least aks.min_count."
  }
}

variable "postgresql" {
  description = <<-EOT
    Azure Database for PostgreSQL Flexible Server, for Identity, the Orchestrator and Temporal. high_availability
    empty follows var.zones: on with more than one zone. It needs the General Purpose or Memory Optimized tier
    (GP_…, MO_…); Burstable (B_…) has none. max_connections covers Temporal's pools on top of the services' own: an
    idle install holds about 60.
  EOT
  type = object({
    sku_name              = optional(string, "GP_Standard_D2ds_v5")
    version               = optional(string, "17")
    storage_mb            = optional(number, 32768)
    backup_retention_days = optional(number, 14)
    max_connections       = optional(number, 300)
    high_availability     = optional(bool)
    administrator_login   = optional(string, "lembosadmin")
    # Identity's and the Orchestrator's, made here: they wait for their own database before migrating, so they do
    # not create it. Temporal's simple server creates its two itself.
    databases = optional(object({
      identity     = optional(string, "identity")
      orchestrator = optional(string, "orchestrator")
    }), {})
  })
  default = {}

  validation {
    condition     = var.postgresql.backup_retention_days >= 7 && var.postgresql.backup_retention_days <= 35
    error_message = "postgresql.backup_retention_days is between 7 and 35."
  }
}

variable "redis" {
  description = <<-EOT
    Azure Managed Redis, for the Portal's sessions and its Data Protection key ring. high_availability empty
    follows var.zones: on with more than one zone, and Azure then places the replica in another zone itself.
  EOT
  type = object({
    sku_name          = optional(string, "Balanced_B1")
    high_availability = optional(bool)
  })
  default = {}
}

variable "storage" {
  description = <<-EOT
    The storage account's containers beside orchestrator, which the module always makes for the Orchestrator. backups
    is for the database dumps the backup runbook takes; tfstate is a Terraform state container the Worker can use
    through its own identity. Zone-redundant with more than one zone.
  EOT
  type = object({
    containers = optional(list(string), ["backups", "tfstate"])
  })
  default = {}

  validation {
    condition     = !contains(var.storage.containers, "orchestrator")
    error_message = "storage.containers must not name orchestrator: the module makes that container for the Orchestrator."
  }
}

variable "kubernetes" {
  description = <<-EOT
    Where the chart will be installed. The Worker's federated credential names its ServiceAccount, which the chart
    calls <release_name>-worker, and the outputs name the Secrets to create in namespace.
  EOT
  type = object({
    namespace    = optional(string, "lembos")
    release_name = optional(string, "lembos")
  })
  default = {}
}
