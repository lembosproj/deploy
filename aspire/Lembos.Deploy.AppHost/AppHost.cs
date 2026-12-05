// Lembos on a local k3s: this repository's chart, the platform's published images at its appVersion, with
// PostgreSQL, Redis and MailPit beside the cluster as Aspire resources — the chart's `external` dependency modes —
// and Temporal in the cluster, as the chart's simple mode runs it. An OpenTelemetry pipeline into Grafana observes
// it the way a production install would be. The chart's values are values.aspire.yaml.

var builder = DistributedApplication.CreateBuilder(args);

var chartDirectory = Path.GetFullPath(Path.Combine(builder.AppHostDirectory, "..", "..", "charts", "lembos"));

// The ASP.NET Core developer certificate — which `aspire certs trust` has the machine trust — carries
// *.dev.localhost, so every published host is under it and the browser trusts what answers.
const string domain = "dev.localhost";

// Traefik answers on these rather than 443 and 80, so the quickstart leaves those to whatever else a laptop runs.
// values.aspire.yaml names the HTTPS one as the public port, and traefik-ports.yaml gives Traefik both.
const int IngressHttps = 9433;
const int IngressHttp = 9080;
var published = $"{domain}:{IngressHttps}";

// ── Dependencies, outside the cluster ──
//
// Persistent, like the cluster: the data outlives the app host. Passwords are persisted in user secrets, because
// the data volumes keep the ones the servers were initialised with.

var postgresPassword = builder.AddParameter("postgres-password",
    new GenerateParameterDefault { MinLength = 24, Special = false }, secret: true, persist: true);

// A major the chart's own PostgreSQL does not run, so the quickstart proves a second one as the external server an
// installation brings (the platform's docs/compatibility.md). Pinned, because a data volume cannot follow a default
// down a major, nor quietly up one.
var postgres = builder.AddPostgres("postgres", password: postgresPassword)
    .WithImageTag("18.3")
    .WithDataVolume()
    .WithLifetime(ContainerLifetime.Persistent);

// The chart's postgresql.databases. Its own PostgreSQL creates them at first start; an external server is
// expected to have them, so Aspire creates them here. Temporal creates its own two.
postgres.AddDatabase("identity");
postgres.AddDatabase("orchestrator");

var redisPassword = builder.AddParameter("redis-password",
    new GenerateParameterDefault { MinLength = 24, Special = false }, secret: true, persist: true);

// Plain TCP: the developer certificate does not name `redis`, which is what the pods connect to. A version the
// chart's own Redis does not run, for the reason PostgreSQL's is.
var redis = builder.AddRedis("redis", password: redisPassword)
    .WithImageTag("8.6")
    .WithoutHttpsCertificate()
    .WithDataVolume()
    .WithLifetime(ContainerLifetime.Persistent);

var mailpit = builder.AddMailPit("mailpit")
    .WithImageTag("v1.22.3")
    .WithLifetime(ContainerLifetime.Persistent);

// ── The cloud, emulated ──
//
// An AWS account for the walkthrough to build in: Floci, an emulator whose EKS clusters are real k3s containers it
// starts through the Docker socket. Pods reach it as floci-aws.dev.localhost, a name the developer certificate
// carries; Floci is told the name too, or it reads its first label as an S3 bucket.
const string flociHost = "floci-aws." + domain;

var floci = builder.AddFlociAws("floci-aws", 4566)
    .WithImageTag("2.6.0")
    .WithLifetime(ContainerLifetime.Persistent)
    .WithHttpsDeveloperCertificate()
    .WithDockerSocket()
    // What the walkthrough builds outlives a restart, as the platform's record of it does: Floci keeps its state on
    // a volume, and brings its clusters back on their ports. What a teardown deletes takes its volumes with it.
    .WithVolume("lembos-deploy-floci", "/app/data")
    .WithEnvironment("FLOCI_STORAGE_MODE", "persistent")
    .WithEnvironment("FLOCI_STORAGE_PERSISTENT_PATH", "/app/data")
    .WithEnvironment("FLOCI_STORAGE_PRUNE_VOLUMES_ON_DELETE", "true")
    .WithEnvironment("FLOCI_DNS_EXTRA_SUFFIXES", flociHost)
    // An EKS cluster's API is published on a port of the Docker host. Docker's default bridge gateway is that host as
    // seen from any container, the cluster's pods included, and Floci writes the address into the cluster's
    // certificate, so the platform reaches every cluster it builds and verifies it.
    .WithEnvironment("FLOCI_SERVICES_EKS_ENDPOINT_HOST", "172.17.0.1")
    .WithQuickstartRole();

