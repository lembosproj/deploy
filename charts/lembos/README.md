# Lembos Helm chart

Installs Lembos — Identity, the Orchestrator, the Portal and the platform Worker — with PostgreSQL, Redis and
Temporal each simple, highly available, or supplied as external services.

```shell
helm upgrade --install lembos oci://ghcr.io/lembosproj/charts/lembos \
  --namespace lembos --create-namespace \
  --set global.domain=idp.example.com \
  --set 'global.forwardedHeaders.knownNetworks={10.244.0.0/16}' \
  --set platform.integrations.credentials.mail.type=SmtpRelay \
  --set platform.integrations.credentials.mail.url=smtp://relay.example.com:587 \
  --set platform.integrations.credentials.mail.username=lembos@example.com \
  --set platform.integrations.credentials.mail.uses.mail=true \
  --set platform.integrations.credentials.mail.uses.notifications=true \
  --set secrets.credentials.mail.secret=<relay password>
```

That installs the latest release. Add `--version` to pin one: the
[releases](https://github.com/lembosproj/deploy/releases) list each, with the platform release it installs.

From a checkout of this repository, fetch the dependencies first:

```shell
helm repo add dandydeveloper https://dandydeveloper.github.io/charts
helm repo add temporal https://go.temporal.io/helm-charts
helm dependency build charts/lembos
```

Then run the command above with `charts/lembos` in place of the `oci://` reference.

The domain's default, `lembos.example.com`, is a placeholder to replace. Two values have no default at all, and
outside Development the chart refuses to render without them.

**Where the ingress controller runs**, in `global.forwardedHeaders`. The services take the X-Forwarded-* headers only
from there, because those headers set the client address that Identity rate-limits by and that an audit entry records.
Name the pod CIDR the controller runs in, or its fixed addresses. `10.244.0.0/16` above is a common pod CIDR; use your
cluster's. [Publishing](#publishing) says more.

**The mail relay.** A platform that cannot send an invitation or a password reset cannot let anybody in. A test install
can set `mailpit.enabled` instead, which catches the mail. The relay is an installation credential of type `SmtpRelay`
marked `uses.mail`, and only one may be; its secret is its login's password (`secrets.credentials.<name>`). Outside
Development the chart refuses a relay that is not encrypted or takes no login, because every invitation and reset
carries a link that works as a credential: STARTTLS is the default, and `security: Tls` or an `smtps://` url gives TLS
from the first byte. Marked `uses.notifications` too, the relay also offers people email as a notification channel.

## Prerequisites

| When                                         | Needs                                                                          | Checked by the chart |
|----------------------------------------------|--------------------------------------------------------------------------------|----------------------|
| Always                                       | Kubernetes 1.27+, an ingress controller or a Gateway                           | —                    |
| Installing from a checkout                   | `helm dependency build` (fetches `redis-ha`, `temporal-ha`)                    | Helm                 |
| `postgresql.mode: high-available`            | The CloudNativePG operator, 1.25 or later                                      | Yes                  |
| `gateway.enabled`                            | Gateway API CRDs (`gateway.networking.k8s.io/v1`), 1.4+ for `BackendTLSPolicy` | Yes                  |
| Autoscaling (on in a high-available install) | A metrics server                                                               | —                    |
| `worker.autoscaling.scaler: keda`            | KEDA 2.17 or later                                                             | Yes                  |
| `prometheusRules.enabled`                    | The Prometheus Operator's CRDs (`monitoring.coreos.com/v1`)                    | Yes                  |

**High-available PostgreSQL is a CloudNativePG cluster**, and the operator is the one thing this chart cannot
bring with it. The chart renders the `Cluster` and the `Database` resources; the operator, installed once per
cluster, turns them into instances, replication, failover and the `-rw` Service that follows the primary.
`Database` resources arrived in CloudNativePG 1.25, hence the minimum:

```shell
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm upgrade --install cnpg cnpg/cloudnative-pg --namespace cnpg-system --create-namespace
```

An operator watches every namespace, so whoever runs the cluster installs it once, and no release brings its own. A
cluster without CloudNativePG can still run a high-available install against `postgresql.mode: external`.
High-available Redis and Temporal need nothing installed first: they come from the two upstream charts.

The chart checks for each "Yes" before it renders anything, and names what to install. `helm install`, `helm upgrade`
and Argo CD give it the cluster's API versions. A plain `helm template` has no cluster to ask, so pass them:
`--api-versions postgresql.cnpg.io/v1/Cluster --api-versions postgresql.cnpg.io/v1/Database`.

## Install mode

`installMode` sets the shape of the whole release, and is the default for everything that does not state
its own:

| `installMode`    | Services                                           | Dependencies                              |
|------------------|----------------------------------------------------|-------------------------------------------|
| `simple`         | One pod each                                       | One pod each, as `aspire start` runs them |
| `high-available` | Two each, spread across nodes, with disruption     | Failover — see [Dependencies]             |
|                  | budgets; the Orchestrator and the Worker autoscale |                                           |

[Dependencies]: #dependencies

A component's own `replicas`, `autoscaling.enabled` or `podDisruptionBudget.enabled`, and a dependency's own
`mode`, override it — a simple install can still use an external PostgreSQL. The reverse is refused: a
high-available install with a simple dependency fails to render, because two of everything in front of one
PostgreSQL pod is still one pod from an outage.

## What gets installed

| Component    | Kind                     | Published               | Notes                                                    |
|--------------|--------------------------|-------------------------|----------------------------------------------------------|
| Setup job    | Job (pre-install hook)   | —                       | Makes every Secret exist before anything else starts     |
| Identity     | Deployment               | `identity.<domain>`     | The OIDC issuer. Its internal listener is unpublished    |
| Orchestrator | Deployment               | `orchestrator.<domain>` | `/graphql`. Its internal listener is unpublished         |
| Portal       | Deployment               | `portal.<domain>`       | Blazor Server: every session is a WebSocket circuit      |
| Worker       | Deployment               | —                       | Reached by nobody; a workspace volume per pod            |
| PostgreSQL   | StatefulSet, or Cluster  | —                       | `postgresql.mode`; HA needs the CloudNativePG operator   |
| Redis        | StatefulSet, or redis-ha | —                       | `redis.mode`                                             |
| Temporal     | auto-setup, or its chart | —                       | `temporal.mode`                                          |
| Temporal UI  | Deployment               | `temporal.<domain>`     | Internal unless `temporal.ui.ingress.enabled`            |
| MailPit      | Deployment               | `mail.<domain>`         | Only with `mailpit.enabled`; catches the platform's mail |
| Alerts       | PrometheusRule           | —                       | Only with `prometheusRules.enabled`; see [Alerts]        |

[Alerts]: #alerts

Each service has its own ServiceAccount with no token mounted, a NetworkPolicy, and a
HorizontalPodAutoscaler and PodDisruptionBudget as `installMode` or its own settings decide. The Orchestrator's and
the Worker's ServiceAccounts can carry a cloud identity ([Cloud identity](#cloud-identity)).

What the installed platform builds into today: Terraform and OpenTofu modules build into an AWS account, an Azure
subscription, a Google Cloud project or a Cloudflare account. Helm charts deploy into a Kubernetes cluster. A cluster
on your own hardware is a Kubernetes cluster too.

## Images

The five images are built and published by [lembosproj/platform](https://github.com/lembosproj/platform),
one per version tag there, as public packages:

```text
ghcr.io/lembosproj/platform/{identity,orchestrator,portal,worker,setup}:<appVersion>
```

The chart pulls the tag its `appVersion` names unless `global.image.tag`, or a component's own `image.tag`,
says otherwise. A mirror is `global.image.registry` plus `global.imagePullSecrets`; the repository paths
stay as they are.

They run on Microsoft's chiseled Ubuntu .NET images: distroless, with no shell and no package manager, as the
non-root user `1654`, on a read-only root filesystem — which is what `global.podSecurityContext` and
`global.containerSecurityContext` assume.

The Worker downloads the Terraform, OpenTofu and Helm versions each blueprint pins, so none is baked in. Its workspace,
`/var/lib/lembos`, is a volume per pod that is deleted with the pod, because the toolchains and the provider cache in it
must have one writer.

**Every image is signed** when it is published, keylessly, with the identity of the workflow that built it
(`.github/workflows/release.yml` in `lembosproj/platform`, running on `main`), and the signature is
recorded in the Rekor transparency log. Verify one before trusting it, by digest rather than by tag — a tag
can be moved after signing and a signature over a digest cannot:

```shell
cosign verify \
  --certificate-identity-regexp '^https://github.com/lembosproj/platform/\.github/workflows/release\.yml@refs/heads/main$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/lembosproj/platform/orchestrator:1.0.0
```

An admission controller that checks signatures (Kyverno, Sigstore's policy controller) takes the same two
values; the regular expression is what stops an image signed by another repository's workflow from passing.

## Releases

The chart and the platform are versioned apart: `version` is the chart's own, and `appVersion` in `Chart.yaml` is the
platform release it installs. Nobody tags a release. Once the `Chart` workflow passes on `main`,
[semantic-release](https://semantic-release.gitbook.io) decides from the commits whether there is one, and its number
(`release.config.mjs`): `feat` is a minor, `fix` and `perf` a patch, a `BREAKING CHANGE:` footer a major, and `chore`
or `docs` nothing. The release refuses an `appVersion` whose five images or platform contract are not published, then
pushes the chart to `oci://ghcr.io/<owner>/charts/lembos` and creates a GitHub Release. So adopting a platform release
is committed as a `fix` or a `feat`, and a Dependabot bump, a `chore`, never cuts a chart.

## Configuration

Each service gets a ConfigMap holding an `appsettings.<Environment>.json`, mounted beside the one the image
ships. It layers over that file rather than replacing it, so the OIDC client registry and log levels stay
as built. Secrets never go in it: they arrive as environment variables from Secrets, which take precedence.

Settings only one service reads, and that this chart has no value for, go in `<component>.env`:

```yaml
identity:
  env:
    - name: Identity__Login__Lockout__MaxFailedAccessAttempts
      value: "10"
```

### A second factor for administrators

`platform.userManagement.secondFactor.requiredForAdministrators` decides whether an Administrator needs an authenticator
app to sign in with a password. Left `null`, it is on everywhere but in Development, so on a production install the
bootstrap administrator sets one up at the first sign-in. How long a browser is remembered, and the name the app lists,
are Identity's own settings:

```yaml
identity:
  env:
    - name: Identity__Login__SecondFactor__RememberBrowserFor
      value: "7.00:00:00"
    - name: Identity__Login__SecondFactor__IssuerName
      value: "Lembos (Acme)"
```

### Addresses

Every published component answers on `<component>.<global.domain>`, or on `<component>.host` when set.
Those names are not cosmetic: the OIDC issuer, the redirect URIs, the CORS origins and the Portal links in
notifications and in every event a group's webhook is sent are all derived from them, so they have to be the names
browsers use. When browsers reach the ingress on a port other than the
scheme's default, `global.publicPort` adds it to every one of those origins — and the ingress has to answer
on that port from inside the cluster too, because the services call Identity there.

The services call Identity at its **public** origin rather than at its Service, because that origin is the
token issuer they validate. One exception: the Orchestrator fetches Identity's discovery document and introspects
tokens at the Service, so a broken ingress route does not stop it serving requests. Inside the cluster the public
name must still resolve and its certificate must be trusted, for the other calls:

- **Resolution.** Usually the public DNS already does. If not, `global.hostAliases` or a CoreDNS override
  (as the getting-started app host does) points it at the ingress controller.
- **Trust.** A publicly trusted certificate needs nothing. A private CA goes in
  `global.trustedCertificates` (a Secret or ConfigMap, and `keys` to mount only the certificate); the
  services trust it through `SSL_CERT_DIR`.

**Each service answers only under the names it was given**: its public hostname, its Service's names inside the cluster,
and `localhost` for `kubectl port-forward`. A request under any other name, such as an ingress rule that points at the
wrong Service, gets a 400. A cluster whose DNS domain is not `cluster.local` sets `global.clusterDomain`.

**The `platform` section is checked against `values.schema.json`**, whose `platform` property is the
platform's own contract: `lembosproj/platform` generates `contracts/platform-values.schema.json` from
`PlatformConfig`, its release publishes the file as a public OCI artifact beside the images
(`ghcr.io/lembosproj/platform/values-schema:<version>`), and `scripts/sync-platform-schema.sh` (which needs
`oras`) copies it here at the release `appVersion` names. A key the platform does not know fails `helm lint` and
`helm install`, before a service would refuse it at startup.

## Secrets and keys

### The setup job

Every Secret the release needs is made by the setup job
([`Lembos.Setup`](https://github.com/lembosproj/platform/tree/main/src/Setup/Lembos.Setup)), a
`pre-install`/`pre-upgrade` hook — PreSync under Argo CD — that runs before anything reads one. Each value is resolved in this order:

1. an `existingSecret` you manage (Sealed Secrets, External Secrets, SOPS) — the job leaves it alone;
2. the value given in `values.yaml`, which the job writes;
3. the value already in the cluster, which the job keeps;
4. generated by the job.

The chart renders no secret material itself and never uses `lookup`, so rendering it again — which a GitOps
controller does on every sync — generates nothing. The Secrets the job creates are not part of the release:
`helm uninstall` and an Argo CD prune both leave them, because every token, session and stored credential is
encrypted under them. Nothing is rotated by an upgrade either. Rotating a value is deleting that key, or
the Secret, and upgrading.

The job's ServiceAccount may create Secrets in the release namespace and read or patch only the ones it
names. It labels what it creates `app.kubernetes.io/managed-by: lembos-setup`; back those up.

### The release's Secret

`<release>-secrets` holds the following, or `secrets.existingSecret` names a Secret you manage that does:

| Key                           | What                                                                  |
|-------------------------------|-----------------------------------------------------------------------|
| `client-secret-orchestrator`  | OAuth client secrets, registered by Identity and used by each client  |
| `client-secret-portal`        |                                                                       |
| `client-secret-temporal-ui`   |                                                                       |
| `client-key-<account>`        | Each machine account's RSA private key, PKCS#8 PEM                    |
| `client-public-key-<account>` | Its public half, which Identity verifies token requests against       |
| `identity-encryption-key`     | 32 random bytes, base64                                               |
| `identity-admin-password`     | The bootstrap administrator's password                                |
| `postgres-password`           | Simple PostgreSQL or the HA cluster's owner role; external when given |
| `redis-password`              | Simple Redis or redis-ha                                              |
| `temporal-api-key`            | Temporal Cloud's API key, when `temporal.external.apiKey.value` is    |

Each sign-in provider's client (`signin-<name>-client-id`, `signin-<name>-client-secret`, the entry's name
lower-cased) goes in `secrets.signIn.<name>.existingSecret`, or inline. A directory-sourced release reads its directory
through `platform.directory`, with an installation credential and no secret in the Worker;
[lembos.dev](https://lembos.dev/docs/install/sign-in) says what each provider needs.

Each credential the installation declares under `platform.integrations.credentials.<name>` has one secret,
`credential-<name>-secret`: the token, key, client secret or password its type takes. It goes in
`secrets.credentials.<name>.existingSecret`, or inline as `secret`. An `AwsRole`, a `GcpImpersonation`, an ambient
identity (`AwsAmbient`, `AzureAmbient`, `GcpAmbient`) and an `SmtpRelay` without a `username` have none. The secret reaches the Orchestrator alone, which holds it in memory and never writes it
to its database. The credential is `platform/<name>`, or in the entry's `namespace`, and is read-only in the Portal.
Rotating it is changing the secret and restarting the Orchestrator, which checks every declared credential again as it
starts; a start that would take a credential away from an execution target fails, and names the target. A `SlackApp`
or a `TeamsBot` marked `uses.notifications: true` makes Slack or Teams an offered channel;
[lembos.dev](https://lembos.dev/docs/install/chat) says how to create each.

The transcripts bucket's keys (`transcripts-s3-access-key-id`, `transcripts-s3-secret-access-key`) go in
`transcripts.external.existingSecret`, or inline, which the setup job writes into the release's Secret. They are
never generated, and are left out altogether where the Orchestrator's ServiceAccount has a workload identity
that may use the bucket. `transcripts.external.roleArn` (with `externalId` where its trust policy asks) reaches a
bucket in another account through a role assumed from the keys or that identity. The bucket is the platform's
own and is configured here, never borrowed from an execution target. A container in Azure
(`transcripts.external.provider: azureBlob`) takes no keys: the Orchestrator signs in as its ServiceAccount's managed
identity, which needs Storage Blob Data Contributor on the container.

### Key pairs

Four `kubernetes.io/tls` Secrets: Identity's token-signing key, and the certificates that encrypt the Data
Protection key rings of Identity, the Orchestrator and the Portal. Each is `certificates.<name>.existingSecret`
(for instance issued by cert-manager), a PEM `certificate` + `privateKey` in values, or a self-signed pair the
setup job generates.

Self-signed is right for all four: nothing validates a chain for them. Losing one is not recoverable — the
signing key invalidates every token issued, a key-protection certificate makes its key ring unreadable — so
with cert-manager use a long `duration` and `privateKey.rotationPolicy: Never`. The services read these as
PEM, or as base64 PKCS#12; see `KeyProtectionCertificate` in the platform's `Lembos.ServiceDefaults`.

### Certificates inside the release

Every connection inside the release that carries a credential is TLS, and every certificate it takes is the
setup job's, each from a CA of its own whose key the job does not keep — so a CA cannot issue anything later,
and a certificate issued for one purpose is no use for another:

| Secret                          | Serves                                                      | Instead                             |
|---------------------------------|-------------------------------------------------------------|-------------------------------------|
| `<release>-service-tls`         | Every service's HTTPS listener, under its Services' names   | `listeners.existingSecret`          |
| `<release>-temporal-tls`        | Temporal's frontend and its services to each other          | `temporal.tls.existingSecret`       |
| `<release>-temporal-client-tls` | The platform, the UI and KEDA, as Temporal's callers        | `temporal.tls.existingClientSecret` |
| `<release>-redis-tls`           | HAProxy in front of a high-available Redis (with `tls.pem`) | —                                   |

Each CA's certificate is in the `-ca` Secret beside it, and in `ca.crt` of each certificate's own. Temporal's
two are issued together, because the frontend verifies the client certificate against its own CA; given from
elsewhere they come from one issuer, both or neither. Deleting a set's Secrets and upgrading issues it again.

## Publishing

`ingress.enabled` creates an Ingress per published component; `gateway.enabled` creates an HTTPRoute per
component attached to `gateway.parentRefs`. Either or both.

**WebSockets.** The Portal (Blazor Server) holds a WebSocket open for as long as a session lasts, so the controller's
idle timeout has to be long. Its Ingress defaults to ingress-nginx's timeouts of an hour and its HTTPRoute takes
`gateway.timeouts`; for another controller, set its equivalent in `portal.ingress.annotations`.

**More than one Portal replica** needs sticky sessions — a circuit lives in the replica that started it.
`values-ha.yaml` shows the ingress-nginx annotations.

**Where the controller runs** is `global.forwardedHeaders.knownNetworks`, the pod CIDR it runs in, or `knownProxies`, its
fixed addresses. The services rewrite each request's scheme, host and client address from the `X-Forwarded-*` headers,
so any other source on the cluster network could claim any address. `trustAnySource: true` takes the headers from any
source, which is right only where the network policies already admit nothing but the controller to the listeners.

**HTTPS behind the ingress.** Every service serves HTTPS on 8443 with `<release>-service-tls`, so tokens and cookies are
encrypted on the hop to the pod too; outside Development a service refuses a plain listener. The chart has
ingress-nginx, Traefik (where its CRDs are installed) and a Gateway (`BackendTLSPolicy`, required with `gateway.enabled`)
verify each service against the services' CA; another controller takes its equivalent in `ingress.annotations`. Under a service mesh,
`listeners.mode: mesh` has the services listen in plain HTTP on 8080: name the mesh in `listeners.mesh.name`, and give
`listeners.mesh.podLabels` or `podAnnotations` if it enrols pods.

**Health checks** answer only on `listeners.managementPort` (8081), which no Service publishes, so the public hostnames do
not say which dependency is down.

**The internal listeners** are never published. Identity and the Orchestrator each have a second port
(`identity.internalPort`, `orchestrator.internalPort`) behind a ClusterIP Service of its own, which only the Worker,
and for the Orchestrator the Portal, may reach. Each answers its internal surface there alone (Identity's
`/admin/accounts` and `/admin/mail`, the Orchestrator's internal GraphQL schema), so a public route cannot reach it.

**The Temporal UI** authenticates nobody itself, so it signs people in through Identity (`temporal.ui.auth`), and
Identity admits Administrators only: anyone the UI admits could read every workflow's inputs and terminate any of
them. With sign-in, the UI starts only once Identity's discovery document answers: it reads the document once, as it
starts, and would otherwise exit while Identity is still starting. `temporal.ui.ingress.enabled` publishes it at
`temporal.<domain>`, and the chart refuses to without sign-in.
Unpublished, reach it by port-forward: sign-in is off then, and Identity neither registers nor lists the UI, since its
redirect to the published name would lead nowhere:

```shell
kubectl -n lembos port-forward svc/lembos-temporal-ui 8080:8080
```

List who else may connect in `networkPolicy.temporalWeb.from`.

**MailPit's inbox** holds every invitation and password-reset link, so the chart refuses `mailpit.ingress.enabled`
outside Development: port-forward to `<release>-mailpit` instead.

## Scaling the Worker

A tool step (a plan, an apply, a drift check) is a `terraform`, `tofu` or `helm` process, and what it costs depends on
the pod, so the pod decides how many it takes.

**How many steps a pod takes** is `worker.maxConcurrentSteps` at most. Beneath that, a step is taken only while the
container's CPU and memory are under `worker.capacity`'s targets and the workspace volume has room for one more. A step
held back stays on its Temporal queue, where it costs the pod nothing and counts as backlog.

| Value                                          | Default | Meaning                                                            |
|------------------------------------------------|---------|--------------------------------------------------------------------|
| `worker.maxConcurrentSteps`                    | 4       | The ceiling, whatever the measurements say                         |
| `worker.capacity.targetCpuUsage`               | 0.8     | Admit while CPU is under this fraction of the pod's quota          |
| `worker.capacity.targetMemoryUsage`            | 0.8     | Admit while memory is under this fraction of the pod's limit       |
| `worker.capacity.minimumFreeDiskMegabytes`     | 1024    | Never go below this on the workspace volume                        |
| `worker.capacity.reservedDiskPerStepMegabytes` | 512     | What a step in flight may still write                              |
| `worker.cacheRetention`                        | 30 days | Evict cached providers and tool versions no step has used for this |

**How many pods there are** is `worker.autoscaling`, on in a high-available install. `scaler: hpa` scales on CPU and
memory, which cannot see the steps a pod holds back. `scaler: keda` scales on those steps too: a KEDA `ScaledObject`
with a trigger per execution queue (`execution-modules` and `execution-helm`), `keda.targetQueueSize` steps per pod.
KEDA reads the queues with the platform's client certificate, or an external frontend's API key
(`keda.triggerAuthentication` names your own), and the release's Temporal admits KEDA's operator, found by
`networkPolicy.kedaOperator`. Either way, scale-down waits ten minutes, because a pod removed mid-apply hands its step
to another, which starts it again.

## Rate limits

Every window is a fixed one, counted by each replica for itself, and set as `{permitLimit, window}` with the
window a .NET TimeSpan (`"00:01:00"`). A caller over one is answered `429` with `Retry-After`.

**The Orchestrator limits callers outside the platform.** A script or the CLI signed in as somebody, a pipeline using a
team's service account, an integration somebody built — each principal has a window of query cost and of changes,
whichever client it calls through. The Portal acting for the person at the keyboard, its watcher, and the Worker's
service accounts are the platform and are not limited. An AI agent acting for a person is limited, and its requests are
counted apart from that person's own. An integration you have sized and trust goes in
`orchestrator.rateLimit.exemptClients` by client id. The Orchestrator's refusal is also a GraphQL error with the code
`RATE_LIMITED` and a `retryAfter` in seconds, so a client that reads only the body can back off. Requests from one
address that are answered `401` have a window too, and an address that has spent it is refused before its next token
reaches Identity.

**The Portal and Identity limit addresses** on the paths a browser can loop over: signing in and opening a circuit on
the Portal, and the credential paths on Identity, whose token endpoint also budgets each client from wherever it calls.
A refresh or a sign-in's code exchange spends the `token` and `client` budgets only when it fails, because every Portal
session refreshes through one client from the Portal's few addresses. Successful refreshes have a ceiling of their own.

| Value                                      | Default     | Meaning                                                                   |
|--------------------------------------------|-------------|---------------------------------------------------------------------------|
| `orchestrator.rateLimit.queryCost`         | 300000 / 1m | Summed field cost of a caller's queries, each at least 100; at least 5000 |
| `orchestrator.rateLimit.agentQueryCost`    | 150000 / 1m | The same for an AI agent, for each person it acts for; at least 5000      |
| `orchestrator.rateLimit.mutations`         | 120 / 1m    | Changes a caller makes, counted by root field                             |
| `orchestrator.rateLimit.unauthenticated`   | 60 / 1m     | Requests from one address answered 401                                    |
| `orchestrator.rateLimit.exemptClients`     | none        | Client ids left out of the windows above                                  |
| `portal.rateLimit.signIn`                  | 60 / 1m     | `/account/*` and the OpenID Connect callbacks, per address                |
| `portal.rateLimit.hub`                     | 120 / 1m    | Opening a circuit, per address                                            |
| `identity.rateLimit.interactive`           | 20 / 1m     | Sign-in, password reset and passkey challenges, per address               |
| `identity.rateLimit.token`                 | 120 / 1m    | The token endpoint, per address; a refresh or code exchange if refused    |
| `identity.rateLimit.client`                | 30 / 1m     | One client's token requests; a refresh or code exchange only if refused   |
| `identity.rateLimit.refresh`               | 600 / 1m    | One client's successful refresh grants, from any address                  |

## Network policies

With `networkPolicy.create` (the default), every pod gets a policy that denies everything it does not list:

| Pod          | Accepts from                                                                             | Reaches                                                                                                                                                                                                                                                   |
|--------------|------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Identity     | ingress controller, Orchestrator (8443); Worker (internal port)                          | DNS, PostgreSQL, Redis, Temporal, sign-in providers                                                                                                                                                                                                       |
| Orchestrator | ingress controller, Portal (8443); Portal, Worker (internal port)                        | DNS, PostgreSQL, Redis, Temporal, Identity (8443), Identity's public origin, HTTPS on 443 anywhere (credentials' issuers, Slack, Microsoft for Teams), SMTP or MailPit, `cloudIdentityEgress`                                                             |
| Portal       | ingress controller (8443)                                                                | DNS, Redis, Orchestrator, Identity's public origin                                                                                                                                                                                                        |
| Worker       | nothing                                                                                  | DNS, Temporal, the Orchestrator's and Identity's internal ports, Identity's public origin, HTTPS on 443 anywhere (Slack, Teams, an Entra directory, groups' webhooks), SMTP or MailPit, `workerEgress` (a webhook on another port), `cloudIdentityEgress` |
| Setup job    | nothing                                                                                  | DNS, the API server                                                                                                                                                                                                                                       |
| PostgreSQL   | Identity, Orchestrator, Temporal                                                         | nothing                                                                                                                                                                                                                                                   |
| Redis        | Identity, Orchestrator, Portal                                                           | nothing                                                                                                                                                                                                                                                   |
| Temporal     | Identity, Orchestrator, Worker, Temporal UI, itself; KEDA's operator with `scaler: keda` | DNS, PostgreSQL, itself                                                                                                                                                                                                                                   |
| Temporal UI  | ingress controller when published, `temporalWeb.from`                                    | DNS, Temporal, Identity's public origin when signing in                                                                                                                                                                                                   |
| MailPit      | Worker, Orchestrator (1025); ingress controller when published (8080)                    | nothing                                                                                                                                                                                                                                                   |

Set `networkPolicy.ingressController` to where your ingress controller or Gateway runs: the chart refuses to render
without it, since a wrong namespace times out every request with no error. Set `networkPolicy.dns` to your cluster
DNS, and where pods ask a DNS cache on their node — AKS LocalDNS from AKS 1.37, NodeLocal DNSCache — turn on
`networkPolicy.dns.nodeLocal`: `mode: cidrs` adds its addresses to each policy, and under Cilium, which matches no
address of a node's own, `mode: cilium` adds one CiliumNetworkPolicy to the host instead. Under a mesh the services'
port is 8080 rather than 8443. Three rules matter when you narrow the rest:

- **`networkPolicy.workerEgress` allows everything** until you narrow it, because the Worker reaches whatever its
  blueprints name: registries, git hosts, cloud APIs, target clusters.
- **A group's webhook** on 443 goes through `networkPolicy.externalHttps`, and one on any other port only through
  `workerEgress`, which then needs a rule for that port. Whatever the policies allow, the Worker refuses outside
  Development a webhook aimed at a private or local address (the platform's ADR020).
- **A narrowed `externalHttps`** still has to reach Slack (`slack.com`), Teams (`smba.trafficmanager.net`, and
  `login.microsoftonline.com` and `graph.microsoft.com` from the Orchestrator), and Microsoft Graph from the Worker
  for an Entra directory.

With `global.otel.endpoint` set, every service may also reach the endpoint's port (4317 for gRPC, 4318 for HTTP unless
the URL names one), wherever it resolves. The chart gives the high-available PostgreSQL and Redis pods no policies:
the CloudNativePG operator must reach its instances, and redis-ha has its own `networkPolicy` settings.

## Cloud identity

The Orchestrator and the Worker can each use a cloud identity of their own, so the platform holds no secret for it.
The Worker uses it for the `AwsAmbient`, `AzureAmbient` and `GcpAmbient` credentials. The Orchestrator uses it to
assume an `AwsRole`, to impersonate the account a `GcpImpersonation` credential names, to reach a transcripts
bucket given no keys, and to reach a transcripts container in Azure. Each cloud links the identity to the pod's ServiceAccount by an annotation, which you set in
`<component>.serviceAccount.annotations`:

| Cluster | ServiceAccount annotation                                  | Pod label, in `<component>.podLabels` |
|---------|------------------------------------------------------------|---------------------------------------|
| EKS     | `eks.amazonaws.com/role-arn`: the IAM role (IRSA)          | —                                     |
| AKS     | `azure.workload.identity/client-id`: the managed identity  | `azure.workload.identity/use: "true"` |
| GKE     | `iam.gke.io/gcp-service-account`: the IAM service account  | —                                     |

On GKE the annotation is not needed when IAM grants roles to the Kubernetes ServiceAccount itself. EKS Pod Identity
needs no annotation either, because EKS links the role to the ServiceAccount. An `AzureAmbient` credential on AKS, for
example:

```yaml
worker:
  podLabels:
    azure.workload.identity/use: "true"
  serviceAccount:
    annotations:
      azure.workload.identity/client-id: <the managed identity's client ID>
```

Quote `"true"`: a label value is a string, and the values schema refuses a bare `true`. EKS's and AKS's webhooks
change a pod only when it is created, so restart the pods after you change an annotation.

The ServiceAccount token stays unmounted. EKS's and AKS's webhooks add a token volume of their own, for their own
audience, and GKE's metadata server asks for the token itself. The token is then exchanged over HTTPS on 443, which
`networkPolicy.externalHttps` allows. GKE's metadata server and the EKS Pod Identity agent answer on the node instead,
so the Orchestrator needs egress to them in `networkPolicy.cloudIdentityEgress`, and so does the Worker once
`workerEgress` is narrowed. The agent is at `169.254.170.23`; GKE's metadata server is:

```yaml
networkPolicy:
  cloudIdentityEgress:
    - to: [{ipBlock: {cidr: 169.254.169.252/32}}]
      ports: [{protocol: TCP, port: 988}]
    # Under GKE Dataplane V2, as well.
    - to: [{ipBlock: {cidr: 169.254.169.254/32}}]
      ports: [{protocol: TCP, port: 80}]
```

## Dependencies

Each of PostgreSQL, Redis and Temporal has a `mode` — `simple`, `high-available` or `external` — which
follows `installMode` when empty. Only the block the mode names is read:

| Dependency | `simple`                         | `high-available`                                  | `external`            |
|------------|----------------------------------|---------------------------------------------------|-----------------------|
| PostgreSQL | `postgresql.simple`: StatefulSet | `postgresql.highAvailable`: CloudNativePG Cluster | `postgresql.external` |
| Redis      | `redis.simple`: StatefulSet      | `redis-ha`: Sentinel, HAProxy in front            | `redis.external`      |
| Temporal   | `temporal.simple`: auto-setup    | `temporal-ha`: Temporal's official chart          | `temporal.external`   |

Every image, the two upstream charts' included, is pinned in `values.yaml`, so a bump of a dependency cannot move one
unseen. The platform's [compatibility table](https://github.com/lembosproj/platform/blob/main/docs/compatibility.md)
says which versions are tested.

[`values-ha.yaml`](./values-ha.yaml) is a high-available install with all three. `redis-ha` and `temporal-ha` are
upstream charts that `helm dependency build` fetches at the versions [`Chart.lock`](./Chart.lock) records. Helm renders
a dependency from a boolean in its own values, so `redis-ha.enabled` and `temporal-ha.enabled` have to agree with their
modes, and the chart fails naming the value when they do not.

- **PostgreSQL.** One database per service (ADR002). High-available is a CloudNativePG `Cluster` this chart renders,
  which needs the operator installed first ([Prerequisites](#prerequisites)), and every connection to it is
  `VerifyFull` against the operator's CA. An external server needs a user with `CREATEDB`, or the databases created
  ahead of time, and `postgresql.external.sslMode`: `Require` at least, or `VerifyFull` with `postgresql.external.ca`.
  Only the simple server is reached in plain text: one pod that the policies admit only the services to.
  The simple Temporal opens up to about eight times `temporal.simple.persistence.maxConns` connections (20 a pool
  unless set), more than a small managed server allows: Azure's Burstable B1ms takes about 50, so set 5 there.
- **Redis.** It holds the Portal's Data Protection key ring, so losing it signs everybody out, and the simple one is
  persisted with append-only files. Under `redis-ha`, the services reach HAProxy over TLS (`redis-ha.haproxy.tls`),
  which always routes to the current primary; the hop behind it is plain, because redis-ha offers no TLS there. An
  external Redis needs TLS (`redis.external.tls`), and a password outside Development.
- **Temporal.** Simple is the auto-setup image, every Temporal service in one process, which creates its databases and
  the `default` namespace on start. High-available is Temporal's official chart, with the schema job as an ordinary Job
  so that it can wait for a PostgreSQL in the same release. In both, the frontend requires mutual TLS with the
  platform's client certificate ([Certificates inside the release](#certificates-inside-the-release)), so only the
  services, the UI and KEDA can start, signal or terminate a workflow. An external frontend, Temporal Cloud among them,
  takes a client certificate (`temporal.external.clientCertificate`) or an API key (`temporal.external.apiKey`), and the
  chart refuses one with neither. The simple server's metrics are `temporal.simple.metrics`: a Service for a scraper,
  and the NetworkPolicy peers allowed to scrape it.

**Release-prefixed names.** Upstream charts cannot read this chart's values, so the names they are given are written
for a release called `lembos` and marked "release-prefixed" in `values.yaml`. Under another release name, change each
one: the chart fails naming those it can check.

### Step transcripts

What every step's tool prints is kept by the Orchestrator, encrypted under its Data Protection key ring and read only
through it, under the permission that reads its workflow (the platform's ADR013). `transcripts.mode` keeps them on a
PersistentVolumeClaim the Orchestrator mounts (`simple`, kept on uninstall), or elsewhere (`external`, the
high-available default). In `external`, `transcripts.external.provider` is `s3` for an S3-compatible bucket, or
`azureBlob` for a container in an Azure storage account. A chunk of a transcript reaches whichever Orchestrator replica
answered, so the chart
refuses more than one replica on a volume unless `transcripts.simple.persistence.accessMode` is `ReadWriteMany`; on
`ReadWriteOnce` the Orchestrator rolls by `Recreate`, so an upgrade stops it briefly. A bucket not reached through
`networkPolicy.externalHttps` on 443, such as an in-cluster MinIO, takes egress rules in `transcripts.external.egress`.

How long transcripts are kept is `platform.transcripts.retention`, and audit entries `platform.audit.retention` and
`keepPerEntity`; the platform's configuration docs say what the audit table costs.

The same store keeps the documentation the platform reads from teams' repositories (ADR021), under `documentation/`.
Retention does not remove it: a new read replaces it, and removing the source removes it. How much of a folder is read,
and the language it is searched in, are `platform.documentation`.

## Grafana dashboards

[`dashboards/`](./dashboards) holds the platform's Grafana dashboards, and the chart can ship them:

| Dashboard                 | What it answers                                                                                                                                                                                                                                                                            |
|---------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Lembos — All platform** | Is the platform healthy? Requests, errors, latency and alerts firing at a glance, each service's few numbers with a link to its dashboard, requests by service, workflow triggers and Temporal's backlog, deployments and restarts, errors by service, the service map and failed requests |
| **Lembos — Orchestrator** | What is the Orchestrator doing? Requests by route, commands and queries by rate, latency and failure (Tempo's span metrics), the workflows it starts, its calls to Temporal, its database, its calls to Identity and to object storage, its pods, runtime, logs and traces                 |
| **Lembos — Identity**     | Are people and services signing in? Requests, sign-ins, token requests and authentication results, account changes, rate limiting, the workflows it starts, its database, its calls to the Orchestrator and to a directory or sign-in provider, its pods, runtime, logs and traces         |
| **Lembos — Portal**       | Is the Portal responsive? Requests, open circuits and connections, pages opened, event handling and render time, rate limiting, its calls to the Orchestrator and Identity, its pods, runtime, logs and traces                                                                             |
| **Lembos — Worker**       | Is the Worker keeping up with its work? Steps by outcome and duration, work waiting on its queues, task slots, activities and workflows, its sweeps, its pods and volumes, its errors                                                                                                      |
| **Lembos — Temporal**     | Is Temporal keeping up? At a glance: requests, errors, latency, work waiting and failed workflows; then Request rate and errors, persistence latency, task queue backlog and schedule-to-start latency, workflow outcomes (`temporal.simple.metrics`)                                      |

```yaml
grafanaDashboards:
  enabled: true          # a ConfigMap per dashboard, labelled grafana_dashboard: "1"
  namespace: monitoring  # where Grafana's dashboard sidecar looks, when not the release's namespace
```

Grafana's dashboard sidecar — the one kube-prometheus-stack and the Grafana chart run — loads them from the
label. Without one, import the JSON files as they are: each picks its metrics, logs and traces data sources from the
`prometheus`, `loki` and `tempo` variables at its top, so no data source names are assumed.

They read what an OpenTelemetry pipeline produces when the services export to it. The AWS and Azure install examples
install such a pipeline in the cluster when `observability` is on, with these values set; with a stack of your own,
[Your own observability stack](#your-own-observability-stack) lists what it needs.

lembos.dev's [observability page](https://lembos.dev/docs/run/observability#what-the-dashboards-and-alerts-read) lists
every metric, label and log field the dashboards and the alerts read, for a pipeline that keeps only some of what it
is sent. After changing a dashboard or an alert, print the list again with `node scripts/dashboard-telemetry.mjs`
and replace the page's.

## Your own observability stack

A team that already runs a collector, Prometheus, Loki, Tempo and Grafana can have Lembos report to them. Each piece
below says which panels and alerts read it, so a panel that stays empty points at what is missing. The install
examples' [`addons.tf`](../../terraform/aws/examples/install/addons.tf) is a working configuration of all of them to
copy from.

The dashboards expect the release named `lembos`, in the `lembos` namespace, as the examples install it: the
Kubernetes panels and the restart alerts select on its namespace and its Deployments' names.

### The chart's values

```yaml
global:
  otel:
    endpoint: http://otel-collector.monitoring:4317   # your collector's OTLP receiver
    protocol: grpc
temporal:
  simple:
    metrics:
      enabled: true          # Temporal's server metrics, for the Temporal dashboard and the queues' alerts
      from:                  # who may scrape them: your collector's namespace
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: monitoring
grafanaDashboards:
  enabled: true
  namespace: monitoring      # where Grafana's dashboard sidecar looks
prometheusRules:
  enabled: true
  namespace: monitoring      # where the Prometheus Operator looks
  labels:
    release: kube-prometheus-stack   # what its rule selector matches
```

With Temporal in high-available mode or outside the cluster, scrape its server's metrics yourself, as the job
`temporal`.

### The collector

| Part                                                                                                                          | Read by                                                                                                      |
|-------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| An OTLP receiver, on the port `global.otel.endpoint` names                                                                    | Every service panel: requests, runtime, workflows, steps, logs and traces                                    |
| The `k8s_cluster` receiver, on one replica, with the resource attribute `k8s.container.status.last_terminated_reason` enabled | Deployments available, Pods ready, Restarts by last cause, Out of memory; the restart and unavailable alerts |
| The `kubeletstats` receiver on every node, with the metric groups `node`, `pod`, `container` and `volume`                     | CPU, Memory and Workspace volume used                                                                        |
| The `k8sattributes` processor, matching by pod name and namespace, adding `k8s.deployment.name`                               | Every Kubernetes panel and the restart alert, which select on the Deployment                                 |
| A `prometheus` receiver scraping `lembos-temporal-metrics.lembos:8000` as the job `temporal`                                  | The Temporal dashboard, the Worker's waiting work, and the work-waiting alert                                |

Metrics go to Prometheus's OTLP endpoint, logs to Loki's, and traces to Tempo. On EKS and AKS the kubelet's
certificate is not signed by the cluster's CA, so `kubeletstats` needs `insecure_skip_verify`.

### Prometheus

- **OTLP ingestion on** (`--web.enable-otlp-receiver`, or `enableOTLPReceiver` with the Operator).
- **These resource attributes promoted to labels**, which the queries select on: `service.name`,
  `service.namespace`, `service.instance.id`, `deployment.environment.name`, `k8s.namespace.name`,
  `k8s.deployment.name`, `k8s.pod.name`, `k8s.container.name`, `k8s.statefulset.name`, `k8s.hpa.name`,
  `k8s.node.name`, `k8s.volume.name` and `k8s.container.status.last_terminated_reason`.
- **An out-of-order window of a few minutes** (`tsdb.out_of_order_time_window`): a batch from the collector can
  arrive late.
- **The remote-write receiver on**, for Tempo's metrics generator.
- **Exemplar storage on**, optionally, so a metric's point opens its trace.

### Loki

Loki 3, with OTLP ingestion and structured metadata allowed. The level and the trace id of each record arrive as
structured metadata: the logs panels' Log level filter reads the one, and a log line's link to its trace the other.

### Tempo

The metrics generator, with its `service-graphs` and `span-metrics` processors, writing to the same Prometheus. The
service map reads the first; the Orchestrator's commands and queries panels read the second.

### Grafana

- **Data sources** for Prometheus, Loki and Tempo, named as you like: each dashboard picks them from the
  `prometheus`, `loki` and `tempo` variables at its top.
- **The dashboard sidecar** selecting the label `grafana_dashboard: "1"`, with `grafana_folder` as its folder
  annotation, so the dashboards land in a Lembos folder.
- **The dashboards' uids kept** when you import the files by hand: the All platform dashboard links to each service's
  dashboard by its uid, such as `lembos-orchestrator`.

## Alerts

`prometheusRules` renders the alerts that mean the platform is not doing its job as one `PrometheusRule`, for the
Prometheus Operator kube-prometheus-stack runs:

```yaml
prometheusRules:
  enabled: true
  namespace: monitoring              # where the Operator looks, when not the release's namespace
  labels:
    release: kube-prometheus-stack   # what its ruleSelector matches: its own release name, by default
  alertLabels:
    team: platform                   # what your Alertmanager routes on, beside severity and namespace
```

The chart refuses to render it on a cluster without the `monitoring.coreos.com/v1` CRD. A Prometheus without the
Operator takes the rule's `spec` as a rule file as it is, which is how the local app host loads them.

| Alert                        | Severity | Fires when                                                                                                | Reads, from                                                                                                                                                                                                                                            |
|------------------------------|----------|-----------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `LembosWorkflowTriggersOwed` | critical | A service's oldest owed trigger has waited 10m for Temporal to start it, for 5m                           | `lembos_workflow_triggers_oldest_age_seconds`, from the Orchestrator and Identity over OTLP                                                                                                                                                            |
| `LembosWorkWaiting`          | critical | Work on one of the Worker's queues has waited 10m, and Temporal has handed that queue nothing as long, 5m | `approximate_backlog_age_seconds` and `poll_success`, from Temporal's server, picked out by `temporalSelector`                                                                                                                                         |
| `LembosDirectorySyncFailing` | warning  | A directory sync failed or was refused within the hour, or none has succeeded for an hour, for 15m        | `lembos_directory_sync_failures_total` and `lembos_directory_sync_last_success_age_seconds`, from the Worker, where users are directory-sourced                                                                                                        |
| `LembosPodsRestarting`       | warning  | A service's containers have restarted in every 10m window, for 15m                                        | `k8s_container_restarts`, from the collector's `k8s_cluster` receiver and the k8s attributes processor; its description names what the last runs ended as (OOMKilled, Error) where the receiver attaches `k8s.container.status.last_terminated_reason` |
| `LembosServiceUnavailable`   | critical | A service has had fewer pods ready than its Deployment asks for, for 10m                                  | `k8s_deployment_available` and `k8s_deployment_desired`, from the collector's `k8s_cluster` receiver                                                                                                                                                   |

Every number is a value in `prometheusRules`, with the reason for its default beside it in `values.yaml`, and each
alert can be turned off on its own. Every alert is labelled with its `severity` and the release's `namespace`, because
the Operator hands an AlertmanagerConfig only the alerts labelled with its own namespace. Each carries a summary of
what is wrong and a description of what to look at first. They need the dashboards' pipeline
([Your own observability stack](#your-own-observability-stack)), and Temporal's own server metrics for the queues.

**Work waiting reads "no Worker" from the server's side**, because Temporal's server counts no pollers per queue: it
fires for a queue that has handed out nothing for as long as its oldest task has waited. A burst the autoscaler is
working through keeps tasks moving, so it stays quiet; a fleet at its ceiling whose every step is long fires it too,
which is why the description says to look at the pollers first.

**The Worker reports its sweeps the same way**, for a rule of your own: `lembos_sweeps_failures_total` and
`lembos_sweeps_last_success_age_seconds`, labelled with the `sweep` — `transcript-retention`, `audit-retention`,
`group-liveness`, `webhook-delivery-retention`. None of the five reads them.

CI checks the rendered rules with `promtool check rules`, and runs each against series shaped like the pipeline's
([`ci/alerts/rules.test.yaml`](./ci/alerts/rules.test.yaml)): the case it fires for and the cases it must stay
quiet for. [`scripts/test-alerts.sh`](../../scripts/test-alerts.sh) provokes each in a running install, against a
Prometheus that evaluates the chart's rules.

## Running locally with Aspire

[`aspire/Lembos.Deploy.AppHost`](../../aspire/Lembos.Deploy.AppHost) runs the whole platform on one machine, installed
the way an AWS install is. [Floci](https://github.com/floci-io/floci) plays an AWS account in Docker, and
`lembos-install` applies [the AWS install example](../../terraform/aws/examples/install) to it with this directory's
chart. The account gets a VPC, an EKS cluster in Auto Mode, RDS PostgreSQL, ElastiCache, S3, the services' IAM roles
and a Route 53 private zone. The cluster gets Traefik behind a Network Load Balancer, KEDA and the chart. The lab's
settings are [`lembos-install/terraform.tfvars`](../../aspire/Lembos.Deploy.AppHost/lembos-install/terraform.tfvars),
and its chart values are [`values.aspire.yaml`](../../aspire/Lembos.Deploy.AppHost/values.aspire.yaml).

### What you need

Docker with about 4 CPUs and 8 GiB of memory to spare, the .NET 10 SDK, the [Aspire CLI](https://aspire.dev) with a
trusted developer certificate (`aspire certs trust`), and ports 4433, 4566 and 4500 free. Traefik answers on 4433, through
the load balancer, inside the cluster as well as outside, because `identity.dev.localhost:4433` is the issuer every
service validates (`global.publicPort`); 443 is Floci's, where it answers AWS's own names. The emulator is on 4566,
and its console on 4500.
`kubectl` is optional, for looking inside; [Sign in](#sign-in) shows how to point it at the cluster.

On Linux, load the kernel's bridge filter first, with `sudo modprobe br_netfilter`. Without it, the pods do not reach the
cluster's DNS, and the Worker never starts.

### Start

```shell
aspire start          # from the repository root; the dashboard link is printed
```

| Resource               | What it does                                                                                                                                                                                          |
|------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `floci-aws`            | The AWS account. It answers AWS's own names (`*.amazonaws.com`) from its own CA, and every name under `dev.localhost` with its own address, where its load balancers listen. Its state is on a volume |
| `floci-aws-ui`         | Floci's console: the account's clusters, databases, buckets and records                                                                                                                               |
| `mailpit`              | Where invitations, confirmations and password resets land                                                                                                                                             |
| `admin-password`       | The administrator's password, a parameter kept in the app host's user secrets                                                                                                                         |
| `lembos-install`       | Applies the install example to the account, then exits: every start applies the current module, example, chart and values. Its state is in the account's S3                                           |
| `image-cache-*`        | A pull-through cache for each registry the clusters pull from (Docker Hub, ghcr.io, quay.io, registry.k8s.io), on volumes a reset keeps                                                               |
| `image-cache-clusters` | Points each cluster Floci starts at the caches, so an image crosses the network once                                                                                                                  |

The first start takes about ten minutes, most of it pulling images. A later start plans no changes and finishes in
about a minute. After a reset, the clusters pull the images they pulled before from the caches, so a slow network
costs only the first start.

**How the install reaches the account.** `lembos-install` asks Floci's DNS and trusts Floci's CA, as a machine in a
company trusts the company's own CA, so it reaches AWS's names as it would on AWS. The clusters Floci starts ask its DNS
too, and the services trust its CA through `global.trustedCertificates`. Nothing in the module, the example or the
chart is set for the emulator. The install adds one thing of its own to the account: it tags the cluster's private
subnets for public load balancers too. Floci chooses a load balancer's subnets from the cluster's own subnets only,
where AWS looks through the whole VPC.

**Who else can reach it.** Floci publishes each cluster's API, and the account's other servers, on every interface of
this machine: the install and the clusters reach them at Docker's host address, 172.17.0.1, and `lab-env.sh` and the
walkthrough at 127.0.0.1. Other machines on your network can reach them too, so run the lab on a network you trust.

### Sign in

| What          | Where                                             |
|---------------|---------------------------------------------------|
| Portal        | `https://portal.dev.localhost:4433`               |
| Identity      | `https://identity.dev.localhost:4433`             |
| GraphQL       | `https://orchestrator.dev.localhost:4433/graphql` |
| Temporal UI   | `https://temporal.dev.localhost:4433`             |
| Grafana       | `https://grafana.dev.localhost:4433`              |
| Floci console | `http://localhost:4500`                           |
| MailPit       | the `mailpit` resource in the dashboard           |

Sign in as `admin@dev.localhost`, with the `admin-password` parameter: reveal it in the dashboard. The lab's values turn
off the rule that an administrator needs an authenticator app as well; a production install keeps it, and its first
sign-in goes to setting one up. Grafana's user is `admin`, its password `lembos-grafana-password` once `lab-env.sh` is
sourced. Its home is the Lembos — All platform dashboard.

To look inside the cluster:

```shell
source scripts/lab-env.sh     # KUBECONFIG for the lab's cluster, and `k` for kubectl in lembos
k get pods
```

On Windows, `call scripts\lab-env.cmd` does the same for the Command Prompt. Either takes an EKS cluster's name, such as
`northwind-dev`, to point at an environment's cluster instead.

### Another platform release, or a changed value

`aspire stop`, then change `appVersion` in `Chart.yaml`, a template, a value in `values.aspire.yaml` or a setting in
`terraform.tfvars`, and `aspire start` again: `lembos-install` applies the change, and the setup job keeps every secret
it made.

### Tear down

```shell
scripts/lab-reset.sh          # stops the app host, then removes the account, what Floci started for it, and MailPit
aspire start                  # a new account, with Lembos installed from nothing
```

On Windows, `scripts\lab-reset.cmd` does the same.

The administrator's password is kept, and so are the image caches. To empty one, remove its volume after `aspire stop`,
such as `docker volume rm lembos-deploy-images-ghcr`. The platform's own app host runs a Floci too; what that one
started is left alone.

### When something is wrong

| Symptom                                   | Look at                                                                                                                                            |
|-------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|
| `lembos-install` fails                    | Its logs in the dashboard: Terraform's own report names the resource it stopped at                                                                 |
| `another operation … is in progress`      | A start that was killed left the release half installed: `k delete secret -l owner=helm,status=pending-install`, then start `lembos-install` again |
| A pod is not ready                        | `k get pods`, then the logs of whichever is not ready                                                                                              |
| The install fails before anything starts  | `k logs job/lembos-setup`: the setup job's own report                                                                                              |
| Nothing answers on `*.dev.localhost:4433` | Something else holds 4433, so `floci-aws` could not publish it                                                                                     |
| The browser warns about the certificate   | The developer certificate is not trusted yet: `aspire certs trust`                                                                                 |
