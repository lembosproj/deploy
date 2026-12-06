# The smallest shape that runs Lembos: two zones (the least EKS takes), one NAT gateway, the smallest PostgreSQL and
# Valkey, no standby. Auto Mode sizes the nodes to the pods. The account, region and sign-in are the AWS CLI's.

terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

provider "aws" {}

module "lembos" {
  source = "../.."

  name  = "lembos"
  zones = 2

  postgresql = {
    instance_class  = "db.t4g.micro"
    max_connections = 150
  }

  redis = {
    node_type = "cache.t4g.micro"
  }
}

output "region" { value = module.lembos.region }
output "cluster_name" { value = module.lembos.cluster_name }
output "outbound_ips" { value = module.lembos.outbound_ips }
output "secret_names" { value = module.lembos.secret_names }
output "postgresql" { value = module.lembos.postgresql }
output "worker_role_arn" { value = module.lembos.worker_role_arn }
output "orchestrator_role_arn" { value = module.lembos.orchestrator_role_arn }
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
