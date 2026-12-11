# The Lembos chart. Its values, the later winning where they overlap, as -f files would:
#
#   1. the module's chart_values: PostgreSQL, Redis, transcripts, the IRSA roles, forwarded headers
#   2. this example's: the domain and its port, the issuer, the mail relay and its Secret, Traefik's and KEDA's
#      network policy, the Worker's scaler, and with var.observability the collector, dashboards and alerts
#   3. yours, var.values_file: user management, the administrator, sample data, the Temporal UI, anything else

locals {
  # The module's defaults for the release (var.kubernetes): its roles trust these ServiceAccounts.
  release = "lembos"

  traefik_peer = {
    namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "traefik" } }
    podSelector       = {}
  }

  issued = local.letsencrypt ? { annotations = { "cert-manager.io/cluster-issuer" = local.cluster_issuer } } : {}

  install_values = {
    global = merge(
      { domain = var.domain },
      var.https_port == 443 ? {} : { publicPort = var.https_port },
      var.trusted_ca == null ? {} : {
        trustedCertificates = { configMapName = kubernetes_config_map_v1.trusted_ca[0].metadata[0].name, keys = ["ca.crt"] }
      },
    )
    ingress = local.issued
    mail = {
      fromAddress = var.mail.from_address
      fromName    = var.mail.from_name
    }
    platform = {
      integrations = {
        credentials = {
          (local.mail_credential) = merge(
            {
              type = "SmtpRelay"
              url  = var.mail.url
              uses = { mail = true, notifications = true }
            },
            var.mail.username == null ? {} : { username = var.mail.username },
          )
        }
      }
    }
    secrets = {
      credentials = {
        (local.mail_credential) = { existingSecret = local.mail_secret }
      }
    }
    networkPolicy = {
      ingressController = local.traefik_peer
      temporalWeb       = { from = [local.traefik_peer] }
    }
    # Published only when values.yaml turns it on; certified the same way when it does.
    temporal = {
      ui = { ingress = local.issued }
    }
    worker = {
      autoscaling = {
        enabled     = true
        scaler      = "keda"
        minReplicas = 1
        maxReplicas = 3
      }
    }
  }

  values_file = startswith(var.values_file, "/") ? var.values_file : "${path.module}/${var.values_file}"

  # The provider compares only a release's chart version and values, so a template change in a local chart would plan
  # nothing. A checksum of the chart's files, passed as a value the chart ignores, makes it plan an upgrade.
  # Its own files only, never charts/: the upstream charts are fetched into it during the apply, and a file list that
  # changes between plan and apply fails it. Their versions are in Chart.lock. A new folder in the chart joins this list.
  local_chart_checksum = var.chart.path == null ? null : sha1(join("", [
    for f in sort(setunion(fileset(var.chart.path, "*"), fileset(var.chart.path, "{templates,dashboards}/**"))) :
    filesha1("${var.chart.path}/${f}")
  ]))
}

resource "helm_release" "lembos" {
  name       = local.release
  repository = var.chart.path == null ? "oci://ghcr.io/lembosproj/charts" : null
  chart      = coalesce(var.chart.path, "lembos")
  # A local chart passes its own version: with none, upgrade_install looks the release up while planning, which fails
  # before the cluster exists.
  version   = var.chart.path == null ? var.chart.version : yamldecode(file("${var.chart.path}/Chart.yaml")).version
  namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  wait      = true
  timeout   = 900
  # A first install that timed out leaves a failed release behind; the next apply upgrades it rather than refusing
  # the name.
  upgrade_install = true
  # A checkout does not hold the upstream charts a local chart depends on, so they are fetched, as Chart.lock pins
  # them. A published chart carries its own.
  dependency_update = var.chart.path != null

  values = compact([
    module.lembos.chart_values,
    yamlencode(local.install_values),
    var.observability ? yamlencode(local.observability_values) : null,
    file(local.values_file),
    local.local_chart_checksum == null ? null : yamlencode({ localChartChecksum = local.local_chart_checksum }),
  ])

  # Everything the module makes; the Secrets it names; the databases the services wait for; the issuer its ingresses
  # name, or the certificate Traefik serves, and the controller that serves them; the StorageClass its claims use;
  # the ScaledObject's CRD, which the chart refuses to render without; and with var.observability, the PrometheusRule's
  # CRD and the collector its services export to.
  depends_on = [
    module.lembos,
    kubernetes_secret_v1.postgresql,
    kubernetes_secret_v1.redis,
    kubernetes_secret_v1.database_ca,
    kubernetes_secret_v1.mail,
    kubernetes_config_map_v1.trusted_ca,
    kubernetes_job_v1.databases,
    helm_release.letsencrypt,
    helm_release.traefik,
    helm_release.keda,
    kubernetes_storage_class_v1.default,
    helm_release.prometheus,
    helm_release.otel_gateway,
  ]
}
