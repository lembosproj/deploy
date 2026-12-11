{{/* ── Names and labels ── */}}

{{- define "lembos.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "lembos.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* A component's resource name: <fullname>-<component>. */}}
{{- define "lembos.componentName" -}}
{{- printf "%s-%s" (include "lembos.fullname" .root) .component | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "lembos.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "lembos.selectorLabels" -}}
app.kubernetes.io/name: {{ include "lembos.name" .root }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "lembos.labels" -}}
helm.sh/chart: {{ include "lembos.chart" .root }}
{{ include "lembos.selectorLabels" . }}
app.kubernetes.io/part-of: lembos
app.kubernetes.io/version: {{ .root.Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
{{- with .root.Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* ── Images ── */}}

{{/* One of the four service images: <global.image.registry>/<repository>:<tag>. */}}
{{- define "lembos.serviceImage" -}}
{{- $global := .root.Values.global.image -}}
{{- $tag := .image.tag | default $global.tag | default .root.Chart.AppVersion -}}
{{- if $global.registry -}}
{{- printf "%s/%s:%s" $global.registry .image.repository $tag -}}
{{- else -}}
{{- printf "%s:%s" .image.repository $tag -}}
{{- end -}}
{{- end -}}

{{/* A dependency image, which names its own registry. */}}
{{- define "lembos.image" -}}
{{- printf "%s:%s" .repository (toString .tag) -}}
{{- end -}}

{{- define "lembos.imagePullSecrets" -}}
{{- with .Values.global.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* ── Public addresses ── */}}

{{/* The hostname a published component answers on: its `host`, or <component>.<global.domain>. */}}
{{- define "lembos.host" -}}
{{- $values := index .root.Values .component -}}
{{- $values.host | default (printf "%s.%s" .component .root.Values.global.domain) -}}
{{- end -}}

{{/* The origin browsers and the other services address a component by. */}}
{{- define "lembos.origin" -}}
{{- printf "%s://%s%s" .root.Values.global.publicScheme (include "lembos.host" .) (include "lembos.publicPortSuffix" .root) -}}
{{- end -}}

{{/* ":<global.publicPort>", or nothing when browsers use the scheme's default port. */}}
{{- define "lembos.publicPortSuffix" -}}
{{- with .Values.global.publicPort }}:{{ . }}{{ end -}}
{{- end -}}

{{/* The names one Service answers to from inside the cluster, in the form AllowedHosts takes. {root, name} */}}
{{- define "lembos.serviceHosts" -}}
{{- $ns := .root.Release.Namespace -}}
{{- printf "%s;%s.%s;%s.%s.svc;%s.%s.svc.%s" .name .name $ns .name $ns .name $ns .root.Values.global.clusterDomain -}}
{{- end -}}

{{/*
The Host values a component serves, for ASP.NET Core's host filtering: its public hostname, the names its
Service has inside the cluster, and loopback for kubectl port-forward. Nothing else reaches a pod on purpose,
so a request under any other name — a mistaken ingress rule, a stray mesh route — is refused with a 400
rather than served under a hostname the deployment never published and the services would then build
links from. An internal Service's names are added by its component's ConfigMap.
*/}}
{{- define "lembos.allowedHosts" -}}
{{- $service := include "lembos.serviceHosts" (dict "root" .root "name" (include "lembos.componentName" .)) -}}
{{- printf "%s;%s;localhost" (include "lembos.host" .) $service -}}
{{- end -}}

{{/* ── Secrets ── */}}

{{/* The release's own Secret, which the setup job fills — or the one the operator manages instead. */}}
{{- define "lembos.secretName" -}}
{{- .Values.secrets.existingSecret | default (printf "%s-secrets" (include "lembos.fullname" .)) -}}
{{- end -}}

{{/* The kubernetes.io/tls Secret one of `certificates` resolves to. */}}
{{- define "lembos.certificateSecretName" -}}
{{- $certificate := index .root.Values.certificates .name -}}
{{- $certificate.existingSecret | default (printf "%s-%s" (include "lembos.fullname" .root) (.name | kebabcase)) -}}
{{- end -}}

{{/* ── Install mode ── */}}

{{/* The whole release's shape: simple or high-available. */}}
{{- define "lembos.installMode" -}}
{{- $mode := .Values.installMode -}}
{{- if not (has $mode (list "simple" "high-available")) -}}
{{- fail (printf "installMode is %q. It must be simple or high-available." (toString $mode)) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{- define "lembos.highAvailable" -}}
{{- if eq (include "lembos.installMode" .) "high-available" -}}true{{- end -}}
{{- end -}}

{{/*
A component's replica count: its own `replicas`, else one per component in a simple install and two in a
high-available one — the fewest that survive losing a node.
*/}}
{{- define "lembos.replicas" -}}
{{- $values := index .root.Values .component -}}
{{- if kindIs "invalid" $values.replicas -}}
{{- ternary 2 1 (eq (include "lembos.highAvailable" .root) "true") -}}
{{- else -}}
{{- $values.replicas -}}
{{- end -}}
{{- end -}}

{{/*
Whether a component autoscales: its own `autoscaling.enabled`, else only in a high-available install and only
for the two whose load moves — the Orchestrator with the Portal's traffic, the Worker with tool steps. Identity's
load is sign-ins, and the Portal needs sticky sessions before it can be spread wider than its fixed replicas.
*/}}
{{- define "lembos.autoscaling" -}}
{{- $enabled := (index .root.Values .component).autoscaling.enabled -}}
{{- if kindIs "invalid" $enabled -}}
{{- if and (include "lembos.highAvailable" .root) (has .component (list "orchestrator" "worker")) -}}true{{- end -}}
{{- else if $enabled -}}true
{{- end -}}
{{- end -}}

{{/* Whether a component has a PodDisruptionBudget: its own setting, else whenever the install is high-available. */}}
{{- define "lembos.podDisruptionBudget" -}}
{{- $enabled := (index .root.Values .component).podDisruptionBudget.enabled -}}
{{- if kindIs "invalid" $enabled -}}
{{- include "lembos.highAvailable" .root -}}
{{- else if $enabled -}}true
{{- end -}}
{{- end -}}

{{/* ── Dependencies ── */}}

{{/*
A dependency's mode — simple, high-available or external — refusing anything else by name. Empty follows
installMode.
*/}}
{{- define "lembos.mode" -}}
{{- $mode := (index .root.Values .dependency).mode | default (include "lembos.installMode" .root) -}}
{{- if not (has $mode (list "simple" "high-available" "external")) -}}
{{- fail (printf "%s.mode is %q. It must be simple, high-available or external, or empty to follow installMode." .dependency (toString $mode)) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{- define "lembos.postgresql.mode" -}}
{{- include "lembos.mode" (dict "root" . "dependency" "postgresql") -}}
{{- end -}}

{{- define "lembos.redis.mode" -}}
{{- include "lembos.mode" (dict "root" . "dependency" "redis") -}}
{{- end -}}

{{- define "lembos.temporal.mode" -}}
{{- include "lembos.mode" (dict "root" . "dependency" "temporal") -}}
{{- end -}}

{{/*
Where step transcripts are kept: simple (a volume) or external (a bucket or a container). Not "lembos.mode", because
there is no high-available store of the Orchestrator's own files to run — a high-available install keeps them in a
bucket or a container.
*/}}
{{- define "lembos.transcripts.mode" -}}
{{- $mode := .Values.transcripts.mode | default (ternary "external" "simple" (eq (include "lembos.highAvailable" .) "true")) -}}
{{- if not (has $mode (list "simple" "external")) -}}
{{- fail (printf "transcripts.mode is %q. It must be simple or external, or empty to follow installMode." (toString $mode)) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{/* The Secret the bucket's keys are read from, or nothing where the pod's own identity is used. */}}
{{- define "lembos.transcripts.keySecret" -}}
{{- $external := .Values.transcripts.external -}}
{{- if eq $external.provider "azureBlob" -}}
{{- else if $external.existingSecret -}}
{{- $external.existingSecret -}}
{{- else if or $external.accessKeyId .Values.secrets.existingSecret -}}
{{- include "lembos.secretName" . -}}
{{- end -}}
{{- end -}}

{{/*
An upstream chart's resource prefix, by the rule those charts share: fullnameOverride, else the release name
when it already contains the chart's name, else <release>-<name>. Computed here because their Services are
what the services connect to. An aliased dependency is named by its alias.
*/}}
{{- define "lembos.subchartFullname" -}}
{{- if .values.fullnameOverride -}}
{{- .values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .name .values.nameOverride -}}
{{- if contains $name .root.Release.Name -}}
{{- .root.Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .root.Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "lembos.redisHa.fullname" -}}
{{- include "lembos.subchartFullname" (dict "root" . "name" "redis-ha" "values" (index .Values "redis-ha")) -}}
{{- end -}}

{{- define "lembos.temporalHa.fullname" -}}
{{- include "lembos.subchartFullname" (dict "root" . "name" "temporal-ha" "values" (index .Values "temporal-ha")) -}}
{{- end -}}

{{/* The CloudNativePG Cluster, which is also the prefix of its -rw Service. */}}
{{- define "lembos.postgresql.clusterName" -}}
{{- include "lembos.componentName" (dict "root" . "component" "postgresql") -}}
{{- end -}}

{{/* The basic-auth Secret CloudNativePG's owner role authenticates with; the setup job keeps it. */}}
{{- define "lembos.postgresql.appSecret" -}}
{{- printf "%s-app" (include "lembos.postgresql.clusterName" .) -}}
{{- end -}}

{{- define "lembos.postgresql.host" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.componentName" (dict "root" . "component" "postgresql") -}}
{{- else if eq $mode "high-available" -}}
{{- printf "%s-rw" (include "lembos.postgresql.clusterName" .) -}}
{{- else -}}
{{- required "postgresql.external.host is required when postgresql.mode is external" .Values.postgresql.external.host -}}
{{- end -}}
{{- end -}}

{{- define "lembos.postgresql.port" -}}
{{- if eq (include "lembos.postgresql.mode" .) "external" -}}{{- .Values.postgresql.external.port -}}{{- else -}}5432{{- end -}}
{{- end -}}

{{- define "lembos.postgresql.username" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "simple" -}}
{{- .Values.postgresql.simple.username -}}
{{- else if eq $mode "high-available" -}}
{{- .Values.postgresql.highAvailable.owner -}}
{{- else -}}
{{- required "postgresql.external.username is required when postgresql.mode is external" .Values.postgresql.external.username -}}
{{- end -}}
{{- end -}}

{{/* Where the PostgreSQL password is, as a secretKeyRef body. */}}
{{- define "lembos.postgresql.passwordRef" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "high-available" -}}
name: {{ include "lembos.postgresql.appSecret" . }}
key: password
{{- else -}}
{{- $source := ternary .Values.postgresql.simple .Values.postgresql.external (eq $mode "simple") -}}
{{- if $source.existingSecret -}}
name: {{ $source.existingSecret }}
key: {{ $source.existingSecretPasswordKey }}
{{- else -}}
name: {{ include "lembos.secretName" . }}
key: postgres-password
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Npgsql's SSL Mode for this release's PostgreSQL: VerifyFull against the operator's CA when high-available, the
value given for an external server, and nothing for the simple one — the one dependency left plain, because it
is one pod beside the services in their own namespace.
*/}}
{{- define "lembos.postgresql.sslMode" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "high-available" -}}VerifyFull
{{- else if eq $mode "external" -}}{{- .Values.postgresql.external.sslMode -}}
{{- end -}}
{{- end -}}

{{/*
The CA a PostgreSQL connection verifies the server against, as JSON {secretName, key}: the one CloudNativePG
issues the cluster's certificates from, or the one given for an external server. Empty otherwise.
*/}}
{{- define "lembos.postgresql.ca" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "high-available" -}}
{{- toJson (dict "secretName" (printf "%s-ca" (include "lembos.postgresql.clusterName" .)) "key" "ca.crt") -}}
{{- else if and (eq $mode "external") .Values.postgresql.external.ca.secretName -}}
{{- toJson .Values.postgresql.external.ca -}}
{{- else -}}
{{- toJson dict -}}
{{- end -}}
{{- end -}}

{{/* Where the PostgreSQL CA is mounted in every container that connects. */}}
{{- define "lembos.postgresql.caPath" -}}/etc/lembos/postgresql/ca.crt{{- end -}}

{{- define "lembos.postgresql.caVolume" -}}
{{- $ca := include "lembos.postgresql.ca" . | fromJson -}}
{{- with $ca.secretName }}
- name: postgresql-ca
  secret:
    secretName: {{ . }}
    items:
      - key: {{ $ca.key }}
        path: ca.crt
{{- end }}
{{- end -}}

{{- define "lembos.postgresql.caMount" -}}
{{- if (include "lembos.postgresql.ca" . | fromJson).secretName }}
- name: postgresql-ca
  mountPath: {{ include "lembos.postgresql.caPath" . | dir }}
  readOnly: true
{{- end }}
{{- end -}}

{{/*
An Npgsql connection string. The password is spliced in by Kubernetes from LEMBOS_POSTGRES_PASSWORD, which
every container that takes one declares first — dependent environment variables resolve in order.
*/}}
{{- define "lembos.postgresql.connectionString" -}}
{{- $parts := list
  (printf "Host=%s" (include "lembos.postgresql.host" .root))
  (printf "Port=%s" (include "lembos.postgresql.port" .root))
  (printf "Database=%s" .database)
  (printf "Username=%s" (include "lembos.postgresql.username" .root))
  "Password=$(LEMBOS_POSTGRES_PASSWORD)" -}}
{{- with include "lembos.postgresql.sslMode" .root -}}
{{- $parts = append $parts (printf "SSL Mode=%s" .) -}}
{{- end -}}
{{- if (include "lembos.postgresql.ca" .root | fromJson).secretName -}}
{{- $parts = append $parts (printf "Root Certificate=%s" (include "lembos.postgresql.caPath" .root)) -}}
{{- end -}}
{{- if eq (include "lembos.postgresql.mode" .root) "external" -}}
{{- with .root.Values.postgresql.external.extraConnectionParameters -}}
{{- $parts = append $parts (trimSuffix ";" .) -}}
{{- end -}}
{{- end -}}
{{- join ";" $parts -}}
{{- end -}}

{{/*
Temporal's two databases, as JSON, where this release has to make them exist: under a high-available
PostgreSQL, whose owner role cannot create databases, they are Database resources. Read from whichever
Temporal names them, so the two cannot disagree.
*/}}
{{- define "lembos.temporal.databases" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- toJson (list "temporal" "temporal_visibility") -}}
{{- else if eq $mode "high-available" -}}
{{- $stores := (index .Values "temporal-ha").server.config.persistence.datastores -}}
{{- toJson (list $stores.default.sql.databaseName $stores.visibility.sql.databaseName) -}}
{{- else -}}
{{- toJson list -}}
{{- end -}}
{{- end -}}

{{/* redis-ha's HAProxy always routes to the current primary, so the services need no Sentinel awareness. */}}
{{- define "lembos.redis.host" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.componentName" (dict "root" . "component" "redis") -}}
{{- else if eq $mode "high-available" -}}
{{- printf "%s-haproxy" (include "lembos.redisHa.fullname" .) -}}
{{- else -}}
{{- required "redis.external.host is required when redis.mode is external" .Values.redis.external.host -}}
{{- end -}}
{{- end -}}

{{- define "lembos.redis.port" -}}
{{- if eq (include "lembos.redis.mode" .) "external" -}}{{- .Values.redis.external.port -}}{{- else -}}6379{{- end -}}
{{- end -}}

{{/* Whether Redis takes a password. */}}
{{- define "lembos.redis.hasPassword" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if eq $mode "simple" -}}true
{{- else if eq $mode "high-available" -}}{{- if (index .Values "redis-ha").auth -}}true{{- end -}}
{{- else if or .Values.redis.external.password .Values.redis.external.existingSecret -}}true
{{- end -}}
{{- end -}}

{{- define "lembos.redis.passwordRef" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if eq $mode "high-available" -}}
name: {{ (index .Values "redis-ha").existingSecret }}
key: {{ (index .Values "redis-ha").authKey }}
{{- else -}}
{{- $source := ternary .Values.redis.simple .Values.redis.external (eq $mode "simple") -}}
{{- if $source.existingSecret -}}
name: {{ $source.existingSecret }}
key: {{ $source.existingSecretPasswordKey }}
{{- else -}}
name: {{ include "lembos.secretName" . }}
key: redis-password
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Whether the services reach Redis over TLS: HAProxy's, in front of a high-available Redis, or an external
server's. The simple one stays plain, like the simple PostgreSQL.
*/}}
{{- define "lembos.redis.tls" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if and (eq $mode "high-available") (index .Values "redis-ha").haproxy.tls.enabled -}}true
{{- else if and (eq $mode "external") .Values.redis.external.tls -}}true
{{- end -}}
{{- end -}}

{{/* The release's own Secret HAProxy's certificate is issued into, and its CA's. */}}
{{- define "lembos.redis.tlsSecret" -}}
{{- printf "%s-redis-tls" (include "lembos.fullname" .) -}}
{{- end -}}

{{- define "lembos.redis.caSecret" -}}
{{- printf "%s-redis-ca" (include "lembos.fullname" .) -}}
{{- end -}}

{{/*
The CA the services verify Redis's certificate against, as JSON {secretName, key}, or empty for the system's
roots. StackExchange.Redis has no setting for one, so it reaches them through the trust bundle.
*/}}
{{- define "lembos.redis.ca" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if not (include "lembos.redis.tls" .) -}}
{{- toJson dict -}}
{{- else if eq $mode "high-available" -}}
{{- toJson (dict "secretName" (include "lembos.redis.caSecret" .) "key" "ca.crt") -}}
{{- else if .Values.redis.external.ca.secretName -}}
{{- toJson .Values.redis.external.ca -}}
{{- else -}}
{{- toJson dict -}}
{{- end -}}
{{- end -}}

{{/* A StackExchange.Redis configuration string, with the password spliced in from LEMBOS_REDIS_PASSWORD. */}}
{{- define "lembos.redis.connectionString" -}}
{{- $parts := list (printf "%s:%s" (include "lembos.redis.host" .) (include "lembos.redis.port" .)) -}}
{{- if include "lembos.redis.hasPassword" . -}}
{{- $parts = append $parts "password=$(LEMBOS_REDIS_PASSWORD)" -}}
{{- end -}}
{{- if include "lembos.redis.tls" . -}}
{{- $parts = append $parts "ssl=true" -}}
{{- end -}}
{{- join "," $parts -}}
{{- end -}}

{{- define "lembos.temporal.port" -}}
{{- if eq (include "lembos.temporal.mode" .) "external" -}}{{- .Values.temporal.external.port -}}{{- else -}}7233{{- end -}}
{{- end -}}

{{/* host:port, which is what a Temporal client dials — not a URL. */}}
{{- define "lembos.temporal.address" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- printf "%s:7233" (include "lembos.componentName" (dict "root" . "component" "temporal")) -}}
{{- else if eq $mode "high-available" -}}
{{- printf "%s-frontend:7233" (include "lembos.temporalHa.fullname" .) -}}
{{- else -}}
{{- printf "%s:%v" (required "temporal.external.host is required when temporal.mode is external" .Values.temporal.external.host) .Values.temporal.external.port -}}
{{- end -}}
{{- end -}}

{{/*
The frontend's address as a caller in another namespace dials it: KEDA's operator, in its own namespace, resolves a
short Service name against that namespace and finds nothing.
*/}}
{{- define "lembos.temporal.clusterAddress" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- printf "%s.%s.svc:7233" (include "lembos.componentName" (dict "root" . "component" "temporal")) .Release.Namespace -}}
{{- else if eq $mode "high-available" -}}
{{- printf "%s-frontend.%s.svc:7233" (include "lembos.temporalHa.fullname" .) .Release.Namespace -}}
{{- else -}}
{{- include "lembos.temporal.address" . -}}
{{- end -}}
{{- end -}}

{{/*
The name the frontend's certificate is checked against: the Service a client dials, which the certificate
the setup job issues carries — or, for an external frontend, the name given when it differs from the host.
*/}}
{{- define "lembos.temporal.serverName" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.componentName" (dict "root" . "component" "temporal") -}}
{{- else if eq $mode "high-available" -}}
{{- printf "%s-frontend" (include "lembos.temporalHa.fullname" .) -}}
{{- else -}}
{{- .Values.temporal.external.serverName -}}
{{- end -}}
{{- end -}}

{{/* The names the frontend's certificate carries: each Service a client or Temporal's own services dial. */}}
{{- define "lembos.temporal.hosts" -}}
{{- $names := list (include "lembos.temporal.serverName" .) -}}
{{- if eq (include "lembos.temporal.mode" .) "high-available" -}}
{{- $names = append $names (printf "%s-internal-frontend" (include "lembos.temporalHa.fullname" .)) -}}
{{- end -}}
{{- $hosts := list -}}
{{- range $names -}}
{{- $hosts = concat $hosts (include "lembos.serviceHosts" (dict "root" $ "name" .) | splitList ";") -}}
{{- end -}}
{{- toJson $hosts -}}
{{- end -}}

{{/* The kubernetes.io/tls Secret the frontend serves, in the two modes that run Temporal in this release. */}}
{{- define "lembos.temporal.serverSecret" -}}
{{- .Values.temporal.tls.existingSecret | default (printf "%s-temporal-tls" (include "lembos.fullname" .)) -}}
{{- end -}}

{{/* The kubernetes.io/tls Secret the platform presents to the frontend, or nothing where it presents none. */}}
{{- define "lembos.temporal.clientSecret" -}}
{{- if eq (include "lembos.temporal.mode" .) "external" -}}
{{- .Values.temporal.external.clientCertificate.existingSecret -}}
{{- else -}}
{{- .Values.temporal.tls.existingClientSecret | default (printf "%s-temporal-client-tls" (include "lembos.fullname" .)) -}}
{{- end -}}
{{- end -}}

{{/* The CA the frontend's certificate chains to, as JSON {secretName, key}; empty trusts the system's roots. */}}
{{- define "lembos.temporal.ca" -}}
{{- if eq (include "lembos.temporal.mode" .) "external" -}}
{{- if .Values.temporal.external.ca.secretName -}}{{- toJson .Values.temporal.external.ca -}}{{- else -}}{{- toJson dict -}}{{- end -}}
{{- else -}}
{{- toJson (dict "secretName" (include "lembos.temporal.clientSecret" .) "key" "ca.crt") -}}
{{- end -}}
{{- end -}}

{{/* Where a Temporal Cloud API key is, as JSON {secretName, key}, or empty. */}}
{{- define "lembos.temporal.apiKey" -}}
{{- $key := .Values.temporal.external.apiKey -}}
{{- if ne (include "lembos.temporal.mode" .) "external" -}}
{{- toJson dict -}}
{{- else if $key.existingSecret -}}
{{- toJson (dict "secretName" $key.existingSecret "key" $key.key) -}}
{{- else if $key.value -}}
{{- toJson (dict "secretName" (include "lembos.secretName" .) "key" "temporal-api-key") -}}
{{- else -}}
{{- toJson dict -}}
{{- end -}}
{{- end -}}

{{/*
What a Temporal client presents and trusts, to each service that is one — see TemporalConfig in the platform.
PEM from the Secrets as they stand, as the Data Protection certificates are passed.
*/}}
{{- define "lembos.temporalEnv" -}}
{{- with include "lembos.temporal.ca" . | fromJson }}
{{- if .secretName }}
{{ include "lembos.secretEnv" (dict "name" "Temporal__ServerCaCertificatePem" "secret" .secretName "key" .key) }}
{{- end }}
{{- end }}
{{- with include "lembos.temporal.clientSecret" . }}
{{ include "lembos.secretEnv" (dict "name" "Temporal__ClientCertificatePem" "secret" . "key" "tls.crt") }}
{{ include "lembos.secretEnv" (dict "name" "Temporal__ClientPrivateKeyPem" "secret" . "key" "tls.key") }}
{{- end }}
{{- with include "lembos.temporal.apiKey" . | fromJson }}
{{- if .secretName }}
{{ include "lembos.secretEnv" (dict "name" "Temporal__ApiKey" "secret" .secretName "key" .key) }}
{{- end }}
{{- end }}
{{- if eq (include "lembos.temporal.mode" .) "external" }}
{{- with .Values.temporal.external.serverName }}
- name: Temporal__ServerName
  value: {{ . | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
The platform's declared machine accounts, by client id — the platform's BuiltInServiceAccounts.All. Each holds a key
pair the setup job mints: it signs its token requests with the private half, and Identity registers only the public
one.
*/}}
{{- define "lembos.machineAccounts" -}}
["drift-reconciler", "directory-synchronizer", "execution-agent", "agent-runner", "portal-watcher", "notifier"]
{{- end -}}

{{/*
The relay the platform's mail leaves through, as {"name", "entry"} JSON: the declared credential marked uses.mail, or
{} when none is. validate.yaml refuses two, so the first found is the one.
*/}}
{{- define "lembos.mail.relay" -}}
{{- $found := dict -}}
{{- range $name, $entry := include "lembos.credentials.declared" . | fromJson -}}
{{- if and (not $found) ($entry.uses | default dict).mail -}}
{{- $found = dict "name" $name "entry" $entry -}}
{{- end -}}
{{- end -}}
{{- toJson $found -}}
{{- end -}}

{{/*
Whether the release's MailPit is the relay, as the app host's is when nothing else is declared: "true" or empty. The
Orchestrator is then told of it as a credential, so mail leaves through the same broker it would anywhere else.
*/}}
{{- define "lembos.mail.mailpit" -}}
{{- if and .Values.mailpit.enabled (not (include "lembos.mail.relay" . | fromJson)) -}}true{{- end -}}
{{- end -}}

{{/*
Egress to the relay, for the Worker that sends through it and the Orchestrator that checks it: wherever it resolves, on
the port its url names or, without one, the port the platform dials for its protection — 465 for TLS, 25 in clear, 587
for STARTTLS. Or to the release's MailPit. Empty when there is neither.
*/}}
{{- define "lembos.smtpEgress" -}}
{{- $relay := include "lembos.mail.relay" . | fromJson -}}
{{- if $relay }}
{{- $url := urlParse (toString ($relay.entry.url | default "")) -}}
{{- $security := $relay.entry.security | default "StartTls" -}}
{{- $port := regexFind ":[0-9]+$" $url.host | trimPrefix ":" -}}
{{- if not $port -}}
{{- $port = ternary "465" (ternary "25" "587" (eq $security "None")) (or (eq $url.scheme "smtps") (eq $security "Tls")) -}}
{{- end }}
# The relay, wherever it resolves. And HTTP, because the TLS handshake checks the relay's certificate: its issuer and
# revocation lists are published over plain HTTP, and without them the Orchestrator's check of the relay hangs.
- ports:
    - {protocol: TCP, port: {{ $port }}}
    - {protocol: TCP, port: 80}
{{- else if include "lembos.mail.mailpit" . }}
- to:
    {{- include "lembos.peer" (dict "root" . "component" "mailpit") | nindent 4 }}
  ports:
    - {protocol: TCP, port: 1025}
{{- end }}
{{- end -}}

{{/* ── Listeners ── */}}

{{/* certificates or mesh, refusing anything else by name. */}}
{{- define "lembos.listeners.mode" -}}
{{- $mode := .Values.listeners.mode -}}
{{- if not (has $mode (list "certificates" "mesh")) -}}
{{- fail (printf "listeners.mode is %q. It must be certificates or mesh." (toString $mode)) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{- define "lembos.listeners.tls" -}}
{{- if eq (include "lembos.listeners.mode" .) "certificates" -}}true{{- end -}}
{{- end -}}

{{/* The port every service's public listener — and its Service — uses: HTTPS on 8443, or plain under a mesh. */}}
{{- define "lembos.listeners.port" -}}
{{- ternary 8443 8080 (eq (include "lembos.listeners.tls" .) "true") -}}
{{- end -}}

{{- define "lembos.listeners.scheme" -}}
{{- ternary "https" "http" (eq (include "lembos.listeners.tls" .) "true") -}}
{{- end -}}

{{/* The certificate every service presents, and the Secret holding the CA every caller verifies it against. */}}
{{- define "lembos.listeners.secretName" -}}
{{- .Values.listeners.existingSecret | default (printf "%s-service-tls" (include "lembos.fullname" .)) -}}
{{- end -}}

{{- define "lembos.listeners.caSecretName" -}}
{{- .Values.listeners.existingSecret | default (printf "%s-service-ca" (include "lembos.fullname" .)) -}}
{{- end -}}

{{/* The names the services' certificate carries: every Service a caller dials one of them by. */}}
{{- define "lembos.listeners.hosts" -}}
{{- $hosts := list -}}
{{- range $component := list "identity" "identity-internal" "orchestrator" "orchestrator-internal" "portal" "worker" -}}
{{- $name := include "lembos.componentName" (dict "root" $ "component" $component) -}}
{{- $hosts = concat $hosts (include "lembos.serviceHosts" (dict "root" $ "name" $name) | splitList ";") -}}
{{- end -}}
{{- toJson $hosts -}}
{{- end -}}

{{/* The platform's Listeners section — see ListenersConfig in the platform. */}}
{{- define "lembos.listeners.settings" -}}
{{- if include "lembos.listeners.tls" . -}}
{{- toJson (dict "CertificatePath" "/etc/lembos/tls/tls.crt" "PrivateKeyPath" "/etc/lembos/tls/tls.key") -}}
{{- else -}}
{{- toJson (dict "EncryptedByMesh" true) -}}
{{- end -}}
{{- end -}}

{{/*
The ports a service listens on: its public listener (none for the Worker), any extra one (an internal
listener), and the management port, which is plain HTTP and serves the health endpoints alone. {root, public, extra}
*/}}
{{- define "lembos.listeners.env" -}}
{{- $root := .root -}}
{{- $served := list -}}
{{- if .public -}}{{- $served = append $served (include "lembos.listeners.port" $root) -}}{{- end -}}
{{- with .extra -}}{{- $served = append $served (toString .) -}}{{- end -}}
{{- $plain := list (toString $root.Values.listeners.managementPort) -}}
{{- $tls := list -}}
{{- if include "lembos.listeners.tls" $root -}}{{- $tls = $served -}}{{- else -}}{{- $plain = concat $served $plain -}}{{- end }}
{{- with $tls }}
- name: ASPNETCORE_HTTPS_PORTS
  value: {{ join ";" . | quote }}
{{- end }}
- name: ASPNETCORE_HTTP_PORTS
  value: {{ join ";" $plain | quote }}
{{- end -}}

{{- define "lembos.listeners.containerPorts" -}}
{{- if .public }}
- name: {{ include "lembos.listeners.scheme" .root }}
  containerPort: {{ include "lembos.listeners.port" .root }}
  protocol: TCP
{{- end }}
- name: management
  containerPort: {{ .root.Values.listeners.managementPort }}
  protocol: TCP
{{- end -}}

{{- define "lembos.listeners.volume" -}}
{{- if include "lembos.listeners.tls" . }}
- name: listener-tls
  secret:
    secretName: {{ include "lembos.listeners.secretName" . }}
    items:
      - {key: tls.crt, path: tls.crt}
      - {key: tls.key, path: tls.key}
{{- end }}
{{- end -}}

{{- define "lembos.listeners.mount" -}}
{{- if include "lembos.listeners.tls" . }}
- name: listener-tls
  mountPath: /etc/lembos/tls
  readOnly: true
{{- end }}
{{- end -}}

{{/* A service pod's labels and annotations under a mesh that enrols pods. {root, kind: podLabels|podAnnotations} */}}
{{- define "lembos.listeners.meshMetadata" -}}
{{- if not (include "lembos.listeners.tls" .root) }}
{{- with index .root.Values.listeners.mesh .kind }}
{{- toYaml . }}
{{- end }}
{{- end }}
{{- end -}}

{{/* ── Environment shared by the four services ── */}}

{{/* A secretKeyRef environment variable. */}}
{{- define "lembos.secretEnv" -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secret }}
      key: {{ .key }}
{{- end -}}

{{- define "lembos.postgresEnv" -}}
- name: LEMBOS_POSTGRES_PASSWORD
  valueFrom:
    secretKeyRef:
      {{- include "lembos.postgresql.passwordRef" . | nindent 6 }}
{{- end -}}

{{- define "lembos.redisEnv" -}}
{{- if include "lembos.redis.hasPassword" . }}
- name: LEMBOS_REDIS_PASSWORD
  valueFrom:
    secretKeyRef:
      {{- include "lembos.redis.passwordRef" . | nindent 6 }}
{{- end }}
- name: ConnectionStrings__cache
  value: {{ include "lembos.redis.connectionString" . | quote }}
{{- end -}}

{{/* A Data Protection key-protection certificate, as the PEM pair every service accepts. */}}
{{- define "lembos.keyProtectionEnv" -}}
{{- $secret := include "lembos.certificateSecretName" (dict "root" .root "name" .name) -}}
{{ include "lembos.secretEnv" (dict "name" "DataProtection__KeyProtectionCertificatePem" "secret" $secret "key" "tls.crt") }}
{{ include "lembos.secretEnv" (dict "name" "DataProtection__KeyProtectionPrivateKeyPem" "secret" $secret "key" "tls.key") }}
{{- end -}}

{{/*
Settings every .NET service reads from its environment rather than its appsettings: the host's own
variables, which are read before any settings file is.
*/}}
{{- define "lembos.hostEnv" -}}
- name: ASPNETCORE_ENVIRONMENT
  value: {{ .root.Values.global.environment | quote }}
- name: OTEL_SERVICE_NAME
  value: {{ .component | quote }}
# The pod's own Kubernetes identity on every signal, as an in-cluster collector's k8sattributes processor would
# add it — so telemetry can go straight to a collector anywhere and still say which pod sent it.
- name: K8S_POD_NAME
  valueFrom:
    fieldRef: {fieldPath: metadata.name}
- name: K8S_NODE_NAME
  valueFrom:
    fieldRef: {fieldPath: spec.nodeName}
- name: OTEL_RESOURCE_ATTRIBUTES
  value: {{ printf "service.namespace=lembos,deployment.environment=%s,service.instance.id=$(K8S_POD_NAME),k8s.namespace.name=%s,k8s.deployment.name=%s,k8s.pod.name=$(K8S_POD_NAME),k8s.container.name=%s,k8s.node.name=$(K8S_NODE_NAME)" .root.Values.global.environment .root.Release.Namespace (include "lembos.componentName" .) .component | quote }}
{{- with .root.Values.global.otel }}
{{- if .endpoint }}
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: {{ .endpoint | quote }}
- name: OTEL_EXPORTER_OTLP_PROTOCOL
  value: {{ .protocol | quote }}
{{- with .headers }}
- name: OTEL_EXPORTER_OTLP_HEADERS
  value: {{ . | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
The settings file name. Environment-specific, so it layers over the appsettings.json the image ships —
which carries the OIDC client registry and log levels — rather than replacing it.
*/}}
{{- define "lembos.settingsFile" -}}
{{- printf "appsettings.%s.json" .Values.global.environment -}}
{{- end -}}

{{/* Settings every service takes, as JSON for the caller to merge. */}}
{{- define "lembos.commonSettings" -}}
{{- toJson (dict
  "HealthChecks" (dict "Enabled" true "Port" (int .Values.listeners.managementPort))
  "Listeners" (include "lembos.listeners.settings" . | fromJson)
  "UserManagement" (dict "Mode" .Values.platform.userManagement.mode)
  "ForwardedHeaders" (dict
    "KnownNetworks" .Values.global.forwardedHeaders.knownNetworks
    "KnownProxies" .Values.global.forwardedHeaders.knownProxies
    "TrustAnySource" .Values.global.forwardedHeaders.trustAnySource)) -}}
{{- end -}}

{{/* The trigger dispatcher's settings, to the two services that hold a trigger table — as JSON. */}}
{{- define "lembos.workflowTriggerSettings" -}}
{{- with .Values.platform.workflowTriggers -}}
{{- toJson (dict
  "Enabled" .enabled
  "PollInterval" .pollInterval
  "BatchSize" .batchSize
  "LeaseDuration" .leaseDuration
  "InitialRetryDelay" .initialRetryDelay
  "MaximumRetryDelay" .maximumRetryDelay) -}}
{{- end -}}
{{- end -}}

{{/*
A component's rate-limit windows as its settings name them: each `{permitLimit, window}` under its key, capitalised,
so `queryCost` reaches the service as `QueryCost`. Everything in the map passed is a window.
*/}}
{{- define "lembos.rateLimitWindows" -}}
{{- $windows := dict -}}
{{- range $name, $window := . -}}
{{- $_ := set $windows (title $name) (dict "PermitLimit" (int $window.permitLimit) "Window" $window.window) -}}
{{- end -}}
{{- toJson $windows -}}
{{- end -}}

{{/*
The ConfigMap holding a component's share of the platform contract, as an appsettings file. Secrets are never in it:
they arrive as environment variables from Secrets, which override anything here.
*/}}
{{- define "lembos.settingsConfigMap" -}}
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "lembos.componentName" .ctx }}
  namespace: {{ .ctx.root.Release.Namespace }}
  labels:
    {{- include "lembos.labels" .ctx | nindent 4 }}
data:
  {{ include "lembos.settingsFile" .ctx.root }}: |
    {{- toPrettyJson .settings | nindent 4 }}
{{- end -}}

{{/* Where the settings file is mounted: beside the service's own appsettings.json. */}}
{{- define "lembos.settingsMount" -}}
- name: settings
  mountPath: /app/{{ include "lembos.settingsFile" . }}
  subPath: {{ include "lembos.settingsFile" . }}
  readOnly: true
{{- end -}}

{{- define "lembos.settingsVolume" -}}
- name: settings
  configMap:
    name: {{ include "lembos.componentName" . }}
{{- end -}}

{{/* ── Pod pieces shared by the four services ── */}}

{{/*
The CAs the services trust beyond the image's own, as a JSON list of projected-volume sources: the bundle named
in global.trustedCertificates and the CA this chart generated for the ingress, the CA the services' own
certificate chains to, and Redis's. Both of the first two when both are set: a bundle of the installation's own,
for its mail relay or registry, does not hold the generated CA, and without it the services cannot reach Identity
through the ingress. Each of the chart's own lands under a file name of its own, so no two
sources collide in the one directory.
*/}}
{{- define "lembos.trust" -}}
{{- $sources := list -}}
{{- $trust := .Values.global.trustedCertificates -}}
{{- $items := list -}}
{{- range $trust.keys -}}{{- $items = append $items (dict "key" . "path" .) -}}{{- end -}}
{{- if $trust.secretName -}}
{{- $sources = append $sources (dict "secret" (dict "name" $trust.secretName "items" $items)) -}}
{{- else if $trust.configMapName -}}
{{- $sources = append $sources (dict "configMap" (dict "name" $trust.configMapName "items" $items)) -}}
{{- end -}}
{{- if and .Values.ingress.tls.enabled .Values.ingress.tls.generate -}}
{{- $sources = append $sources (dict "secret" (dict "name" (printf "%s-ingress-ca" (include "lembos.fullname" .)) "items" (list (dict "key" "ca.crt" "path" "ingress-ca.crt")))) -}}
{{- end -}}
{{- if include "lembos.listeners.tls" . -}}
{{- $sources = append $sources (dict "secret" (dict "name" (include "lembos.listeners.caSecretName" .) "items" (list (dict "key" "ca.crt" "path" "service-ca.crt")))) -}}
{{- end -}}
{{- with include "lembos.redis.ca" . | fromJson -}}
{{- if .secretName -}}
{{- $sources = append $sources (dict "secret" (dict "name" .secretName "items" (list (dict "key" .key "path" "redis-ca.crt")))) -}}
{{- end -}}
{{- end -}}
{{- toJson $sources -}}
{{- end -}}

{{- define "lembos.trustVolume" -}}
{{- with include "lembos.trust" . | fromJsonArray }}
- name: trusted-certificates
  projected:
    sources:
      {{- range . }}
      {{- range $type, $source := . }}
      - {{ $type }}:
          name: {{ $source.name }}
          {{- with $source.items }}
          items:
            {{- toYaml . | nindent 12 }}
          {{- end }}
      {{- end }}
      {{- end }}
{{- end }}
{{- end -}}

{{- define "lembos.trustMount" -}}
{{- if include "lembos.trust" . | fromJsonArray }}
- name: trusted-certificates
  mountPath: /etc/lembos/trust
  readOnly: true
{{- end }}
{{- end -}}

{{/* .NET reads every file in each SSL_CERT_DIR entry, so a mounted bundle needs no c_rehash; Go, the Temporal UI's language, does too. */}}
{{- define "lembos.trustEnv" -}}
{{- if include "lembos.trust" . | fromJsonArray }}
- name: SSL_CERT_DIR
  value: /etc/ssl/certs:/etc/lembos/trust
{{- end }}
{{- end -}}

{{/*
The platform's .NET images have no init process, so the pod's pause container is made PID 1 instead of the app. As
PID 1 the app would ignore SIGABRT, which is how .NET ends a process on an unhandled exception, so a service that failed
to start would hang "Running" instead of restarting.
*/}}
{{- define "lembos.dotnetProcess" -}}
shareProcessNamespace: true
{{- end -}}

{{/*
Probes for a .NET service on its management port, the one listener the health endpoints answer on: /alive says
the process answers, /health that its dependencies do. The startup probe allows for migrations, which run
before the service reports ready. Each carries the Service name as Host, because the kubelet otherwise sends
the pod's IP — a name the service's host filtering (lembos.allowedHosts) refuses, which would read as a
service that never came up. {root, component}
*/}}
{{- define "lembos.probes" -}}
{{- $host := include "lembos.componentName" . -}}
startupProbe:
  httpGet: {path: /alive, port: management, httpHeaders: [{name: Host, value: {{ $host | quote }}}]}
  periodSeconds: 5
  failureThreshold: 60
livenessProbe:
  httpGet: {path: /alive, port: management, httpHeaders: [{name: Host, value: {{ $host | quote }}}]}
  periodSeconds: 10
  timeoutSeconds: 5
  failureThreshold: 3
readinessProbe:
  httpGet: {path: /health, port: management, httpHeaders: [{name: Host, value: {{ $host | quote }}}]}
  periodSeconds: 10
  timeoutSeconds: 5
  failureThreshold: 3
{{- end -}}

{{/*
Scheduling for one component, falling back to the global settings. In a high-available install a component
with no affinity of its own prefers a node none of its replicas is on, so losing a node loses one of them.
*/}}
{{- define "lembos.scheduling" -}}
{{- with (.values.nodeSelector | default .root.Values.global.nodeSelector) }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with (.values.tolerations | default .root.Values.global.tolerations) }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with (.values.affinity | default .root.Values.global.affinity) }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- else }}
{{- if and .component (include "lembos.highAvailable" .root) }}
affinity:
  podAntiAffinity:
    preferredDuringSchedulingIgnoredDuringExecution:
      - weight: 100
        podAffinityTerm:
          topologyKey: kubernetes.io/hostname
          labelSelector:
            matchLabels:
              {{- include "lembos.selectorLabels" . | nindent 14 }}
{{- end }}
{{- end }}
{{- with .root.Values.global.hostAliases }}
hostAliases:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* ── Network policy peers ── */}}

{{- define "lembos.peer" -}}
- podSelector:
    matchLabels:
      {{- include "lembos.selectorLabels" . | nindent 6 }}
{{- end -}}

{{- define "lembos.ingressControllerPeer" -}}
- namespaceSelector:
    {{- toYaml .Values.networkPolicy.ingressController.namespaceSelector | nindent 4 }}
  podSelector:
    {{- toYaml (.Values.networkPolicy.ingressController.podSelector | default dict) | nindent 4 }}
{{- end -}}

{{/*
Temporal's frontend admits KEDA's operator only while KEDA scales the Worker (worker/scaledobject.yaml, under the same
condition): its scalers read the queues' backlog there, from a namespace of its own.
*/}}
{{- define "lembos.kedaOperatorIngress" -}}
{{- if and (include "lembos.autoscaling" (dict "root" . "component" "worker")) (eq (default "hpa" .Values.worker.autoscaling.scaler) "keda") -}}
- from:
    - namespaceSelector:
        {{- toYaml .Values.networkPolicy.kedaOperator.namespaceSelector | nindent 8 }}
      podSelector:
        {{- toYaml (.Values.networkPolicy.kedaOperator.podSelector | default dict) | nindent 8 }}
  ports:
    - {protocol: TCP, port: 7233}
{{- end -}}
{{- end -}}

{{/* Egress every pod gets: DNS. */}}
{{- define "lembos.dnsEgress" -}}
- to:
    - namespaceSelector:
        {{- toYaml .Values.networkPolicy.dns.namespaceSelector | nindent 8 }}
      podSelector:
        {{- toYaml .Values.networkPolicy.dns.podSelector | nindent 8 }}
  ports:
    - {protocol: UDP, port: 53}
    - {protocol: TCP, port: 53}
{{- with .Values.networkPolicy.dns.nodeLocal }}
{{- if and .enabled (eq .mode "cidrs") }}
# The cache on the node, which pods ask instead of kube-dns.
- to:
    {{- range .cidrs }}
    - ipBlock: {cidr: {{ . }}}
    {{- end }}
  ports:
    - {protocol: UDP, port: 53}
    - {protocol: TCP, port: 53}
{{- end }}
{{- end }}
{{- end -}}

{{- define "lembos.otelEgress" -}}
{{- with .Values.global.otel.endpoint }}
{{- $port := regexFind ":[0-9]+$" (urlParse .).host | trimPrefix ":" | default (ternary "4317" "4318" (eq $.Values.global.otel.protocol "grpc")) }}
# Telemetry, on the OTLP endpoint's port wherever it resolves: a collector in the cluster or beyond it.
- ports:
    - {protocol: TCP, port: {{ $port }}}
{{- end }}
{{- end -}}

{{/*
Egress to Identity's public origin, where the services fetch discovery documents and tokens: it is the issuer they
validate, so it cannot be the Service instead. Depending on the CNI, that traffic is seen addressed to the ingress
controller's pods or to its load balancer, so both are allowed. A load balancer whose status names no address, as an
AWS Network Load Balancer's does, is always reached as itself, on the public port.
*/}}
{{- define "lembos.publicOriginEgress" -}}
- to:
    {{- include "lembos.ingressControllerPeer" . | nindent 4 }}
{{- with .Values.networkPolicy.externalHttps }}
{{- $ports := list }}
{{- range .ports }}{{ $ports = append $ports (toString .) }}{{ end }}
{{- with $.Values.global.publicPort }}{{ if not (has (toString .) $ports) }}{{ $ports = append $ports (toString .) }}{{ end }}{{ end }}
- to:
    {{- range .cidrs }}
    - ipBlock:
        cidr: {{ . }}
    {{- end }}
  ports:
    {{- range $ports }}
    - {protocol: TCP, port: {{ . }}}
    {{- end }}
{{- end }}
{{- end -}}

{{/*
The pods behind a dependency, as a NetworkPolicy peer: the release's own, an upstream chart's or the
operator's by the labels they set, or anywhere for an external service.
*/}}
{{- define "lembos.postgresqlPeer" -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.peer" (dict "root" . "component" "postgresql") -}}
{{- else if eq $mode "high-available" -}}
- podSelector:
    matchLabels:
      cnpg.io/cluster: {{ include "lembos.postgresql.clusterName" . }}
{{- else -}}
- ipBlock:
    cidr: 0.0.0.0/0
{{- end -}}
{{- end -}}

{{- define "lembos.redisPeer" -}}
{{- $mode := include "lembos.redis.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.peer" (dict "root" . "component" "redis") -}}
{{- else if eq $mode "high-available" -}}
- podSelector:
    matchLabels:
      app: {{ (index .Values "redis-ha").nameOverride | default "redis-ha" }}-haproxy
      release: {{ .Release.Name }}
{{- else -}}
- ipBlock:
    cidr: 0.0.0.0/0
{{- end -}}
{{- end -}}

{{/* The official chart's pods — every service and the schema job — by the labels it sets. */}}
{{- define "lembos.temporalHaPodLabels" -}}
app.kubernetes.io/name: {{ (index .Values "temporal-ha").nameOverride | default "temporal-ha" }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Whatever answers on Temporal's frontend port. */}}
{{- define "lembos.temporalPeer" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.peer" (dict "root" . "component" "temporal") -}}
{{- else if eq $mode "high-available" -}}
- podSelector:
    matchLabels:
      {{- include "lembos.temporalHaPodLabels" . | nindent 6 }}
      app.kubernetes.io/component: frontend
{{- else -}}
- ipBlock:
    cidr: 0.0.0.0/0
{{- end -}}
{{- end -}}

{{/* Every Temporal pod that opens connections to PostgreSQL. */}}
{{- define "lembos.temporalServerPeer" -}}
{{- $mode := include "lembos.temporal.mode" . -}}
{{- if eq $mode "simple" -}}
{{- include "lembos.peer" (dict "root" . "component" "temporal") -}}
{{- else if eq $mode "high-available" -}}
- podSelector:
    matchLabels:
      {{- include "lembos.temporalHaPodLabels" . | nindent 6 }}
{{- end -}}
{{- end -}}

{{- define "lembos.postgresqlEgress" -}}
- to:
    {{- include "lembos.postgresqlPeer" . | nindent 4 }}
  ports:
    - {protocol: TCP, port: {{ include "lembos.postgresql.port" . }}}
{{- end -}}

{{- define "lembos.redisEgress" -}}
- to:
    {{- include "lembos.redisPeer" . | nindent 4 }}
  ports:
    - {protocol: TCP, port: {{ include "lembos.redis.port" . }}}
{{- end -}}

{{- define "lembos.temporalEgress" -}}
- to:
    {{- include "lembos.temporalPeer" . | nindent 4 }}
  ports:
    - {protocol: TCP, port: {{ include "lembos.temporal.port" . }}}
{{- end -}}

{{/*
Every published route, as JSON: the three services, and the two developer UIs when they are on. One list, so
the Ingresses, the HTTPRoutes and the generated certificate's names cannot disagree about what is published.
Neither internal listener is ever in it.
*/}}
{{- define "lembos.routes" -}}
{{- $routes := list -}}
{{- range $component := list "identity" "orchestrator" "portal" -}}
{{- $values := index $.Values $component -}}
{{- if $values.ingress.enabled -}}
{{- $routes = append $routes (dict
  "component" $component
  "host" (include "lembos.host" (dict "root" $ "component" $component))
  "annotations" ($values.ingress.annotations | default dict)
  "longLived" (eq $component "portal")
  "tls" (eq (include "lembos.listeners.tls" $) "true")
  "portName" (include "lembos.listeners.scheme" $)
  "port" (int (include "lembos.listeners.port" $))) -}}
{{- end -}}
{{- end -}}
{{- with .Values.temporal.ui -}}
{{- if and .enabled .ingress.enabled -}}
{{- $routes = append $routes (dict
  "component" "temporal-ui"
  "host" (include "lembos.temporal.uiHost" $)
  "annotations" (.ingress.annotations | default dict)
  "longLived" false
  "tls" false
  "portName" "http"
  "port" 8080) -}}
{{- end -}}
{{- end -}}
{{- with .Values.mailpit -}}
{{- if and .enabled .ingress.enabled -}}
{{- $routes = append $routes (dict
  "component" "mailpit"
  "host" (.ingress.host | default (printf "mail.%s" $.Values.global.domain))
  "annotations" (.ingress.annotations | default dict)
  "longLived" true
  "tls" false
  "portName" "http"
  "port" 8080) -}}
{{- end -}}
{{- end -}}
{{- toJson $routes -}}
{{- end -}}

{{/*
What an ingress controller needs to reach a service's HTTPS listener and verify it, as Ingress annotations:
ingress-nginx's, which other controllers ignore. Traefik reads its own from the Service (see its template). A
controller that is neither takes its equivalent from ingress.annotations. {root, component}
*/}}
{{- define "lembos.backendTlsAnnotations" -}}
{{- toJson (dict
  "nginx.ingress.kubernetes.io/backend-protocol" "HTTPS"
  "nginx.ingress.kubernetes.io/proxy-ssl-verify" "on"
  "nginx.ingress.kubernetes.io/proxy-ssl-secret" (printf "%s/%s" .root.Release.Namespace (include "lembos.listeners.caSecretName" .root))
  "nginx.ingress.kubernetes.io/proxy-ssl-name" (include "lembos.componentName" .)
  "nginx.ingress.kubernetes.io/proxy-ssl-server-name" "on") -}}
{{- end -}}

{{/* Where Traefik's CRDs are installed, the annotations that have Traefik speak HTTPS to a service's listener and verify it
through the ServersTransport beside it. {root, component} */}}
{{- define "lembos.serviceTraefikAnnotations" -}}
{{- if and (include "lembos.listeners.tls" .root) (.root.Capabilities.APIVersions.Has "traefik.io/v1alpha1/ServersTransport") }}
annotations:
  traefik.ingress.kubernetes.io/service.serversscheme: https
  traefik.ingress.kubernetes.io/service.serverstransport: {{ printf "%s-%s@kubernetescrd" .root.Release.Namespace (include "lembos.componentName" .) }}
{{- end }}
{{- end -}}

{{/* The UI's hostname, which its sign-in redirects back to. */}}
{{- define "lembos.temporal.uiHost" -}}
{{- .Values.temporal.ui.ingress.host | default (printf "temporal.%s" .Values.global.domain) -}}
{{- end -}}

{{- define "lembos.temporal.uiOrigin" -}}
{{- printf "%s://%s%s" .Values.global.publicScheme (include "lembos.temporal.uiHost" .) (include "lembos.publicPortSuffix" .) -}}
{{- end -}}

{{/*
Whether the UI signs people in through Identity: where it is published. Reached by port-forward, Identity's callback
at the UI's hostname would lead nowhere, so the client is neither registered nor listed.
*/}}
{{- define "lembos.temporal.uiAuth" -}}
{{- if and .Values.temporal.ui.enabled .Values.temporal.ui.auth.enabled .Values.temporal.ui.ingress.enabled -}}true{{- end -}}
{{- end -}}

{{/* The TLS Secret an Ingress host is served with. */}}
{{- define "lembos.ingressTlsSecret" -}}
{{- $tls := .root.Values.ingress.tls -}}
{{- if $tls.secretName -}}
{{- $tls.secretName -}}
{{- else if $tls.generate -}}
{{- printf "%s-ingress-tls" (include "lembos.fullname" .root) -}}
{{- else -}}
{{- printf "%s-tls" .host -}}
{{- end -}}
{{- end -}}

{{/* ── Sign-in and the directory ── */}}

{{/* The enabled sign-in entries, by name, as JSON. */}}
{{- define "lembos.signIn.enabled" -}}
{{- $enabled := dict -}}
{{- range $name, $entry := .Values.platform.integrations.signIn -}}
{{- if $entry.enabled -}}
{{- $_ := set $enabled $name $entry -}}
{{- end -}}
{{- end -}}
{{- toJson $enabled -}}
{{- end -}}

{{/*
The sign-in entry the directory is read through, as {"name", "type"} JSON, or {} when the release reads no
directory. Matched ignoring case, as the platform's contract matches it; the name is returned as the entry spells
it, because that spelling is what Identity links every account by.
*/}}
{{- define "lembos.directory.entry" -}}
{{- $found := dict -}}
{{- if eq (lower .Values.platform.userManagement.mode) "directorysourced" -}}
{{- range $name, $entry := .Values.platform.integrations.signIn -}}
{{- if and $entry.enabled (eq (lower $name) (lower $.Values.platform.directory.provider)) -}}
{{- $found = dict "name" $name "type" ($entry.type | default "Generic") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $found -}}
{{- end -}}

{{/* The credentials the installation declares, by name, as JSON: every entry not turned off. */}}
{{- define "lembos.credentials.declared" -}}
{{- $declared := dict -}}
{{- range $name, $entry := .Values.platform.integrations.credentials -}}
{{- if ne (toString $entry.enabled) "false" -}}
{{- $_ := set $declared $name $entry -}}
{{- end -}}
{{- end -}}
{{- toJson $declared -}}
{{- end -}}

{{/*
Whether a declared credential has a secret to hold: "true" or empty. A role is let in by its trust policy, an
impersonated account by the Orchestrator's own Google identity, and an ambient identity is the worker's own, so none
of them has one; a mail relay has one only with a login — its password. Nothing asks for credential-<name>-secret
otherwise. The platform's CredentialIdentity.HoldsSecretFor says this; keep the list here the same.
*/}}
{{- define "lembos.credentials.holdsSecret" -}}
{{- $type := .type | default "HttpsToken" -}}
{{- $secretless := list "AwsRole" "AwsAmbient" "AzureAmbient" "GcpImpersonation" "GcpAmbient" -}}
{{- if not (or (has $type $secretless) (and (eq $type "SmtpRelay") (not .username))) -}}true{{- end -}}
{{- end -}}

{{/* The Secret holding one installation credential's secret: its own existingSecret, or the release's. */}}
{{- define "lembos.credentialSecretName" -}}
{{- $given := index (.root.Values.secrets.credentials | default dict) .name | default dict -}}
{{- $given.existingSecret | default (include "lembos.secretName" .root) -}}
{{- end -}}

{{/* The Secret holding one sign-in entry's client: its own existingSecret, or the release's. */}}
{{- define "lembos.signInSecretName" -}}
{{- $given := index (.root.Values.secrets.signIn | default dict) .name | default dict -}}
{{- $given.existingSecret | default (include "lembos.secretName" .root) -}}
{{- end -}}

{{/* A selector list as the settings Identity and the Worker bind: only the fields that say something. */}}
{{- define "lembos.selectors" -}}
{{- $selectors := dict -}}
{{- with .email -}}{{- $_ := set $selectors "Email" . -}}{{- end -}}
{{- with .name -}}{{- $_ := set $selectors "Name" . -}}{{- end -}}
{{- toJson $selectors -}}
{{- end -}}

{{/* ── Alerts ── */}}

{{/*
A duration as Prometheus writes it, with one unit — 90s, 10m, 1h, 1d — checked here, so a mistyped value fails the
install naming it rather than the Prometheus Operator's admission of the rule. Takes the value and its path.
*/}}
{{- define "lembos.duration" -}}
{{- $value := toString .value -}}
{{- if not (regexMatch "^[0-9]+[smhd]$" $value) -}}
{{- fail (printf "%s is %q; give a duration with one unit, as Prometheus writes them: 90s, 10m, 1h." .path $value) -}}
{{- end -}}
{{- $value -}}
{{- end -}}

{{/* The same duration in seconds, for a comparison with a metric that counts them. */}}
{{- define "lembos.seconds" -}}
{{- $value := include "lembos.duration" . -}}
{{- $unit := regexReplaceAll "^[0-9]+" $value "" -}}
{{- mul (trimSuffix $unit $value | atoi) (get (dict "s" 1 "m" 60 "h" 3600 "d" 86400) $unit) -}}
{{- end -}}

{{/* What every alert is labelled with: its severity, the release's namespace, and prometheusRules.alertLabels. */}}
{{- define "lembos.alertLabels" -}}
severity: {{ .severity }}
namespace: {{ .root.Release.Namespace }}
{{- with .root.Values.prometheusRules.alertLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}
