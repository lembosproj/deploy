# What the chart expects in the cluster: an ingress controller behind a load balancer, KEDA for the Worker's scaler,
# and a default StorageClass for the volumes its claims ask for.

# The module's traefik_values ask EKS Auto Mode for an internet-facing Network Load Balancer, which passes TCP through,
# so Traefik terminates TLS. Its IngressClass is the cluster's default, which the chart's ingresses use. HTTPS answers
# on var.https_port: 443, or another port where the platform is published on one. Plain HTTP answers on var.http_port
# only to redirect to HTTPS, since every ingress the chart makes is TLS only. Without it, it answered 404.
resource "helm_release" "traefik" {
  name       = "traefik"
  repository = "oci://ghcr.io/traefik/helm"
  chart      = "traefik"
  version    = "42.4.1"
  namespace  = kubernetes_namespace_v1.traefik.metadata[0].name
  wait       = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = compact([
    module.lembos.traefik_values,
    yamlencode({ ports = { websecure = { exposedPort = var.https_port } } }),
    local.letsencrypt ? null : yamlencode({
      tlsStore = { default = { defaultCertificate = { secretName = kubernetes_secret_v1.certificate[0].metadata[0].name } } }
    }),
    var.http_port == null ? yamlencode({ ports = { web = { expose = { default = false } } } }) : yamlencode({
      ports = {
        web = {
          exposedPort     = var.http_port
          allowACMEByPass = local.letsencrypt
          http            = { redirections = { entryPoint = { to = "websecure", scheme = "https", permanent = true } } }
        }
      }
    }),
  ])

  # Removed before the module, so its load balancer is deleted while the cluster that made it still runs.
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

# Auto Mode provisions EBS volumes through its own driver, which no StorageClass names until one is made: the default
# here, so the Worker's volume and Temporal's claims are given one.
resource "kubernetes_storage_class_v1" "default" {
  metadata {
    name        = "auto-ebs"
    annotations = { "storageclass.kubernetes.io/is-default-class" = "true" }
  }

  storage_provisioner    = "ebs.csi.eks.amazonaws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  reclaim_policy         = "Delete"

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }

  depends_on = [module.lembos]
}
