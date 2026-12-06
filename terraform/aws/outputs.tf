output "region" {
  description = "The region everything is in: the provider's."
  value       = local.region
}

output "vpc_id" {
  description = "The VPC, for anything else the install puts beside the cluster."
  value       = aws_vpc.this.id
}

output "cluster_name" {
  description = "The EKS cluster: aws eks update-kubeconfig --region <region> --name <cluster_name>."
  value       = aws_eks_cluster.this.name
}

# Known once the cluster exists, so the Kubernetes and Helm providers take them without a read at plan time, which
# the cluster must exist for. A token comes from aws eks get-token, or the aws_eks_cluster_auth data source.
output "cluster_credentials" {
  description = "What the Kubernetes and Helm providers connect with: the API server and its CA, base64-encoded as EKS gives it."
  value = {
    host                   = aws_eks_cluster.this.endpoint
    cluster_ca_certificate = aws_eks_cluster.this.certificate_authority[0].data
  }
}

output "outbound_ips" {
  description = "Where every call out of the cluster comes from, for allow-lists of targets and registries: the NAT gateways' addresses."
  value       = aws_eip.nat[*].public_ip
}

output "buckets" {
  description = "The S3 buckets by their short names: orchestrator, and those in var.storage.buckets."
  value       = { for name, bucket in aws_s3_bucket.this : name => bucket.bucket }
}

output "worker_role_arn" {
  description = "The Worker's role, which AwsAmbient credentials run as. Give it, through worker_policy_arns, what their targets need."
  value       = aws_iam_role.service["worker"].arn
}

output "orchestrator_role_arn" {
  description = "The Orchestrator's role, which keeps transcripts and kept state in the orchestrator bucket."
  value       = aws_iam_role.service["orchestrator"].arn
}

output "private_zone_id" {
  description = "The Route 53 private zone for dns.domain, where dns.private_zone made one: the install adds its wildcard record."
  value       = one(aws_route53_zone.private[*].zone_id)
}

output "postgresql_password" {
  description = "The PostgreSQL user's password, for the Secret chart_values names."
  value       = random_password.postgresql.result
  sensitive   = true
}

output "redis_password" {
  description = "The Redis AUTH token, for the Secret chart_values names."
  value       = random_password.redis.result
  sensitive   = true
}

output "postgresql" {
  description = "Where the services' databases are to be made, and by whom: the install connects there from inside the VPC."
  value = {
    host      = aws_db_instance.this.address
    port      = aws_db_instance.this.port
    username  = var.postgresql.username
    databases = var.postgresql.databases
  }
}

output "secret_names" {
  description = <<-EOT
    The Secrets to create in the release's namespace before installing the chart, and their keys. database_ca holds
    the bundle the PostgreSQL server's certificate chains to: AWS's for RDS.
  EOT
  value = {
    postgresql  = { name = local.postgresql_secret, key = "postgres-password" }
    redis       = { name = local.redis_secret, key = "redis-password" }
    database_ca = { name = local.database_ca_secret, key = "ca.crt" }
  }
}

locals {
  database_ca_secret = "${var.kubernetes.release_name}-database-ca"
}

output "chart_values" {
  description = <<-EOT
    The Lembos chart's values for what this module made, as YAML: one -f file beside the install's own values
    (domain, sign-in, mail). It holds no secret.
  EOT
  value = yamlencode({
    global = {
      forwardedHeaders = {
        # Pods have addresses in the VPC under EKS's network plugin, the ingress controller's included.
        knownNetworks = [var.network.vpc_cidr]
      }
    }
    postgresql = {
      mode      = "external"
      databases = var.postgresql.databases
      external = {
        host                      = aws_db_instance.this.address
        port                      = aws_db_instance.this.port
        username                  = var.postgresql.username
        existingSecret            = local.postgresql_secret
        existingSecretPasswordKey = "postgres-password"
        sslMode                   = "VerifyFull"
        ca                        = { secretName = local.database_ca_secret, key = "ca.crt" }
      }
    }
    redis = {
      mode = "external"
      external = {
        # ElastiCache's certificate chains to Amazon's public roots, which the services trust already.
        host                      = aws_elasticache_replication_group.this.primary_endpoint_address
        port                      = local.redis_port
        existingSecret            = local.redis_secret
        existingSecretPasswordKey = "redis-password"
        tls                       = true
      }
    }
    transcripts = {
      mode = "external"
      external = {
        provider = "s3"
        bucket   = one([for name, bucket in aws_s3_bucket.this : bucket.bucket if name == "orchestrator"])
        region   = local.region
      }
    }
    orchestrator = {
      serviceAccount = {
        annotations = { "eks.amazonaws.com/role-arn" = aws_iam_role.service["orchestrator"].arn }
      }
    }
    worker = {
      serviceAccount = {
        annotations = { "eks.amazonaws.com/role-arn" = aws_iam_role.service["worker"].arn }
      }
    }
  })
}

output "traefik_values" {
  description = <<-EOT
    Traefik's chart values that give it an internet-facing Network Load Balancer, which EKS Auto Mode makes for its
    Service. Traefik terminates TLS itself, so the load balancer passes TCP through. Another ingress controller takes
    the same class and annotation on its Service.
  EOT
  value = yamlencode({
    service = {
      annotations = {
        "service.beta.kubernetes.io/aws-load-balancer-scheme" = "internet-facing"
      }
      spec = {
        loadBalancerClass = "eks.amazonaws.com/nlb"
      }
    }
  })
}
