# What the chart expects in the cluster: an ingress controller behind a load balancer, KEDA for the Worker's scaler,
# and a default StorageClass for the volumes its claims ask for. Then, when asked for, a stack it reports to.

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

  lifecycle {
    # Here, not in the variable's validation: before 1.9 a validation may name only its own variable.
    precondition {
      condition     = var.http_port != null || var.certificate != null
      error_message = "http_port can be null only with a certificate given in certificate: Let's Encrypt asks over plain HTTP."
    }
  }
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
  # 15 minutes, not Helm's 5: pulling KEDA's images from ghcr.io has taken 8.
  timeout = 900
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

# ── Observability, when var.observability asks for it ──
#
# Where the platform reports to: two collectors gather the services' OTLP, the cluster's state, the kubelets' usage
# and Temporal's server metrics; Prometheus keeps the metrics and evaluates the chart's alerts, Tempo the traces, Loki
# the logs; Grafana shows all three with the chart's dashboards, at grafana.<domain>. Each store keeps a week on a
# volume of its own. An install that already runs a stack points the chart's global.otel at it instead.

locals {
  grafana_url = "https://grafana.${var.domain}${var.https_port == 443 ? "" : ":${var.https_port}"}"

  # The gateway collector, which every service exports to.
  otel_endpoint = "http://otel-gateway.observability:4317"

  # As labels on every series, so a dashboard can group by service and pod without joining target_info.
  promoted_attributes = [
    "service.name", "service.namespace", "service.instance.id", "deployment.environment.name", "k8s.namespace.name",
    "k8s.deployment.name", "k8s.pod.name", "k8s.container.name", "k8s.statefulset.name", "k8s.hpa.name",
    "k8s.node.name", "k8s.volume.name", "k8s.container.status.last_terminated_reason",
  ]

  # The chart's values that report to it, its dashboards and its alerts included.
  observability_values = {
    global            = { otel = { endpoint = local.otel_endpoint, protocol = "grpc" } }
    grafanaDashboards = { enabled = true }
    prometheusRules   = { enabled = true }
    temporal = {
      simple = {
        metrics = {
          enabled = true
          from    = [{ namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "observability" } } }]
        }
      }
    }
  }
}

resource "kubernetes_namespace_v1" "observability" {
  count = var.observability ? 1 : 0

  metadata {
    name = "observability"
  }

  depends_on = [module.lembos]
}

# Prometheus, its Operator, whose PrometheusRule the chart's alerts are, and Grafana. Prometheus takes metrics over OTLP
# from the gateway and by remote write from Tempo, so it scrapes nothing: the stack's own rules, exporters and
# Kubernetes scrapes are off, and with them the dashboards that read them. No Alertmanager: where an alert goes is the
# install's own choice.
resource "helm_release" "prometheus" {
  count = var.observability ? 1 : 0

  name       = "prometheus"
  repository = "oci://ghcr.io/prometheus-community/charts"
  chart      = "kube-prometheus-stack"
  version    = "94.5.0"
  namespace  = kubernetes_namespace_v1.observability[0].metadata[0].name
  wait       = true
  timeout    = 900
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [yamlencode({
    fullnameOverride          = "prometheus"
    defaultRules              = { create = false }
    alertmanager              = { enabled = false }
    nodeExporter              = { enabled = false }
    kubeStateMetrics          = { enabled = false }
    kubernetesServiceMonitors = { enabled = false }
    prometheus = {
      prometheusSpec = {
        enableOTLPReceiver        = true
        enableRemoteWriteReceiver = true
        enableFeatures            = ["exemplar-storage"]
        otlp                      = { promoteResourceAttributes = local.promoted_attributes, keepIdentifyingResourceAttributes = true }
        # A batch can arrive late from the collector; out of order by a few minutes is normal, not an error.
        tsdb                                    = { outOfOrderTimeWindow = "10m" }
        retention                               = "7d"
        ruleSelectorNilUsesHelmValues           = false
        ruleNamespaceSelector                   = {}
        serviceMonitorSelectorNilUsesHelmValues = false
        resources                               = { requests = { cpu = "100m", memory = "512Mi" }, limits = { memory = "2Gi" } }
        storageSpec = {
          volumeClaimTemplate = {
            spec = { accessModes = ["ReadWriteOnce"], resources = { requests = { storage = "20Gi" } } }
          }
        }
      }
    }
    grafana = {
      defaultDashboardsEnabled = false
      ingress = merge(local.issued, {
        enabled = true
        hosts   = ["grafana.${var.domain}"]
        tls     = [merge({ hosts = ["grafana.${var.domain}"] }, local.letsencrypt ? { secretName = "grafana-tls" } : {})]
      })
      "grafana.ini" = {
        server     = { root_url = local.grafana_url }
        dashboards = { default_home_dashboard_path = "/tmp/dashboards/Lembos/lembos-platform.json" }
      }
      sidecar = {
        # The chart's ConfigMaps, in the release's namespace, filed under the folder each names.
        dashboards = { folderAnnotation = "grafana_folder", provider = { foldersFromFilesStructure = true } }
        datasources = {
          # The services export metrics every 60 seconds, so a rate needs a window of several minutes to hold two
          # samples; Grafana sizes $__rate_interval from this.
          defaultDatasourceScrapeInterval = "60s"
          exemplarTraceIdDestinations     = { datasourceUid = "tempo", traceIdLabelName = "trace_id" }
          alertmanager                    = { enabled = false }
        }
      }
      # The three stores linked to each other: a trace opens its logs and its service's metrics, and a log line opens
      # its trace.
      additionalDataSources = [
        {
          name = "Tempo", uid = "tempo", type = "tempo", url = "http://tempo:3200"
          jsonData = {
            serviceMap      = { datasourceUid = "prometheus" }
            nodeGraph       = { enabled = true }
            tracesToLogsV2  = { datasourceUid = "loki", filterByTraceID = true, spanStartTimeShift = "-5m", spanEndTimeShift = "5m" }
            tracesToMetrics = { datasourceUid = "prometheus" }
            lokiSearch      = { datasourceUid = "loki" }
          }
        },
        {
          name = "Loki", uid = "loki", type = "loki", url = "http://loki:3100"
          jsonData = {
            derivedFields = [{
              name = "Trace", matcherType = "label", matcherRegex = "trace_id", datasourceUid = "tempo"
              url  = "$${__value.raw}", urlDisplayLabel = "View trace"
            }]
          }
        },
      ]
    }
  })]

  # Its ingress is served by Traefik, certified by the issuer when Let's Encrypt is in use, on a volume of the default
  # StorageClass.
  depends_on = [helm_release.traefik, helm_release.letsencrypt, kubernetes_storage_class_v1.default]
}

