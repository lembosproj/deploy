# What the chart expects in the cluster: an ingress controller on the module's fixed address, and KEDA for the Worker's
# scaler.

# The module's traefik_values give its Service the ingress address. Local keeps the client's address for the
# platform's forwarded headers. Its IngressClass is the cluster's default, which the chart's ingresses use.
resource "helm_release" "traefik" {
  name             = "traefik"
  repository       = "oci://ghcr.io/traefik/helm"
  chart            = "traefik"
  version          = "42.4.1"
  namespace        = "traefik"
  create_namespace = true
  wait             = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [
    module.lembos.traefik_values,
    yamlencode({ service = { spec = { externalTrafficPolicy = "Local" } } }),
  ]

  # Removed before the module, so its load balancer lets go of the ingress address before the address is deleted.
  depends_on = [module.lembos]
}

# In the namespace and with the labels the chart's network policy admits for KEDA's operator.
resource "helm_release" "keda" {
  name             = "keda"
  repository       = "https://kedacore.github.io/charts"
  chart            = "keda"
  version          = "2.21.1"
  namespace        = "keda"
  create_namespace = true
  wait             = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  depends_on = [module.lembos]
}