// ── The cluster ──

var cluster = builder.AddK3sCluster("k3s", apiServerPort: 16443)
    .WithDataVolume()
    .WithLifetime(ContainerLifetime.Persistent)
    // The service load balancer is what binds Traefik — and Temporal's metrics Service — to the node's ports,
    // and the metrics server is what the Worker's autoscaler reads; the integration starts without both.
    .WithEnabledComponent("servicelb")
    .WithEnabledComponent("metrics-server")
    // Traefik answers on its two ports inside the node, published as they are rather than proxied onto other
    // ports: the issuer every service validates is identity.dev.localhost:9433, so the browser has to use exactly
    // that origin.
    .WithEndpoint(port: IngressHttp, targetPort: IngressHttp, name: "ingress-http", scheme: "tcp", isProxied: false)
    .WithEndpoint(port: IngressHttps, targetPort: IngressHttps, name: "ingress-https", scheme: "tcp", isProxied: false)
    // Traefik's ports, which k3s reads from its manifests folder.
    .WithBindMount(Path.Combine(builder.AppHostDirectory, "traefik-ports.yaml"),
        "/var/lib/rancher/k3s/server/manifests/traefik-ports.yaml", isReadOnly: true)
    // Inside the cluster *.dev.localhost would resolve to each pod's own loopback, but the services reach
    // Identity at its public origin — the token issuer — so the names go to Traefik instead.
    // Anchored, so a name the pods' search list lengthens (floci-aws.dev.localhost.default.svc.cluster.local) is not
    // sent to Traefik, and the plain name reaches a host alias of its own.
    .WithCoreDnsCustomization("lembos.override",
        @"rewrite name regex ^(.*\.)?dev\.localhost\.$ traefik.kube-system.svc.cluster.local. answer auto")
    // Traefik serves the developer certificate, and the release's namespace gets it as the TLS Secret
    // aspire-developer-certificate, which values.aspire.yaml has the services trust.
    .WithIngressDeveloperCertificate()
    .WithUrl($"https://portal.{published}", "Portal")
    .WithUrl($"https://identity.{published}", "Identity")
    .WithUrl($"https://orchestrator.{published}/graphql", "GraphQL")
    .WithUrl($"https://temporal.{published}", "Temporal UI");

// ── Observability, outside the cluster ──
//
// What a production install ships telemetry to: a collector, Tempo for traces, Loki for logs, Prometheus for
// metrics, and Grafana over all three. The services export OTLP straight to the collector, carrying their own
// Kubernetes attributes; the collector reads the cluster's and the kubelet's metrics through the API server
// and scrapes Temporal's.

var observability = Path.Combine(builder.AppHostDirectory, "observability");

var prometheus = builder.AddContainer("prometheus", "prom/prometheus", "v3.15.0")
    .WithBindMount(Path.Combine(observability, "prometheus.yaml"), "/etc/prometheus/prometheus.yaml", isReadOnly: true)
    .WithArgs(
        "--config.file=/etc/prometheus/prometheus.yaml",
        "--storage.tsdb.path=/prometheus",
        // OTLP from the collector, and remote write from Tempo's metrics generator.
        "--web.enable-otlp-receiver",
        "--web.enable-remote-write-receiver",
        "--enable-feature=exemplar-storage",
        // For prometheus-rules, which asks it to read the chart's alerts again after writing them.
        "--web.enable-lifecycle")
    .WithVolume("lembos-deploy-prometheus", "/prometheus")
    .WithVolume("lembos-deploy-prometheus-rules", "/etc/prometheus/rules")
    .WithHttpEndpoint(targetPort: 9090, name: "http")
    .WithLifetime(ContainerLifetime.Persistent);

