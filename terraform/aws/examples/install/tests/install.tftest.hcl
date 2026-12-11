# The example applied against mocked providers, with the module replaced by its outputs: what is tested here is how the
# example wires them into the cluster and the chart. The module has its own tests.

mock_provider "aws" {}
mock_provider "helm" {}

mock_provider "kubernetes" {
  mock_data "kubernetes_service_v1" {
    defaults = {
      status = [{ load_balancer = [{ ingress = [{ hostname = "k8s-traefik-traefik-0123456789.elb.eu-west-1.amazonaws.com", ip = "", ip_mode = "" }] }] }]
    }
  }
}

mock_provider "http" {
  mock_data "http" {
    defaults = {
      status_code   = 200
      response_body = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
    }
  }
}

override_module {
  target = module.lembos
  outputs = {
    region       = "eu-west-1"
    vpc_id       = "vpc-0123456789abcdef0"
    buckets      = { orchestrator = "lembos-orchestrator-abcdef" }
    cluster_name = "lembos"
    cluster_credentials = {
      host                   = "https://0000.gr7.eu-west-1.eks.amazonaws.com"
      cluster_ca_certificate = "Y2E="
    }
    outbound_ips          = ["192.0.2.11"]
    worker_role_arn       = "arn:aws:iam::000000000000:role/lembos-worker"
    orchestrator_role_arn = "arn:aws:iam::000000000000:role/lembos-orchestrator"
    private_zone_id       = "Z0PRIVATE"
    postgresql_password   = "postgres-password-value"
    redis_password        = "redis-password-value"
    postgresql = {
      host      = "lembos.abcdefghijkl.eu-west-1.rds.amazonaws.com"
      port      = 5432
      username  = "lembosadmin"
      databases = { identity = "identity", orchestrator = "orchestrator" }
    }
    secret_names = {
      postgresql  = { name = "lembos-postgresql-external", key = "postgres-password" }
      redis       = { name = "lembos-redis-external", key = "redis-password" }
      database_ca = { name = "lembos-database-ca", key = "ca.crt" }
    }
    chart_values   = "postgresql:\n  mode: external\n"
    traefik_values = "service:\n  spec:\n    loadBalancerClass: eks.amazonaws.com/nlb\n"
  }
}

variables {
  domain = "lembos.example.com"
  mail = {
    url          = "smtp://email-smtp.eu-west-1.amazonaws.com:587"
    username     = "relay-login"
    from_address = "no-reply@example.com"
  }
  mail_password = "relay-key"
  values_file   = "values.example.yaml"

  # Set here, so the tests do not take the settings of whoever installs from this folder (its terraform.tfvars).
  route53_zone_id    = null
  private_dns        = false
  certificate        = null
  trusted_ca         = null
  acme_email         = null
  https_port         = 443
  chart              = {}
  worker_policy_arns = []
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
    condition     = !can(yamldecode(helm_release.lembos.values[1]).global.publicPort)
    error_message = "On 443, no port is added to the origins."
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

run "a_relay_with_no_login_is_given_none" {
  variables {
    mail = {
      url          = "smtp://mailpit:1025"
      from_address = "no-reply@example.com"
    }
  }

  assert {
    condition     = !can(yamldecode(helm_release.lembos.values[1]).platform.integrations.credentials.mail.username)
    error_message = "No username is sent to a relay that asks for none."
  }
}

# Why: the chart verifies PostgreSQL against the CA in the Secret its values name; the wrong bundle there refuses every
# connection, which shows only once the services start.
run "the_database_secrets_carry_the_names_and_keys_the_module_gives" {
  assert {
    condition     = kubernetes_secret_v1.postgresql.metadata[0].name == "lembos-postgresql-external"
    error_message = "PostgreSQL's Secret has the module's name."
  }

  assert {
    condition     = contains(keys(nonsensitive(kubernetes_secret_v1.redis.data)), "redis-password")
    error_message = "Redis's Secret has the module's key."
  }

  assert {
    condition     = kubernetes_secret_v1.database_ca.metadata[0].name == "lembos-database-ca" && strcontains(kubernetes_secret_v1.database_ca.data["ca.crt"], "BEGIN CERTIFICATE")
    error_message = "The CA Secret holds the bundle fetched from database_ca_bundle_url, under the module's name and key."
  }
}

# Why: Identity and the Orchestrator wait for their database and never make it; one left out stalls the install.
run "the_job_makes_each_database_the_module_names_verified" {
  assert {
    condition     = strcontains(kubernetes_job_v1.databases.spec[0].template[0].spec[0].container[0].args[0], "identity orchestrator")
    error_message = "The Job makes both services' databases."
  }

  assert {
    condition     = one([for env in kubernetes_job_v1.databases.spec[0].template[0].spec[0].container[0].env : env.value if env.name == "PGSSLMODE"]) == "verify-full"
    error_message = "The Job connects as the services do, verifying the server."
  }
}

# ── The certificate ──

run "lets_encrypt_by_default" {
  assert {
    condition     = length(helm_release.cert_manager) == 1 && length(helm_release.letsencrypt) == 1 && length(kubernetes_secret_v1.certificate) == 0
    error_message = "Without a certificate, cert-manager and the Let's Encrypt issuer are installed."
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).ingress.annotations["cert-manager.io/cluster-issuer"] == "letsencrypt"
    error_message = "The chart's ingresses name the issuer."
  }
}

