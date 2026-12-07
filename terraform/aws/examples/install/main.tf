# A whole Lembos install on AWS from one configuration: the module's infrastructure, then everything the chart needs
# in the cluster, then the chart. README.md is the walkthrough. The files, by what they make:
#
#   main.tf          the module, in the small shape by default (two zones, the smallest PostgreSQL and Valkey)
#   kubernetes.tf    the Kubernetes and Helm providers, connected with the module's cluster_credentials
#   secrets.tf       the release's namespace and the Secrets it reads: PostgreSQL, Redis, the CA, the mail relay
#   databases.tf     the services' two databases, made from inside the VPC
#   certificates.tf  cert-manager and a Let's Encrypt ClusterIssuer, unless a certificate is given
#   addons.tf        Traefik behind the load balancer EKS makes for it, KEDA, the default StorageClass, and with
#                    observability the collectors, Prometheus, Loki, Tempo and Grafana
#   dns.tf           *.<domain> pointed at that load balancer, in Route 53
#   lembos.tf        the chart, with the module's values, this example's, then yours (values.yaml)

terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.38"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.0"
    }
    http = {
      source  = "hashicorp/http"
      version = ">= 3.5"
    }
  }
}

# The account and the sign-in come from the AWS CLI's configuration or the AWS_ variables, the region too.
provider "aws" {
  default_tags {
    tags = var.tags
  }
}

module "lembos" {
  source = "../.."

  name               = var.name
  zones              = var.zones
  eks                = var.eks
  postgresql         = var.postgresql
  redis              = var.redis
  worker_policy_arns = var.worker_policy_arns

  # A private zone only for a domain with no public DNS; a public one is answered in route53_zone_id instead.
  dns = { private_zone = var.private_dns, domain = var.domain }
}