# Loki in one process, on its own volume, taking logs over OTLP. Structured metadata carries each record's trace and
# span ids, which is what links a log line to its trace.
resource "helm_release" "loki" {
  count = var.observability ? 1 : 0

  name       = "loki"
  repository = "oci://ghcr.io/grafana-community/helm-charts"
  chart      = "loki"
  version    = "21.6.6"
  namespace  = kubernetes_namespace_v1.observability[0].metadata[0].name
  wait       = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [yamlencode({
    fullnameOverride = "loki"
    deploymentMode   = "Monolithic"
    loki = {
      auth_enabled = false
      commonConfig = { replication_factor = 1 }
      storage      = { type = "filesystem" }
      schemaConfig = {
        configs = [{
          from  = "2024-01-01", store = "tsdb", object_store = "filesystem", schema = "v13"
          index = { prefix = "index_", period = "24h" }
        }]
      }
      limits_config    = { allow_structured_metadata = true, volume_enabled = true, retention_period = "168h" }
      compactor        = { retention_enabled = true, delete_request_store = "filesystem" }
      pattern_ingester = { enabled = true }
    }
    singleBinary = {
      replicas    = 1
      persistence = { size = "10Gi" }
      resources   = { requests = { cpu = "100m", memory = "256Mi" }, limits = { memory = "1Gi" } }
    }
    # The scalable targets, caches, gateway, canary and test of a larger Loki.
    read         = { replicas = 0 }
    write        = { replicas = 0 }
    backend      = { replicas = 0 }
    chunksCache  = { enabled = false }
    resultsCache = { enabled = false }
    gateway      = { enabled = false }
    lokiCanary   = { enabled = false }
    test         = { enabled = false }
  })]

  depends_on = [kubernetes_storage_class_v1.default]
}

# Tempo in one process, on its own volume. Its metrics generator turns spans into the service graph and the request
# rate, error and duration series, written to Prometheus: what Grafana draws the service map from.
resource "helm_release" "tempo" {
  count = var.observability ? 1 : 0

  name       = "tempo"
  repository = "oci://ghcr.io/grafana-community/helm-charts"
  chart      = "tempo"
  version    = "3.2.1"
  namespace  = kubernetes_namespace_v1.observability[0].metadata[0].name
  wait       = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [yamlencode({
    fullnameOverride = "tempo"
    tempo = {
      reportingEnabled = false
      retention        = "168h"
      metricsGenerator = {
        enabled = true
        storage = {
          path         = "/var/tempo/generator/wal"
          remote_write = [{ url = "http://prometheus-operated:9090/api/v1/write", send_exemplars = true }]
        }
      }
      overrides = { defaults = { metrics_generator = { processors = ["service-graphs", "span-metrics"] } } }
      resources = { requests = { cpu = "100m", memory = "256Mi" }, limits = { memory = "1Gi" } }
    }
    persistence = { enabled = true, size = "10Gi" }
  })]

  depends_on = [helm_release.prometheus, kubernetes_storage_class_v1.default]
}

