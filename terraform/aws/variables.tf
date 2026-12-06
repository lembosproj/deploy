variable "name" {
  description = "Prefix of every resource's name. The globally unique names (the S3 buckets) add a random suffix."
  type        = string
  default     = "lembos"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,14}$", var.name))
    error_message = "name is 2 to 15 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "zones" {
  description = <<-EOT
    How many availability zones to spread over, out of the region's: the provider's region. Three put a NAT gateway
    in each, make PostgreSQL Multi-AZ and give Redis a replica. Two is the least EKS takes, and is the small install:
    one NAT gateway, and no standby anywhere. See the README for what each choice costs.
  EOT
  type        = number
  default     = 3

  validation {
    condition     = contains([2, 3], var.zones)
    error_message = "zones is 2 or 3: EKS needs subnets in at least two zones."
  }
}

variable "tags" {
  description = "Tags on every resource, through the provider's default_tags as well as here."
  type        = map(string)
  default     = {}
}

variable "network" {
  description = <<-EOT
    The VPC. Each zone gets a public subnet, for the load balancer and the NAT gateway, and a private one, for the
    nodes, PostgreSQL and Redis, carved from vpc_cidr in that order. Pods take addresses in the private subnets, so
    vpc_cidr is also the chart's global.forwardedHeaders.knownNetworks.
  EOT
  type = object({
    vpc_cidr = optional(string, "10.40.0.0/16")
    # The subnets' size, as bits added to vpc_cidr: 4 makes /20s out of a /16, 4096 addresses each.
    subnet_newbits = optional(number, 4)
  })
  default = {}
}

variable "eks" {
  description = <<-EOT
    The cluster, in EKS Auto Mode: EKS runs the nodes, the load balancers and the block storage. Lembos and its
    Temporal need about 4 vCPUs and 8 GiB at rest; Auto Mode sizes the nodes to what the pods ask for.
    public_access_cidrs empty leaves the API server open to every address, behind its sign-in.
  EOT
  type = object({
    kubernetes_version  = optional(string)
    node_pools          = optional(list(string), ["general-purpose", "system"])
    public_access_cidrs = optional(list(string), [])
  })
  default = {}

  validation {
    condition     = length(var.eks.node_pools) > 0 && alltrue([for pool in var.eks.node_pools : contains(["general-purpose", "system"], pool)])
    error_message = "eks.node_pools names Auto Mode's built-in pools: general-purpose, system, or both."
  }
}

variable "postgresql" {
  description = <<-EOT
    RDS for PostgreSQL, for Identity, the Orchestrator and Temporal. multi_az empty follows var.zones: on with three.
    max_connections covers Temporal's pools on top of the services' own: an idle install holds about 60. The
    services' two databases are made by the install, inside the VPC: RDS makes none but its own. deletion_protection
    is turned off by an apply before the instance can be destroyed; a destroy takes a final snapshot either way.
  EOT
  type = object({
    instance_class        = optional(string, "db.m7g.large")
    engine_version        = optional(string, "17")
    allocated_storage     = optional(number, 32)
    max_allocated_storage = optional(number, 256)
    backup_retention_days = optional(number, 14)
    max_connections       = optional(number, 300)
    multi_az              = optional(bool)
    deletion_protection   = optional(bool, true)
    username              = optional(string, "lembosadmin")
    databases = optional(object({
      identity     = optional(string, "identity")
      orchestrator = optional(string, "orchestrator")
    }), {})
  })
  default = {}

  validation {
    condition     = var.postgresql.backup_retention_days >= 1 && var.postgresql.backup_retention_days <= 35
    error_message = "postgresql.backup_retention_days is between 1 and 35."
  }
}

variable "redis" {
  description = <<-EOT
    ElastiCache for Valkey, for the Portal's sessions and its Data Protection key ring, with TLS and an AUTH token.
    high_availability empty follows var.zones: a replica in another zone with three.
  EOT
  type = object({
    node_type         = optional(string, "cache.t4g.small")
    engine_version    = optional(string, "8.0")
    high_availability = optional(bool)
  })
  default = {}
}

variable "storage" {
  description = <<-EOT
    The S3 buckets beside orchestrator, which the module always makes for the Orchestrator. backups is for the
    database dumps the backup runbook takes. Add tfstate for a Terraform state bucket the Worker reaches through its
    own role: for an AWS account target reached as the Worker itself that keeps its state in a bucket here. Nothing
    uses it otherwise, as the platform keeps its own state in the orchestrator bucket.
  EOT
  type = object({
    buckets = optional(list(string), ["backups"])
  })
  default = {}

  validation {
    condition     = !contains(var.storage.buckets, "orchestrator")
    error_message = "storage.buckets must not name orchestrator: the module makes that bucket for the Orchestrator."
  }
}

variable "dns" {
  description = <<-EOT
    A Route 53 private zone for domain on the VPC, so pods reach the platform's public names inside it. Needed only
    where the domain has no public DNS, such as an internal one; a public domain resolves everywhere already. The
    install points the zone's wildcard at the ingress's load balancer once it has an address.
  EOT
  type = object({
    private_zone = optional(bool, false)
    domain       = optional(string, "")
  })
  default = {}

  validation {
    condition     = !var.dns.private_zone || length(var.dns.domain) > 0
    error_message = "dns.private_zone needs dns.domain: the zone is made for that domain."
  }
}

variable "kubernetes" {
  description = <<-EOT
    Where the chart will be installed. The services' IAM roles trust their ServiceAccounts, which the chart calls
    <release_name>-<component>, and the outputs name the Secrets to create in namespace.
  EOT
  type = object({
    namespace    = optional(string, "lembos")
    release_name = optional(string, "lembos")
  })
  default = {}
}

variable "worker_policy_arns" {
  description = <<-EOT
    Managed policies for the Worker's role beyond the tfstate bucket, which AwsAmbient credentials run as: the Worker
    runs Terraform as it, and the Orchestrator exchanges its session for an EKS cluster's token. It holds nothing
    else until these are given.
  EOT
  type        = list(string)
  default     = []
}
