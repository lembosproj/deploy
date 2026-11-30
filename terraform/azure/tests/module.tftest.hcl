# The module planned and applied against mocked providers: no subscription, no cost.

mock_provider "azurerm" {
  # The provider checks that an ID it is given has its type's shape, even while mocked, so every ID another
  # resource takes is mocked in its real shape.
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos"
    }
  }

  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Network/virtualNetworks/lembos-vnet"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Network/virtualNetworks/lembos-vnet/subnets/nodes"
    }
  }

  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Network/networkSecurityGroups/lembos-private-endpoints"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Network/privateDnsZones/privatelink.example.net"
    }
  }

  mock_resource "azurerm_public_ip" {
    defaults = {
      id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Network/publicIPAddresses/lembos-ip"
      ip_address = "192.0.2.10"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.ManagedIdentity/userAssignedIdentities/lembos-identity"
      client_id    = "00000000-0000-0000-0000-000000000001"
      principal_id = "00000000-0000-0000-0000-000000000002"
      tenant_id    = "00000000-0000-0000-0000-000000000003"
    }
  }

  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id              = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.ContainerService/managedClusters/lembos-aks"
      oidc_issuer_url = "https://swedencentral.oic.prod-aks.azure.com/00000000-0000-0000-0000-000000000003/00000000-0000-0000-0000-000000000004/"
      # Every attribute, since OpenTofu refuses a partial object.
      kube_config = [{
        host                   = "https://lembos-aks.example.azmk8s.io:443"
        username               = "clusterUser_lembos_lembos-aks"
        password               = "mocked"
        client_certificate     = "Y2VydGlmaWNhdGU="
        client_key             = "a2V5"
        cluster_ca_certificate = "Y2E="
      }]
    }
  }

  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = {
      id   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.DBforPostgreSQL/flexibleServers/lembos-pg"
      fqdn = "lembos-pg.postgres.database.azure.com"
    }
  }

  mock_resource "azurerm_managed_redis" {
    defaults = {
      id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Cache/redisEnterprise/lembos-redis"
      hostname = "lembos-redis.swedencentral.redis.azure.net"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Storage/storageAccounts/lembosstorage"
      primary_blob_endpoint = "https://lembosstorage.blob.core.windows.net/"
    }
  }

  mock_resource "azurerm_storage_container" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lembos/providers/Microsoft.Storage/storageAccounts/lembosstorage/blobServices/default/containers/tfstate"
    }
  }
}

mock_provider "random" {}

variables {
  location = "swedencentral"
}

# ── Zones ──

run "three_zones_put_a_standby_in_another_zone" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].zones == toset(["1", "2", "3"])
    error_message = "The nodes spread over all three zones."
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.high_availability[0].mode == "ZoneRedundant"
    error_message = "PostgreSQL is zone-redundant with more than one zone."
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.zone == "1" && azurerm_postgresql_flexible_server.this.high_availability[0].standby_availability_zone == "2"
    error_message = "The primary and the standby are in different zones."
  }

  assert {
    condition     = azurerm_managed_redis.this.high_availability_enabled
    error_message = "Redis keeps a replica with more than one zone."
  }

  assert {
    condition     = azurerm_storage_account.this.account_replication_type == "ZRS"
    error_message = "The storage account is zone-redundant with more than one zone."
  }
}

run "one_zone_keeps_no_standby" {
  command = plan

  variables {
    zones      = ["1"]
    postgresql = { sku_name = "B_Standard_B1ms" }
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server.this.high_availability) == 0
    error_message = "A standby in the primary's own zone guards against little, so one zone has none."
  }

  assert {
    condition     = !azurerm_managed_redis.this.high_availability_enabled
    error_message = "Redis keeps no replica in one zone."
  }

  assert {
    condition     = azurerm_storage_account.this.account_replication_type == "LRS"
    error_message = "The storage account is locally redundant in one zone."
  }
}

run "a_standby_can_be_asked_for_in_one_zone" {
  command = plan

  variables {
    zones      = ["2"]
    postgresql = { high_availability = true }
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.this.high_availability[0].mode == "SameZone"
    error_message = "With one zone, an asked-for standby is in the same zone."
  }
}

# Why: Azure refuses high availability on Burstable only when the server is created, long into the apply.
run "burstable_with_a_standby_is_refused_at_plan" {
  command = plan

  variables {
    postgresql = { sku_name = "B_Standard_B1ms" }
  }

  expect_failures = [azurerm_postgresql_flexible_server.this]
}

run "an_unknown_zone_is_refused" {
  command = plan

  variables {
    zones = ["1", "4"]
  }

  expect_failures = [var.zones]
}

# ── Chart values ──
#
# The outputs are the chart's values, so their names must be the chart's.

