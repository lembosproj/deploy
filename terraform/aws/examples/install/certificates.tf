# How the ingress gets its certificate. By default cert-manager and a Let's Encrypt ClusterIssuer, which the chart's
# ingresses name; the issuer is a chart of its own, so Helm applies it after cert-manager's CRDs exist, which a
# kubernetes_manifest could not wait for in the same plan. Where var.certificate gives one, as for a domain Let's
# Encrypt cannot reach, Traefik serves it as its default instead, and neither is installed.

locals {
  cluster_issuer = "letsencrypt"
  letsencrypt    = var.certificate == null
}

resource "helm_release" "cert_manager" {
  count            = local.letsencrypt ? 1 : 0
  name             = "cert-manager"
  repository       = "oci://quay.io/jetstack/charts"
  chart            = "cert-manager"
  version          = "v1.21.3"
  namespace        = "cert-manager"
  create_namespace = true
  wait             = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  set = [{
    name  = "crds.enabled"
    value = "true"
  }]

  # Removed before the cluster, while something can still remove it.
  depends_on = [module.lembos]
}

# HTTP-01 through Traefik: a certificate is issued once Traefik serves the domain and its DNS points there.
resource "helm_release" "letsencrypt" {
  count     = local.letsencrypt ? 1 : 0
  name      = local.cluster_issuer
  chart     = "${path.module}/letsencrypt"
  namespace = "cert-manager"

  values = [yamlencode({
    name             = local.cluster_issuer
    email            = var.acme_email
    ingressClassName = "traefik"
  })]

  depends_on = [helm_release.cert_manager]
}

# The given certificate, in Traefik's namespace, as its default for every host it serves.
resource "kubernetes_namespace_v1" "traefik" {
  metadata {
    name = "traefik"
  }

  depends_on = [module.lembos]
}

resource "kubernetes_secret_v1" "certificate" {
  count = local.letsencrypt ? 0 : 1
  type  = "kubernetes.io/tls"

  metadata {
    name      = "default-certificate"
    namespace = kubernetes_namespace_v1.traefik.metadata[0].name
  }

  data = {
    "tls.crt" = var.certificate.certificate
    "tls.key" = var.certificate.private_key
  }
}
