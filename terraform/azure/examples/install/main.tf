# A whole Lembos install on Azure from one configuration: the module's infrastructure, then everything the chart needs
# in the cluster, then the chart. README.md is the walkthrough. The files, by what they make:
#
#   main.tf          the module, in the small shape by default (one node, Burstable PostgreSQL, the smallest Redis)
#   kubernetes.tf    the Kubernetes and Helm providers, connected with the module's cluster_credentials
#   access.tf        the roles the Worker's identity holds, for AzureAmbient targets
#   secrets.tf       the release's namespace and the Secrets it reads: PostgreSQL, Redis, the mail relay
#   certificates.tf  cert-manager and a Let's Encrypt ClusterIssuer
#   addons.tf        Traefik on the module's ingress address, KEDA for the Worker's scaler, and with observability the
#                    collectors, Prometheus, Loki, Tempo and Grafana
#   dns.tf           the hosts' DNS record in Cloudflare, when a zone is given
#   lembos.tf        the chart, with the module's values, this example's, then yours (values.yaml)

terraform {
  required_version = ">= 1.7"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.14, < 6.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.38"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 3.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 5.0, < 6.0"
    }
  }
}

# The subscription comes from ARM_SUBSCRIPTION_ID, and the sign-in from az login or the ARM_ variables.
provider "azurerm" {
  features {}
  # The storage account takes no account keys.
  storage_use_azuread = true
}

module "lembos" {
  source = "../.."

  name       = var.name
  location   = var.location
  zones      = var.zones
  aks        = var.aks
  postgresql = var.postgresql
  redis      = var.redis
}
