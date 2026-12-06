# cert-manager and the Let's Encrypt ClusterIssuer the chart's ingresses name. The issuer is a chart of its own, so
# Helm applies it after cert-manager's CRDs exist, which a kubernetes_manifest could not wait for in the same plan.

locals {
  cluster_issuer = "letsencrypt"
}

resource "helm_release" "cert_manager" {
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
