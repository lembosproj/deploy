# ── The infrastructure ──
# Passed to the module as they are; its README describes each. The defaults are the small shape, which fits a
# subscription with 4 vCPUs in the region, such as a trial.

variable "name" {
  description = "The prefix of every Azure resource, and the resource group's name."
  type        = string
  default     = "lembos"
}

variable "location" {
  description = "The Azure region."
  type        = string
  default     = "swedencentral"
}

variable "zones" {
  description = "The availability zones. More than one doubles PostgreSQL's and Redis's cost (the module's README, Zones)."
  type        = list(string)
  default     = ["1"]
}

variable "aks" {
  description = "The module's aks settings."
  type        = any
  default = {
    sku_tier  = "Free"
    vm_size   = "Standard_D4s_v5"
    min_count = 1
    max_count = 1
  }
}

variable "postgresql" {
  description = "The module's postgresql settings. Burstable has no standby, so it suits one zone only."
  type        = any
  default = {
    sku_name        = "B_Standard_B1ms"
    max_connections = 150
  }
}

variable "redis" {
  description = "The module's redis settings."
  type        = any
  default = {
    sku_name = "Balanced_B0"
  }
}

# ── The install ──

variable "domain" {
  description = "The domain the platform is published under: portal.<domain>, identity.<domain>, temporal.<domain>."
  type        = string
}

variable "acme_email" {
  description = "Where Let's Encrypt writes about expiring certificates. Null registers without an address."
  type        = string
  default     = null
}

variable "mail" {
  description = <<-EOT
    The SMTP relay that sends invitations, password resets and notifications. url is smtp://host:587 (STARTTLS) or
    smtps://host:465. from_address is a sender the relay accepts, usually at a domain it has verified.
  EOT
  type = object({
    url          = string
    username     = string
    from_address = string
    from_name    = optional(string, "Lembos")
  })
}

variable "mail_password" {
  description = "The relay's password or key, for the Secret the chart reads. Put it in a .tfvars file only you read."
  type        = string
  sensitive   = true
}

variable "observability" {
  description = <<-EOT
    A small observability stack in the cluster, which the platform reports to: two OpenTelemetry collectors,
    Prometheus with the chart's alerts, Loki, Tempo, and Grafana with the chart's dashboards at grafana.<domain>. False
    installs none, for an install that sends its telemetry to a stack of its own through the chart's global.otel.
  EOT
  type        = bool
  default     = false
}

variable "values_file" {
  description = "Your own chart values, applied last. Start from values.example.yaml."
  type        = string
  default     = "values.yaml"
}

variable "chart" {
  description = <<-EOT
    Where the Lembos chart comes from. version is the published chart's, null for the newest; path is a local chart
    directory instead, such as a checkout's charts/lembos.
  EOT
  type = object({
    version = optional(string)
    path    = optional(string)
  })
  default = {}
}

variable "worker_roles" {
  description = <<-EOT
    Roles for the Worker's identity, which AzureAmbient credentials run as. scope is a resource ID; null is the
    subscription. Building the Azure sample needs Contributor and User Access Administrator on the subscription.
  EOT
  type = list(object({
    role  = string
    scope = optional(string)
  }))
  default = []
}

variable "cloudflare" {
  description = "The Cloudflare zone that holds the domain, to make *.<domain> point at the ingress. Null makes no record."
  type = object({
    zone = string
  })
  default = null
}

variable "cloudflare_api_token" {
  description = "A Cloudflare API token with Zone / DNS / Edit on that zone. Only read when cloudflare is set."
  type        = string
  default     = null
  sensitive   = true
}
