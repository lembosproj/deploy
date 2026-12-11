# The example applied against mocked providers, with the module replaced by its outputs: what is tested here is how the
# example wires them into the cluster and the chart. The module has its own tests.

mock_provider "azurerm" {
  mock_data "azurerm_subscription" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "kubernetes" {}
mock_provider "helm" {}

mock_provider "cloudflare" {
  mock_data "cloudflare_zone" {
    defaults = {
      zone_id = "023e105f4ecef8ad9ca31a8372d0c353"
    }
  }
}

override_module {
  target = module.lembos
  outputs = {
    resource_group_name = "lembos"
    cluster_name        = "lembos-aks"
    cluster_credentials = {
      host                   = "https://lembos-aks.example.azmk8s.io:443"
      client_certificate     = "Y2VydGlmaWNhdGU="
      client_key             = "a2V5"
      cluster_ca_certificate = "Y2E="
    }
    ingress_ip          = "192.0.2.10"
    outbound_ip         = "192.0.2.11"
    postgresql_password = "postgres-password-value"
    redis_password      = "redis-password-value"
    secret_names = {
      postgresql = { name = "lembos-postgresql-external", key = "postgres-password" }
      redis      = { name = "lembos-redis-external", key = "redis-password" }
    }
    worker_identity = {
      client_id    = "00000000-0000-0000-0000-000000000001"
      principal_id = "00000000-0000-0000-0000-000000000002"
      tenant_id    = "00000000-0000-0000-0000-000000000003"
    }
    chart_values   = "postgresql:\n  mode: external\n"
    traefik_values = "service:\n  annotations: {}\n"
  }
}

variables {
  domain = "lembos.example.com"
  mail = {
    url          = "smtp://smtp.example.com:587"
    username     = "relay-login"
    from_address = "no-reply@example.com"
  }
  mail_password = "relay-key"
  values_file   = "values.example.yaml"

  # Set here, so the tests do not take the settings of whoever installs from this folder (its terraform.tfvars).
  cloudflare           = null
  cloudflare_api_token = null
  acme_email           = null
  chart                = {}
  worker_roles         = []
}

# Why: Helm lets a later values file win. Out of order, the example's settings would overwrite what the person chose,
# or the module's, which describe what was built, would be overwritten by a guess.
run "the_chart_takes_the_modules_values_then_the_examples_then_yours" {
  assert {
    condition     = helm_release.lembos.values[0] == "postgresql:\n  mode: external\n"
    error_message = "The module's chart_values come first."
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).global.domain == "lembos.example.com"
    error_message = "The example's values come second, with the domain."
  }

  assert {
    condition     = helm_release.lembos.values[2] == file("values.example.yaml")
    error_message = "The person's values file comes last."
  }

  assert {
    condition     = helm_release.lembos.repository == "oci://ghcr.io/lembosproj/charts" && helm_release.lembos.chart == "lembos"
    error_message = "Without a path, the published chart is installed."
  }
}

# Why: the chart reads the relay's password from credential-<name>-secret in the Secret existingSecret names. A key or a
# name that differs leaves every invitation unsent, which shows only when somebody waits for one.
run "the_mail_secret_is_the_one_the_chart_is_told_to_read" {
  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).secrets.credentials.mail.existingSecret == kubernetes_secret_v1.mail.metadata[0].name
    error_message = "The chart names the Secret that secrets.tf makes."
  }

  assert {
    condition     = contains(keys(nonsensitive(kubernetes_secret_v1.mail.data)), "credential-mail-secret")
    error_message = "The Secret holds the key the chart reads."
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).platform.integrations.credentials.mail.username == "relay-login"
    error_message = "The relay's login is the one given."
  }
}

# Why: the chart's external PostgreSQL and Redis read their passwords from the Secrets the module's chart_values name.
run "the_database_secrets_carry_the_names_and_keys_the_module_gives" {
  assert {
    condition     = kubernetes_secret_v1.postgresql.metadata[0].name == "lembos-postgresql-external"
    error_message = "PostgreSQL's Secret has the module's name."
  }

  assert {
    condition     = contains(keys(nonsensitive(kubernetes_secret_v1.redis.data)), "redis-password")
    error_message = "Redis's Secret has the module's key."
  }
}

# Why: without a Cloudflare zone, the example must not ask for a token or touch DNS it was not given.
run "without_a_zone_no_record_is_made" {
  assert {
    condition     = length(cloudflare_dns_record.ingress) == 0
    error_message = "No zone, no record."
  }
}