# The kubelet's usage of each pod, container and volume, from every node: a collector per node, sending to the gateway.
resource "helm_release" "otel_node" {
  count = var.observability ? 1 : 0

  name       = "otel-node"
  repository = "oci://ghcr.io/open-telemetry/opentelemetry-helm-charts"
  chart      = "opentelemetry-collector"
  version    = "0.184.3"
  namespace  = kubernetes_namespace_v1.observability[0].metadata[0].name
  wait       = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [yamlencode({
    fullnameOverride = "otel-node"
    mode             = "daemonset"
    image            = { repository = "otel/opentelemetry-collector-k8s" }
    presets          = { kubeletMetrics = { enabled = true }, kubernetesAttributes = { enabled = true } }
    ports = {
      for port in ["otlp", "otlp-http", "jaeger-compact", "jaeger-thrift", "jaeger-grpc", "zipkin"] : port => { enabled = false }
    }
    config = {
      receivers = {
        otlp       = null
        jaeger     = null
        zipkin     = null
        prometheus = null
        # Auto Mode's kubelets serve a certificate the cluster's CA does not sign.
        kubeletstats = { insecure_skip_verify = true, collection_interval = "30s", metric_groups = ["node", "pod", "container", "volume"] }
      }
      processors = {
        # The pod's place in the cluster only: the preset would also make a service.name up from the pod's labels,
        # which the services' own series carry already, and rightly.
        k8s_attributes = {
          extract = {
            otel_annotations = false
            metadata         = ["k8s.namespace.name", "k8s.pod.name", "k8s.deployment.name", "k8s.statefulset.name", "k8s.daemonset.name", "k8s.node.name"]
          }
        }
      }
      exporters = { otlp = { endpoint = "otel-gateway:4317", tls = { insecure = true } } }
      service = {
        pipelines = {
          logs    = null
          traces  = null
          metrics = { receivers = ["kubeletstats"], processors = ["memory_limiter", "batch"], exporters = ["otlp"] }
        }
      }
    }
    resources = { requests = { cpu = "50m", memory = "64Mi" }, limits = { memory = "256Mi" } }
  })]

  depends_on = [helm_release.otel_gateway]
}

# The gateway: the services' OTLP, the cluster's own state, and Temporal's server metrics, each signal to its store.
resource "helm_release" "otel_gateway" {
  count = var.observability ? 1 : 0

  name       = "otel-gateway"
  repository = "oci://ghcr.io/open-telemetry/opentelemetry-helm-charts"
  chart      = "opentelemetry-collector"
  version    = "0.184.3"
  namespace  = kubernetes_namespace_v1.observability[0].metadata[0].name
  wait       = true
  # An apply cut short may have installed it without recording it; the next apply takes it over.
  upgrade_install = true

  values = [yamlencode({
    fullnameOverride = "otel-gateway"
    mode             = "deployment"
    image            = { repository = "otel/opentelemetry-collector-contrib" }
    presets          = { clusterMetrics = { enabled = true } }
    ports = {
      for port in ["jaeger-compact", "jaeger-thrift", "jaeger-grpc", "zipkin"] : port => { enabled = false }
    }
    config = {
      receivers = {
        jaeger = null
        zipkin = null
        # What each container's last run ended as, on its series: OOMKilled tells a memory limit from a crash.
        k8s_cluster = { resource_attributes = { "k8s.container.status.last_terminated_reason" = { enabled = true } } }
        prometheus = {
          config = {
            scrape_configs = [{
              job_name        = "temporal"
              scrape_interval = "15s"
              static_configs  = [{ targets = ["${local.release}-temporal-metrics.${local.namespace}:8000"] }]
            }]
          }
        }
      }
      processors = {
        # The cluster receiver's metrics name a pod; this adds the Deployment it belongs to, which the services already
        # state about themselves. Matched by the pod's name alone: the preset's match by connection would give the
        # node collector's own pod to every series it forwards without one.
        k8s_attributes = {
          passthrough     = false
          pod_association = [{ sources = [{ from = "resource_attribute", name = "k8s.pod.name" }, { from = "resource_attribute", name = "k8s.namespace.name" }] }]
          extract         = { metadata = ["k8s.deployment.name", "k8s.statefulset.name", "k8s.node.name"] }
        }
      }
      exporters = {
        "otlp/tempo"          = { endpoint = "tempo:4317", tls = { insecure = true } }
        "otlphttp/loki"       = { endpoint = "http://loki:3100/otlp" }
        "otlphttp/prometheus" = { endpoint = "http://prometheus-operated:9090/api/v1/otlp" }
      }
      service = {
        pipelines = {
          traces  = { receivers = ["otlp"], processors = ["memory_limiter", "batch"], exporters = ["otlp/tempo"] }
          metrics = { receivers = ["otlp", "prometheus"], processors = ["memory_limiter", "k8s_attributes", "batch"], exporters = ["otlphttp/prometheus"] }
          logs    = { receivers = ["otlp"], processors = ["memory_limiter", "batch"], exporters = ["otlphttp/loki"] }
        }
      }
    }
    resources = { requests = { cpu = "100m", memory = "128Mi" }, limits = { memory = "512Mi" } }
  })]

  depends_on = [helm_release.prometheus, helm_release.loki, helm_release.tempo]
}
