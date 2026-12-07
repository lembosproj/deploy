# What a terraform.tfvars sets. terraform.tfvars.example names the ones without a default.

variable "name" {
  description = "The prefix of every AWS resource, and the EKS cluster's name."
  type        = string
  default     = "lembos"
}

variable "zones" {
  description = "How many availability zones: 2 is the small install, 3 adds a standby to PostgreSQL and Redis (the module's README, Zones)."
  type        = number
  default     = 2
}

variable "tags" {
  description = "Tags on every AWS resource, through the provider's default_tags."
  type        = map(string)
  default     = {}
}

variable "eks" {
  description = "The module's eks settings."
  type        = any
  default     = {}
}

variable "postgresql" {
  description = "The module's postgresql settings."
  type        = any
  default = {
    instance_class  = "db.t4g.micro"
    max_connections = 150
  }
}

variable "redis" {
  description = "The module's redis settings."
  type        = any
  default = {
    node_type = "cache.t4g.micro"
  }
}

variable "worker_policy_arns" {
  description = <<-EOT
    Managed policies for the Worker's role, which AwsAmbient credentials run as. Building the AWS sample in this
    account needs what its landing zone makes: arn:aws:iam::aws:policy/AdministratorAccess is the short answer.
  EOT
  type        = list(string)
  default     = []
}

variable "domain" {
  description = "The domain the platform is published under: portal.<domain>, identity.<domain>, temporal.<domain>."
  type        = string
}

variable "https_port" {
  description = "The port browsers use, when it is not 443: Traefik answers on it, and every origin the chart derives carries it."
  type        = number
  default     = 443
}

variable "http_port" {
  description = <<-EOT
    The port plain HTTP answers on. Traefik only redirects it to HTTPS there, and lets Let's Encrypt's HTTP challenge
    through. Null opens no plain HTTP port, which needs a certificate given in certificate. Use it where another load
    balancer needs the port: in an emulator every load balancer shares its address, where on AWS each has its own.
  EOT
  type        = number
  default     = 80

  validation {
    condition     = var.http_port != null || var.certificate != null
    error_message = "http_port can be null only with a certificate given in certificate: Let's Encrypt asks over plain HTTP."
  }
}

variable "private_dns" {
  description = "A Route 53 private zone for the domain, for one with no public DNS, so the pods reach the platform's names inside the VPC."
  type        = bool
  default     = false
}

variable "route53_zone_id" {
  description = "The domain's public hosted zone in this account, to make *.<domain> point at the ingress. Null makes no public record."
  type        = string
  default     = null
}

variable "acme_email" {
  description = "Where Let's Encrypt writes about expiring certificates. Null registers without an address."
  type        = string
  default     = null
}

variable "certificate" {
  description = <<-EOT
    A certificate for *.<domain>, served by Traefik instead of Let's Encrypt's, as PEM: for a domain Let's Encrypt
    cannot reach. Null installs cert-manager and Let's Encrypt.
  EOT
  type = object({
    certificate = string
    private_key = string
  })
  default   = null
  sensitive = true
}

variable "trusted_ca" {
  description = <<-EOT
    Extra CA certificates the services trust, as one PEM bundle: where the ingress certificate, or a service the
    platform calls, is issued by a private CA. Null adds none to the system's roots.
  EOT
  type        = string
  default     = null
}

variable "database_ca_bundle_url" {
  description = "The bundle PostgreSQL's certificate chains to, which the services verify it against: AWS's for RDS."
  type        = string
  default     = "https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem"
}

variable "mail" {
  description = <<-EOT
    The SMTP relay that sends invitations, password resets and notifications. url is smtp://host:587 (STARTTLS) or
    smtps://host:465. from_address is a sender the relay accepts, usually at a domain it has verified. username null
    signs in to no relay that asks for none.
  EOT
  type = object({
    url          = string
    username     = optional(string)
    from_address = string
    from_name    = optional(string, "Lembos")
  })
}

variable "mail_password" {
  description = "The relay's password or key, for the Secret the chart reads. Put it in a .tfvars file only you read."
  type        = string
  default     = ""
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