run "with_a_zone_every_host_points_at_the_ingress" {
  variables {
    cloudflare           = { zone = "example.com" }
    cloudflare_api_token = "token"
  }

  assert {
    condition     = cloudflare_dns_record.ingress[0].name == "*.lembos.example.com" && cloudflare_dns_record.ingress[0].content == "192.0.2.10"
    error_message = "The wildcard under the domain points at the ingress address."
  }

  assert {
    condition     = cloudflare_dns_record.ingress[0].proxied == false
    error_message = "DNS only, so Let's Encrypt's check reaches Traefik."
  }
}

# Why: the Worker builds as this identity. A role on the wrong scope fails only when a landing zone first runs.
run "the_workers_roles_default_to_the_subscription" {
  variables {
    worker_roles = [
      { role = "Contributor" },
      { role = "Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/shared" },
    ]
  }

  assert {
    condition     = azurerm_role_assignment.worker["Contributor@subscription"].scope == "/subscriptions/00000000-0000-0000-0000-000000000000"
    error_message = "A role without a scope is on the subscription."
  }

  assert {
    condition     = azurerm_role_assignment.worker["Reader@/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/shared"].principal_id == "00000000-0000-0000-0000-000000000002"
    error_message = "Each role goes to the Worker's identity, on the scope given."
  }
}

run "a_local_chart_replaces_the_published_one" {
  variables {
    chart = { path = "../../../../charts/lembos" }
  }

  assert {
    condition     = helm_release.lembos.repository == null && helm_release.lembos.chart == "../../../../charts/lembos"
    error_message = "A path installs that chart, from no repository."
  }

  assert {
    condition     = can(yamldecode(helm_release.lembos.values[3]).localChartChecksum)
    error_message = "A local chart's files are passed as a checksum, so a template change plans an upgrade."
  }

  # Why: a fresh clone holds no charts/*.tgz. Without the fetch, the quickstart's first apply failed with "Found in
  # Chart.yaml, but missing in charts/ directory".
  assert {
    condition     = helm_release.lembos.dependency_update
    error_message = "A local chart's upstream charts are fetched, since a checkout does not hold them."
  }
}

run "the_published_chart_carries_no_checksum" {
  assert {
    condition     = length(helm_release.lembos.values) == 3
    error_message = "Only a local chart is passed a checksum of its files."
  }
}

# With no kubeconfig file, kubectl reaches the cluster through the context az aks get-credentials adds, named after it.
run "the_password_is_read_through_the_context_get_credentials_adds" {
  assert {
    condition     = output.get_credentials == "az aks get-credentials --resource-group lembos --name lembos-aks"
    error_message = "get_credentials names the module's resource group and cluster."
  }

  assert {
    condition     = startswith(output.admin_password, "kubectl --context lembos-aks ")
    error_message = "admin_password reads through the cluster's context."
  }
}

# ── Observability ──

run "no_stack_unless_asked_for" {
  command = plan

  assert {
    condition     = length(helm_release.prometheus) + length(helm_release.loki) + length(helm_release.tempo) + length(helm_release.otel_gateway) + length(helm_release.otel_node) == 0
    error_message = "An install has no stack by default."
  }

  assert {
    condition     = output.grafana_url == null
    error_message = "No Grafana is named when none is installed."
  }
}

# Why: a chart that exports nowhere, or a PrometheusRule nobody selects, leaves Grafana up and empty, with no alert
# ever firing, and nothing says so.
run "the_stack_is_what_the_chart_reports_to" {
  command = plan

  variables {
    observability = true
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[2]).global.otel.endpoint == "http://otel-gateway.observability:4317"
    error_message = "The services export to the gateway collector."
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[2]).prometheusRules.enabled && yamldecode(helm_release.lembos.values[2]).grafanaDashboards.enabled
    error_message = "The chart's alerts and dashboards are installed."
  }

  assert {
    condition     = yamldecode(helm_release.prometheus[0].values[0]).prometheus.prometheusSpec.ruleSelectorNilUsesHelmValues == false
    error_message = "Prometheus evaluates rules with no release label, as the chart's are."
  }

  assert {
    condition     = yamldecode(helm_release.otel_gateway[0].values[0]).config.receivers.prometheus.config.scrape_configs[0].static_configs[0].targets[0] == "lembos-temporal-metrics.lembos:8000"
    error_message = "The gateway scrapes Temporal's metrics Service, as job temporal, which the alerts select on."
  }

  assert {
    condition     = output.grafana_url == "https://grafana.${var.domain}"
    error_message = "Grafana answers under the domain."
  }
}