run "a_given_certificate_is_traefiks_default" {
  variables {
    certificate = { certificate = "-----BEGIN CERTIFICATE-----\n", private_key = "-----BEGIN PRIVATE KEY-----\n" }
  }

  assert {
    condition     = length(helm_release.cert_manager) == 0 && length(helm_release.letsencrypt) == 0
    error_message = "A given certificate installs neither cert-manager nor an issuer."
  }

  assert {
    condition     = yamldecode(helm_release.traefik.values[2]).tlsStore.default.defaultCertificate.secretName == kubernetes_secret_v1.certificate[0].metadata[0].name
    error_message = "Traefik serves the given certificate by default."
  }

  assert {
    condition     = !can(yamldecode(helm_release.lembos.values[1]).ingress.annotations)
    error_message = "The chart's ingresses name no issuer."
  }
}

# Why: the services call Identity at its public origin, port included, so Traefik must answer on the port the chart
# puts in every origin, inside the cluster as well as outside.
# Why: every ingress the chart makes is TLS only, so plain HTTP answered 404. It redirects now, and lets Let's Encrypt's
# challenge through.
run "plain_http_redirects_to_https_and_lets_lets_encrypt_through" {
  command = plan

  assert {
    condition = (
      yamldecode(helm_release.traefik.values[2]).ports.web.http.redirections.entryPoint.to == "websecure"
      && yamldecode(helm_release.traefik.values[2]).ports.web.allowACMEByPass
      && yamldecode(helm_release.traefik.values[2]).ports.web.exposedPort == 80
    )
    error_message = "Port 80 redirects to HTTPS and lets Let's Encrypt's challenge through."
  }
}

# Why: in an emulator every load balancer shares one address, and Traefik's TCP listener on 80 kept every
# component's own load balancer off it.
run "no_plain_http_port_with_a_given_certificate" {
  command = plan

  variables {
    http_port   = null
    certificate = { certificate = "cert", private_key = "key" }
  }

  assert {
    condition     = yamldecode(helm_release.traefik.values[3]).ports.web.expose.default == false
    error_message = "With no http_port, Traefik's Service exposes no plain HTTP port."
  }
}

run "no_plain_http_port_needs_a_given_certificate" {
  command = plan

  variables {
    http_port = null
  }

  # A precondition on Traefik's release, not a validation of the variable: Terraform 1.7 validates a variable against
  # nothing but itself.
  expect_failures = [helm_release.traefik]
}

run "another_port_is_traefiks_and_every_origins" {
  variables {
    https_port = 9433
  }

  assert {
    condition     = yamldecode(helm_release.traefik.values[1]).ports.websecure.exposedPort == 9433
    error_message = "Traefik answers HTTPS on the port given."
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).global.publicPort == 9433
    error_message = "The chart puts the port in every origin."
  }

  assert {
    condition     = output.portal_url == "https://portal.lembos.example.com:9433"
    error_message = "The Portal's address carries the port."
  }
}

# Why: the services reach Identity through the ingress; a private CA they do not trust refuses every sign-in.
run "a_private_ca_is_trusted_by_the_services" {
  variables {
    trusted_ca = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
  }

  assert {
    condition     = yamldecode(helm_release.lembos.values[1]).global.trustedCertificates.configMapName == kubernetes_config_map_v1.trusted_ca[0].metadata[0].name
    error_message = "The chart trusts the CAs in the ConfigMap the example makes."
  }
}

run "no_extra_ca_by_default" {
  assert {
    condition     = length(kubernetes_config_map_v1.trusted_ca) == 0 && !can(yamldecode(helm_release.lembos.values[1]).global.trustedCertificates)
    error_message = "Without trusted_ca, the system's roots are all the services trust."
  }
}

# ── DNS ──

run "without_a_zone_no_record_is_made" {
  assert {
    condition     = length(aws_route53_record.ingress) == 0
    error_message = "No zone, no record."
  }
}

run "a_private_and_a_public_zone_both_point_at_the_ingress" {
  variables {
    private_dns     = true
    route53_zone_id = "Z0PUBLIC"
  }

  assert {
    condition     = aws_route53_record.ingress["private"].zone_id == "Z0PRIVATE" && aws_route53_record.ingress["public"].zone_id == "Z0PUBLIC"
    error_message = "The wildcard is in the module's private zone and the public zone given."
  }

  assert {
    condition     = aws_route53_record.ingress["public"].name == "*.lembos.example.com" && aws_route53_record.ingress["public"].records == toset(["k8s-traefik-traefik-0123456789.elb.eu-west-1.amazonaws.com"])
    error_message = "Every host under the domain points at Traefik's load balancer."
  }
}

# ── The chart ──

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

run "the_cluster_is_reached_with_a_fresh_token" {
  assert {
    condition     = output.get_credentials == "aws eks update-kubeconfig --region eu-west-1 --name lembos"
    error_message = "get_credentials names the module's region and cluster."
  }
}

# ── Observability ──

run "no_stack_unless_asked_for" {
  command = plan

  assert {
    condition     = length(helm_release.prometheus) + length(helm_release.loki) + length(helm_release.tempo) + length(helm_release.otel_gateway) + length(helm_release.otel_node) == 0
    error_message = "A real account installs no stack by default."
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
    https_port    = 9433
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
    condition     = output.grafana_url == "https://grafana.lembos.example.com:9433"
    error_message = "Grafana answers under the domain, on its port."
  }
}
