// Lembos installed in an emulated AWS account. Floci is the account. lembos-install applies
// terraform/aws/examples/install to it, the same way a person installs Lembos in a real account.

var builder = DistributedApplication.CreateBuilder(args);

var repository = Path.GetFullPath(Path.Combine(builder.AppHostDirectory, "..", ".."));

// The developer certificate covers *.dev.localhost, and `aspire certs trust` makes the browser trust it.
const string domain = "dev.localhost";

// The platform's HTTPS port. Floci already uses 443 for AWS's names. Must match https_port in terraform.tfvars.
const int ingressHttps = 4433;
var published = $"{domain}:{ingressHttps}";

// Where the workloads' own services answer, such as http://order-api-default.sandbox.northwind.dev.localhost:4480. Each
// Ingress's load balancer listens on Floci's port 80 and picks the cluster by host.
const int servicesHttp = 4480;

// Floci's default region, so its UI shows what the install builds. Must match the install's region.
const string region = "eu-west-1";

var mailpit = builder.AddMailPit("mailpit")
    .WithImageTag("v1.22.3")
    .WithLifetime(ContainerLifetime.Persistent);

// The images every cluster pulls, cached across lab resets (ImageCache.cs).
builder.AddImageCaches();

// ── The account ──
//
// Floci runs EKS clusters, databases and caches as real containers. It answers AWS's own names (*.amazonaws.com), so
// nothing needs an endpoint setting.
//
// The same host name as the platform's app host, which the sample data's AWS accounts point at.
const string flociHost = "floci-aws-lembos." + domain;

var floci = builder.AddFlociAws("floci-aws", 4566, defaultRegion: region)
    .WithImageTag("2.8.0")
    .WithLifetime(ContainerLifetime.Persistent)
    .WithDockerSocket()
    // Floci's own CA, not the developer certificate: only Floci's covers AWS's names, such as
    // <bucket>.s3.<region>.amazonaws.com.
    .WithoutHttpsCertificate()
    .WithEnvironment("FLOCI_TLS_ENABLED", "true")
    .WithEnvironment("FLOCI_DNS_SPOOF_AWS_ENDPOINTS", "true")
    // The account survives a restart. Deleting a resource also deletes its volumes.
    .WithVolume("lembos-deploy-floci", "/app/data")
    .WithEnvironment("FLOCI_STORAGE_MODE", "persistent")
    .WithEnvironment("FLOCI_STORAGE_PERSISTENT_PATH", "/app/data")
    .WithEnvironment("FLOCI_STORAGE_PRUNE_VOLUMES_ON_DELETE", "true")
    // Floci turns on IRSA only when its certificate names its host.
    .WithEnvironment("FLOCI_HOSTNAME", flociHost)
    // Every *.dev.localhost name points at Floci, where its load balancers listen. The install's private zone says the
    // same, but Floci's DNS ignores zones under .localhost.
    .WithEnvironment("FLOCI_DNS_EXTRA_SUFFIXES", domain)
    // Every container reaches a cluster's API at the Docker host's address, which Floci puts in the cluster's
    // certificate.
    .WithEnvironment("FLOCI_SERVICES_EKS_ENDPOINT_HOST", "172.17.0.1")
    // Floci publishes a cluster's API only as widely as its own port, which Aspire publishes on 127.0.0.1, and
    // containers can't reach that. 172.17.0.1 alone would cut this machine off, and scripts/lab-env.sh and the
    // walkthrough reach the API from here, so every interface, as before Floci 2.7.0. Floci refuses any address but
    // loopback without the second setting. Floci's own port 443 serves a cluster's API by name instead
    // (FLOCI_SERVICES_EKS_REPORT_ENDPOINT_NAME), but only where the cluster has public access, which the sample's
    // production clusters do not.
    .WithEnvironment("FLOCI_DOCKER_PUBLISHED_PORT_BIND_ADDRESS", "0.0.0.0")
    .WithEnvironment("FLOCI_SECURITY_ALLOW_UNSAFE_NETWORK_EXPOSURE", "true")
    // Pods take addresses in their cluster's VPC, as with the VPC CNI on EKS. On k3s's own pod network a load balancer
    // reaches only NodePorts, and the sample's Ingresses are backed by ClusterIP Services, so none of them answered.
    .WithEnvironment("FLOCI_SERVICES_EKS_VPC_POD_NETWORK", "true")
    // The load balancer in front of Traefik. Not proxied: the browser and the services must use the same origin.
    .WithEndpoint(port: ingressHttps, targetPort: ingressHttps, name: "ingress-https", scheme: "tcp", isProxied: false)
    .WithEndpoint(port: servicesHttp, targetPort: 80, name: "services-http", scheme: "http", isProxied: false)
    // The platform's addresses, on the resource that keeps running: the install exits once it has applied.
    .WithUrl($"https://portal.{published}", "Portal")
    .WithUrl($"https://identity.{published}", "Identity")
    .WithUrl($"https://orchestrator.{published}/graphql", "GraphQL")
    .WithUrl($"https://temporal.{published}", "Temporal UI")
    .WithUrl($"https://grafana.{published}", "Grafana")
    .WithQuickstartRole()
    // The console on a fixed port, so its address stays the same between starts.
    .WithFlociUI(config => config.WithIconName("WebAsset", IconVariant.Regular)
        .WithEndpoint("http", endpoint => endpoint.Port = 4500)
        .WithLifetime(ContainerLifetime.Persistent));

// ── The install ──
//
// Applies on every start, then exits. A later start finds nothing to change. The state is in the account's S3.

// Shown in the dashboard and kept in user secrets. Identity uses it only when it creates the administrator.
var adminPassword = builder.AddParameter("admin-password",
        new GenerateParameterDefault { MinLength = 24, MinLower = 1, MinUpper = 1, MinNumeric = 1, MinSpecial = 1 },
        secret: true, persist: true)
    .WithDescription("The password of admin@dev.localhost, the Portal's first administrator.");

builder.AddDockerfile("lembos-install", Path.Combine(builder.AppHostDirectory, "lembos-install"))
    .WithBindMount(repository, "/deploy", isReadOnly: true)
    .WithBindMount(Path.Combine(builder.AppHostDirectory, "lembos-install"), "/settings", isReadOnly: true)
    .WithBindMount(Path.Combine(builder.AppHostDirectory, "values.aspire.yaml"), "/values/values.aspire.yaml", isReadOnly: true)
    // Terraform's providers, kept between starts.
    .WithVolume("lembos-deploy-install", "/lab")
    .WithEnvironment("AWS_REGION", region)
    .WithEnvironment("LAB_ROLE_ARN", QuickstartAwsRole.Arn)
    .WithEnvironment("LAB_ADMIN_PASSWORD", adminPassword)
    // Traefik serves the developer certificate, so run.sh passes it to the install.
    .WithHttpsDeveloperCertificate()
    .WithHttpsCertificateConfiguration(context =>
    {
        context.EnvironmentVariables["CERTIFICATE_PATH"] = context.CertificatePath;
        context.EnvironmentVariables["CERTIFICATE_KEY_PATH"] = context.KeyPath;
        return Task.CompletedTask;
    })
    .WithEntrypoint("sh")
    .WithArgs("/settings/run.sh")
    .WaitFor(floci)
    .WaitFor(mailpit);

builder.Build().Run();