// The chart's alerts, evaluated as a Prometheus without the Operator evaluates them: the PrometheusRule rendered
// from this directory with the same values the release is installed with, its spec — Prometheus's own rule-file
// format — written where Prometheus reads rule files, and Prometheus told to reload. Every start renders the chart as
// it now is, as the `lembos` release does. The cluster has no Operator, so the release itself leaves them off.
builder.AddContainer("prometheus-rules", "alpine/helm", "4.3.0")
    .WithBindMount(chartDirectory, "/chart", isReadOnly: true)
    .WithBindMount(Path.Combine(builder.AppHostDirectory, "values.aspire.yaml"), "/values.aspire.yaml", isReadOnly: true)
    .WithVolume("lembos-deploy-prometheus-rules", "/rules")
    .WithEntrypoint("sh")
    .WithArgs("-c", """
        set -eo pipefail
        helm template lembos /chart --namespace lembos -f /values.aspire.yaml \
          --set prometheusRules.enabled=true --api-versions monitoring.coreos.com/v1/PrometheusRule \
          --set-string postgresql.external.password=unused --set-string redis.external.password=unused \
          --show-only templates/prometheus-rules.yaml | sed '1,/^spec:/d; s/^  //' > /rules/lembos.yaml
        wget -q -O /dev/null --post-data= http://prometheus:9090/-/reload
        """)
    .WaitFor(prometheus);

var loki = builder.AddContainer("loki", "grafana/loki", "3.6.18")
    .WithBindMount(Path.Combine(observability, "loki.yaml"), "/etc/loki/loki.yaml", isReadOnly: true)
    .WithArgs("-config.file=/etc/loki/loki.yaml")
    .WithVolume("lembos-deploy-loki", "/loki")
    .WithHttpEndpoint(targetPort: 3100, name: "http")
    .WithLifetime(ContainerLifetime.Persistent);

var tempo = builder.AddContainer("tempo", "grafana/tempo", "2.9.5")
    .WithBindMount(Path.Combine(observability, "tempo.yaml"), "/etc/tempo/tempo.yaml", isReadOnly: true)
    .WithArgs("-config.file=/etc/tempo/tempo.yaml")
    .WithVolume("lembos-deploy-tempo", "/var/tempo")
    // The image runs as an unprivileged user that cannot write to a freshly created volume.
    .WithContainerRuntimeArgs("--user", "0")
    .WithHttpEndpoint(targetPort: 3200, name: "http")
    .WithLifetime(ContainerLifetime.Persistent)
    .WaitFor(prometheus);

var otelCollector = builder.AddContainer("otel-collector", "otel/opentelemetry-collector-contrib", "0.163.1")
    .WithBindMount(Path.Combine(observability, "otel-collector.yaml"), "/etc/otelcol-contrib/config.yaml", isReadOnly: true)
    .WithEndpoint(targetPort: 4317, name: "grpc", scheme: "tcp")
    .WithEndpoint(targetPort: 4318, name: "http", scheme: "http")
    // The cluster's kubeconfig, for the k8s_cluster and kubeletstats receivers and the k8sattributes processor.
    .WithReference(cluster)
    .WithEnvironment("K8S_NODE_NAME", cluster.Resource.Name)
    .WithLifetime(ContainerLifetime.Persistent)
    .WaitFor(cluster)
    .WaitFor(prometheus)
    .WaitFor(loki)
    .WaitFor(tempo);

builder.AddContainer("grafana", "grafana/grafana", "13.2.4")
    .WithBindMount(Path.Combine(observability, "grafana", "provisioning"), "/etc/grafana/provisioning", isReadOnly: true)
    // The chart's own dashboards, the ones it ships for any Grafana.
    .WithBindMount(Path.Combine(chartDirectory, "dashboards"), "/var/lib/grafana/dashboards", isReadOnly: true)
    // A local tool on a loopback port: no sign-in, so the dashboards are one click from the Aspire dashboard.
    .WithEnvironment("GF_AUTH_ANONYMOUS_ENABLED", "true")
    .WithEnvironment("GF_AUTH_ANONYMOUS_ORG_ROLE", "Admin")
    .WithEnvironment("GF_AUTH_DISABLE_LOGIN_FORM", "true")
    .WithEnvironment("GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH", "/var/lib/grafana/dashboards/lembos-platform.json")
    .WithHttpEndpoint(port: 3000, targetPort: 3000, name: "http")
    .WithLifetime(ContainerLifetime.Persistent)
    .WaitFor(prometheus)
    .WaitFor(loki)
    .WaitFor(tempo);

// Pods resolve these by their resource names, and reach them on their container ports.
cluster
    .WithHostAlias(postgres)
    .WithHostAlias(redis)
    .WithHostAlias(mailpit)
    .WithHostAlias(floci, flociHost)
    .WithHostAlias(otelCollector);

// ── The release ──

cluster.AddHelmRelease("lembos", chartDirectory, @namespace: "lembos")
    .WithHelmValuesFile("values.aspire.yaml")
    .WithHelmValue("postgresql.external.password", postgresPassword)
    .WithHelmValue("redis.external.password", redisPassword);

builder.Build().Run();