run "chart_values_name_the_charts_keys" {
  variables {
    kubernetes = { namespace = "platform", release_name = "idp" }
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.existingSecret == "idp-postgresql-external"
    error_message = "The PostgreSQL Secret is named after the release."
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.sslMode == "VerifyFull"
    error_message = "The services verify the server's certificate: the private endpoint keeps its public name."
  }

  assert {
    condition     = yamldecode(output.chart_values).redis.external.port == 10000 && yamldecode(output.chart_values).redis.external.tls
    error_message = "Azure Managed Redis answers over TLS on 10000."
  }

  assert {
    condition     = yamldecode(output.chart_values).worker.podLabels["azure.workload.identity/use"] == "true"
    error_message = "The label is the string \"true\": the chart's values schema refuses a boolean."
  }

  assert {
    condition     = yamldecode(output.chart_values).worker.serviceAccount.annotations["azure.workload.identity/client-id"] == "00000000-0000-0000-0000-000000000001"
    error_message = "The Worker's ServiceAccount names the worker identity."
  }

  assert {
    condition     = yamldecode(output.chart_values).orchestrator.podLabels["azure.workload.identity/use"] == "true"
    error_message = "The Orchestrator signs in to its container through workload identity."
  }

  assert {
    condition = yamldecode(output.chart_values).transcripts.external == {
      provider  = "azureBlob"
      azureBlob = { serviceUrl = "https://lembosstorage.blob.core.windows.net", container = "orchestrator" }
    }
    error_message = "Transcripts go to the orchestrator container, at the account's blob endpoint without its last slash."
  }

  assert {
    condition     = yamldecode(output.chart_values).global.forwardedHeaders.knownNetworks == ["10.244.0.0/16"]
    error_message = "The ingress controller's pods are in the pod range."
  }

  assert {
    condition     = yamldecode(output.chart_values).networkPolicy.dns.nodeLocal == { enabled = true, mode = "cilium" }
    error_message = "The chart admits AKS LocalDNS under Cilium."
  }
}

# Why: a subject that names another ServiceAccount fails only when the service first asks for a token: the
# Orchestrator at its first transcript, the Worker at its first AzureAmbient run.
run "the_federated_credentials_name_the_services_service_accounts" {
  variables {
    kubernetes = { namespace = "platform", release_name = "idp" }
  }

  assert {
    condition     = azurerm_federated_identity_credential.service["worker"].subject == "system:serviceaccount:platform:idp-worker"
    error_message = "The chart names the Worker's ServiceAccount <release>-worker."
  }

  assert {
    condition     = azurerm_federated_identity_credential.service["orchestrator"].subject == "system:serviceaccount:platform:idp-orchestrator"
    error_message = "The chart names the Orchestrator's ServiceAccount <release>-orchestrator."
  }
}

# Why: an AKS cluster the Worker built grants access to the Worker's identity, and its token exchange runs in the
# Orchestrator. Without this credential every exchange for an AzureAmbient target is refused.
run "the_orchestrator_may_sign_in_as_the_workers_identity" {
  variables {
    kubernetes = { namespace = "platform", release_name = "idp" }
  }

  assert {
    condition     = azurerm_federated_identity_credential.worker_for_orchestrator.subject == "system:serviceaccount:platform:idp-orchestrator"
    error_message = "The Worker's identity trusts the Orchestrator's ServiceAccount."
  }

  assert {
    condition     = azurerm_federated_identity_credential.worker_for_orchestrator.user_assigned_identity_id == azurerm_user_assigned_identity.service["worker"].id
    error_message = "The credential belongs to the Worker's identity."
  }
}

run "the_orchestrator_container_cannot_be_listed_twice" {
  command = plan

  variables {
    storage = { containers = ["backups", "orchestrator"] }
  }

  expect_failures = [var.storage]
}

# Why: Identity and the Orchestrator wait for their own database before migrating, so neither creates it. Without
# these, both stop at startup with "database does not exist".
run "the_services_databases_are_made_under_the_names_the_chart_is_given" {
  variables {
    postgresql = { databases = { identity = "idp_identity" } }
  }

  assert {
    condition     = azurerm_postgresql_flexible_server_database.service["identity"].name == "idp_identity"
    error_message = "Identity's database takes the name given."
  }

  assert {
    condition     = azurerm_postgresql_flexible_server_database.service["orchestrator"].name == "orchestrator"
    error_message = "The Orchestrator's database keeps its default name."
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.databases.identity == "idp_identity"
    error_message = "The chart is given the same names."
  }
}

# The install example connects its Kubernetes and Helm providers with this output, so it must be the cluster's own.
run "the_cluster_credentials_are_the_clusters_own" {
  assert {
    condition     = output.cluster_credentials.host == "https://lembos-aks.example.azmk8s.io:443"
    error_message = "The providers connect to the cluster's API server."
  }

  assert {
    condition     = output.cluster_credentials.cluster_ca_certificate == "Y2E="
    error_message = "The CA certificate is passed on as AKS gives it, base64-encoded."
  }
}
