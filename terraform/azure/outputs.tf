output "resource_group_name" {
  description = "The resource group everything is in."
  value       = azurerm_resource_group.this.name
}

output "cluster_name" {
  description = "The AKS cluster: az aks get-credentials --resource-group <resource_group_name> --name <cluster_name>."
  value       = azurerm_kubernetes_cluster.this.name
}

# The state holds these whether or not they are output, since the cluster resource keeps them. Output, they reach the
# Kubernetes and Helm providers without a read at plan time, which the cluster must exist for.
output "cluster_credentials" {
  description = "What the Kubernetes and Helm providers connect with: the API server and the cluster's client certificate, base64-encoded as AKS gives them."
  value = {
    host                   = azurerm_kubernetes_cluster.this.kube_config[0].host
    client_certificate     = azurerm_kubernetes_cluster.this.kube_config[0].client_certificate
    client_key             = azurerm_kubernetes_cluster.this.kube_config[0].client_key
    cluster_ca_certificate = azurerm_kubernetes_cluster.this.kube_config[0].cluster_ca_certificate
  }
  sensitive = true
}

output "ingress_ip" {
  description = "The ingress controller's address: point the domain and its subdomains here (A records)."
  value       = azurerm_public_ip.ingress.ip_address
}

output "outbound_ip" {
  description = "Where every call out of the cluster comes from, for allow-lists of targets and registries."
  value       = azurerm_public_ip.outbound.ip_address
}

output "storage_account_name" {
  description = "The storage account, with the containers in var.storage.containers."
  value       = azurerm_storage_account.this.name
}

output "worker_identity" {
  description = "The Worker's managed identity, which AzureAmbient credentials name. Grant its principal_id the roles their targets need."
  value = {
    client_id    = azurerm_user_assigned_identity.service["worker"].client_id
    principal_id = azurerm_user_assigned_identity.service["worker"].principal_id
    tenant_id    = azurerm_user_assigned_identity.service["worker"].tenant_id
  }
}

output "orchestrator_identity" {
  description = "The Orchestrator's managed identity, which keeps transcripts and kept state in the orchestrator container."
  value = {
    client_id    = azurerm_user_assigned_identity.service["orchestrator"].client_id
    principal_id = azurerm_user_assigned_identity.service["orchestrator"].principal_id
    tenant_id    = azurerm_user_assigned_identity.service["orchestrator"].tenant_id
  }
}

output "postgresql_password" {
  description = "The PostgreSQL administrator's password, for the Secret chart_values names."
  value       = random_password.postgresql.result
  sensitive   = true
}

output "redis_password" {
  description = "The Redis access key, for the Secret chart_values names."
  value       = azurerm_managed_redis.this.default_database[0].primary_access_key
  sensitive   = true
}

output "secret_names" {
  description = "The Secrets to create in the release's namespace before installing the chart, and their keys."
  value = {
    postgresql = { name = local.postgresql_secret, key = "postgres-password" }
    redis      = { name = local.redis_secret, key = "redis-password" }
  }
}

output "chart_values" {
  description = <<-EOT
    The Lembos chart's values for what this module made, as YAML: one -f file beside the install's own values
    (domain, sign-in, mail). It holds no secret.
  EOT
  value = yamlencode({
    global = {
      forwardedHeaders = {
        # The ingress controller's pods have addresses in the overlay's pod range.
        knownNetworks = [var.network.pod_cidr]
      }
    }
    postgresql = {
      mode      = "external"
      databases = var.postgresql.databases
      external = {
        host                      = azurerm_postgresql_flexible_server.this.fqdn
        port                      = 5432
        username                  = var.postgresql.administrator_login
        existingSecret            = local.postgresql_secret
        existingSecretPasswordKey = "postgres-password"
        sslMode                   = "VerifyFull"
      }
    }
    redis = {
      mode = "external"
      external = {
        host                      = azurerm_managed_redis.this.hostname
        port                      = local.redis_port
        existingSecret            = local.redis_secret
        existingSecretPasswordKey = "redis-password"
        tls                       = true
      }
    }
    transcripts = {
      mode = "external"
      external = {
        provider = "azureBlob"
        azureBlob = {
          serviceUrl = trimsuffix(azurerm_storage_account.this.primary_blob_endpoint, "/")
          container  = azurerm_storage_container.orchestrator.name
        }
      }
    }
    orchestrator = {
      podLabels = {
        "azure.workload.identity/use" = "true"
      }
      serviceAccount = {
        annotations = {
          "azure.workload.identity/client-id" = azurerm_user_assigned_identity.service["orchestrator"].client_id
        }
      }
    }
    worker = {
      podLabels = {
        "azure.workload.identity/use" = "true"
      }
      serviceAccount = {
        annotations = {
          "azure.workload.identity/client-id" = azurerm_user_assigned_identity.service["worker"].client_id
        }
      }
    }
    # AKS LocalDNS answers every pod at 169.254.10.11 on its node, and under Cilium only a rule to the host entity
    # reaches it, so the chart's DNS rule admits the node's cache that way.
    networkPolicy = {
      dns = { nodeLocal = { enabled = true, mode = "cilium" } }
    }
  })
}

output "traefik_values" {
  description = <<-EOT
    Traefik's chart values that give its load balancer the ingress address. Another ingress controller takes the
    same two annotations on its Service.
  EOT
  value = yamlencode({
    service = {
      annotations = {
        "service.beta.kubernetes.io/azure-load-balancer-resource-group" = azurerm_resource_group.this.name
        "service.beta.kubernetes.io/azure-pip-name"                     = azurerm_public_ip.ingress.name
      }
    }
  })
}
