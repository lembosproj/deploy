# The Lembos chart. Its values, the later winning where they overlap, as -f files would:
#
#   1. the module's chart_values: PostgreSQL, Redis, transcripts, the identities, forwarded headers, LocalDNS
#   2. this example's: the domain, the issuer, the mail relay and its Secret, Traefik's and KEDA's network policy
#   3. yours, var.values_file: user management, the administrator, sample data, the Temporal UI, anything else

locals {
  # The module's defaults for the release (var.kubernetes): its identities trust these ServiceAccounts.
  release = "lembos"

  traefik_peer = {
    namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "traefik" } }
    podSelector       = {}
  }

  install_values = {
    global  = { domain = var.domain }
    ingress = { annotations = { "cert-manager.io/cluster-issuer" = local.cluster_issuer } }
    mail = {
      fromAddress = var.mail.from_address
      fromName    = var.mail.from_name
    }
    platform = {
      integrations = {
        credentials = {
          (local.mail_credential) = {
            type     = "SmtpRelay"
            url      = var.mail.url
            username = var.mail.username
            uses     = { mail = true, notifications = true }
          }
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
      ui = { ingress = { annotations = { "cert-manager.io/cluster-issuer" = local.cluster_issuer } } }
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
}

resource "helm_release" "lembos" {
  name       = local.release
  repository = var.chart.path == null ? "oci://ghcr.io/lembosproj/charts" : null
  chart      = coalesce(var.chart.path, "lembos")
  version    = var.chart.path == null ? var.chart.version : null
  namespace  = kubernetes_namespace_v1.lembos.metadata[0].name
  wait       = true
  timeout    = 900
  # A first install that timed out leaves a failed release behind; the next apply upgrades it rather than refusing
  # the name.
  upgrade_install = true

  values = [
    module.lembos.chart_values,
    yamlencode(local.install_values),
    file(local.values_file),
  ]

  # Everything the module makes, the services' databases among them; the Secrets it names; the issuer its ingresses
  # name and the controller that serves them; the roles its Worker builds with; and the ScaledObject's CRD, which the
  # chart refuses to render without.
  depends_on = [
    module.lembos,
    kubernetes_secret_v1.postgresql,
    kubernetes_secret_v1.redis,
    kubernetes_secret_v1.mail,
    helm_release.letsencrypt,
    helm_release.traefik,
    helm_release.keda,
    azurerm_role_assignment.worker,
  ]
}
