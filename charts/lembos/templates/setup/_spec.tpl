{{/*
What the setup job makes exist, as the JSON its spec file holds (Lembos.Setup's SetupSpec). Built from values only,
with no `lookup`, so a GitOps controller can render it on every sync and nothing is regenerated.
*/}}
{{- define "lembos.setup.spec" -}}
{{- $secrets := list -}}
{{- $platform := include "lembos.secretName" . -}}

{{- /* ── The release's own Secret ── */ -}}
{{- if not .Values.secrets.existingSecret -}}
{{- $clients := .Values.secrets.clientSecrets -}}
{{- /*
The Temporal UI's secret is letters and digits: the UI sends it in Basic auth without form-encoding it, so a
base64 '+' or '/' would reach Identity, which decodes the header as RFC 6749 says, as a different secret.
*/ -}}
{{- $entries := list
  (dict "key" "client-secret-orchestrator" "value" $clients.orchestrator "generate" "key256")
  (dict "key" "client-secret-portal" "value" $clients.portal "generate" "key256")
  (dict "key" "client-secret-temporal-ui" "value" $clients.temporalUi "generate" "token")
  (dict "key" "identity-encryption-key" "value" .Values.secrets.identityEncryptionKey "generate" "key256")
  (dict "key" "identity-admin-password" "value" .Values.secrets.identityAdminPassword "generate" "password") -}}

{{- /*
The machine accounts' key pairs: the private half minted or given, and the public half derived for Identity, which
holds no secret for them. The private key is listed first, so its public half can be derived in the same run.
*/ -}}
{{- range $client := include "lembos.machineAccounts" . | fromJsonArray -}}
{{- $entries = concat $entries (list
  (dict "key" (printf "client-key-%s" $client) "value" (index ($.Values.secrets.clientKeys | default dict) $client | default "") "generate" "rsaPrivateKey")
  (dict "key" (printf "client-public-key-%s" $client) "publicKeyOf" (dict "secret" $platform "key" (printf "client-key-%s" $client)))) -}}
{{- end -}}

{{- /* PostgreSQL's password, unless a Secret somebody else manages holds it. External ones cannot be generated. */ -}}
{{- $mode := include "lembos.postgresql.mode" . -}}
{{- $external := .Values.postgresql.external -}}
{{- if and (eq $mode "external") (not $external.existingSecret) -}}
{{- $entries = append $entries (dict "key" "postgres-password" "value" (required "postgresql.external.password or postgresql.external.existingSecret is required when postgresql.mode is external" $external.password)) -}}
{{- else if or (eq $mode "high-available") (and (eq $mode "simple") (not .Values.postgresql.simple.existingSecret)) -}}
{{- $entries = append $entries (dict "key" "postgres-password" "value" .Values.secrets.postgresPassword "generate" "token") -}}
{{- end -}}

{{- /* Redis's password, where it is the release's to make. */ -}}
{{- $redis := include "lembos.redis.mode" . -}}
{{- $redisHa := index .Values "redis-ha" -}}
{{- if or (and (eq $redis "simple") (not .Values.redis.simple.existingSecret)) (and (eq $redis "high-available") (eq $redisHa.existingSecret $platform)) -}}
{{- $entries = append $entries (dict "key" (ternary $redisHa.authKey "redis-password" (eq $redis "high-available")) "value" .Values.secrets.redisPassword "generate" "token") -}}
{{- else if and (eq $redis "external") .Values.redis.external.password (not .Values.redis.external.existingSecret) -}}
{{- $entries = append $entries (dict "key" "redis-password" "value" .Values.redis.external.password) -}}
{{- end -}}

{{- /* The providers issue these, so they are given or the install stops here rather than in a pod. */ -}}
{{- range $name, $_ := include "lembos.signIn.enabled" . | fromJson -}}
{{- $given := index ($.Values.secrets.signIn | default dict) $name | default dict -}}
{{- if not $given.existingSecret -}}
{{- $entries = concat $entries (list
  (dict "key" (printf "signin-%s-client-id" (lower $name)) "value" (required (printf "secrets.signIn.%s.clientId is required when platform.integrations.signIn.%s is enabled" $name $name) $given.clientId))
  (dict "key" (printf "signin-%s-client-secret" (lower $name)) "value" (required (printf "secrets.signIn.%s.clientSecret is required when platform.integrations.signIn.%s is enabled" $name $name) $given.clientSecret))) -}}
{{- end -}}
{{- end -}}
{{- /* Whoever issued an installation credential holds its secret — a relay's password among them — so it is given or the install stops here. */ -}}
{{- range $name, $entry := include "lembos.credentials.declared" . | fromJson -}}
{{- $given := index ($.Values.secrets.credentials | default dict) $name | default dict -}}
{{- if and (include "lembos.credentials.holdsSecret" $entry) (not $given.existingSecret) -}}
{{- $entries = append $entries (dict "key" (printf "credential-%s-secret" (lower $name)) "value" (required (printf "secrets.credentials.%s.secret is required when platform.integrations.credentials.%s is declared" $name $name) $given.secret)) -}}
{{- end -}}
{{- end -}}

{{- /* Temporal Cloud's API key, where given inline. Never generated: Temporal Cloud issues it. */ -}}
{{- with .Values.temporal.external.apiKey -}}
{{- if and (eq (include "lembos.temporal.mode" $) "external") .value (not .existingSecret) -}}
{{- $entries = append $entries (dict "key" "temporal-api-key" "value" .value) -}}
{{- end -}}
{{- end -}}

{{- /* The transcripts bucket's keys, where given inline. Never generated: the bucket's owner issues them. */ -}}
{{- with .Values.transcripts.external -}}
{{- if and (eq (include "lembos.transcripts.mode" $) "external") .accessKeyId (not .existingSecret) -}}
{{- $entries = concat $entries (list
  (dict "key" "transcripts-s3-access-key-id" "value" .accessKeyId)
  (dict "key" "transcripts-s3-secret-access-key" "value" .secretAccessKey)) -}}
{{- end -}}
{{- end -}}

{{- $secrets = append $secrets (dict "name" $platform "type" "Opaque" "entries" $entries) -}}
{{- end -}}

{{- /*
CloudNativePG's owner role authenticates against a basic-auth Secret. It copies postgres-password, so the
role and every connection string are the same credential in the two shapes their readers expect.
*/ -}}
{{- if eq (include "lembos.postgresql.mode" .) "high-available" -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.postgresql.appSecret" .)
  "type" "kubernetes.io/basic-auth"
  "entries" (list
    (dict "key" "username" "value" .Values.postgresql.highAvailable.owner)
    (dict "key" "password" "copyFrom" (dict "secret" $platform "key" "postgres-password")))) -}}
{{- end -}}

{{- /* ── The four key pairs ── */ -}}
{{- range $name := list "identitySigning" "identityDataProtection" "orchestratorDataProtection" "portalDataProtection" -}}
{{- $certificate := index $.Values.certificates $name -}}
{{- if not $certificate.existingSecret -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.certificateSecretName" (dict "root" $ "name" $name))
  "type" "kubernetes.io/tls"
  "keyPair" (dict
    "subject" $certificate.subject
    "validityDays" (int $certificate.validityDays)
    "certificate" $certificate.certificate
    "privateKey" $certificate.privateKey)) -}}
{{- end -}}
{{- end -}}

{{- /*
── The certificates TLS inside the release is made of ──

Each is a CA whose key the setup job does not keep, and the certificates it signed in the same run: Temporal's frontend and the
platform's client certificate, the services' own listeners, HAProxy in front of a high-available Redis. A CA
per purpose, so a certificate issued for one is no use for another.
*/ -}}
{{- $temporal := include "lembos.temporal.mode" . -}}
{{- if and (ne $temporal "external") (not .Values.temporal.tls.existingSecret) -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.temporal.serverSecret" .)
  "type" "kubernetes.io/tls"
  "localCa" (dict
    "caSecret" (printf "%s-temporal-ca" (include "lembos.fullname" .))
    "caSubject" "Lembos Temporal CA"
    "hosts" (include "lembos.temporal.hosts" . | fromJsonArray)
    "validityDays" (int .Values.temporal.tls.validityDays)
    "client" (dict "secret" (include "lembos.temporal.clientSecret" .) "subject" "Lembos platform"))) -}}
{{- end -}}

{{- if and (include "lembos.listeners.tls" .) (not .Values.listeners.existingSecret) -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.listeners.secretName" .)
  "type" "kubernetes.io/tls"
  "localCa" (dict
    "caSecret" (include "lembos.listeners.caSecretName" .)
    "caSubject" "Lembos services CA"
    "hosts" (include "lembos.listeners.hosts" . | fromJsonArray)
    "validityDays" (int .Values.listeners.validityDays))) -}}
{{- end -}}

{{- if and (eq (include "lembos.redis.mode" .) "high-available") (include "lembos.redis.tls" .) -}}
{{- $haproxy := printf "%s-haproxy" (include "lembos.redisHa.fullname" .) -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.redis.tlsSecret" .)
  "type" "kubernetes.io/tls"
  "localCa" (dict
    "caSecret" (include "lembos.redis.caSecret" .)
    "caSubject" "Lembos Redis CA"
    "hosts" (include "lembos.serviceHosts" (dict "root" . "name" $haproxy) | splitList ";")
    "validityDays" 825
    "bundle" true)) -}}
{{- end -}}

{{- /* ── The ingress's local CA ── */ -}}
{{- if and .Values.ingress.tls.enabled .Values.ingress.tls.generate (not .Values.ingress.tls.secretName) -}}
{{- $domain := .Values.global.domain -}}
{{- $hosts := list (printf "*.%s" $domain) $domain -}}
{{- range (include "lembos.routes" . | fromJsonArray) -}}
{{- $hosts = append $hosts .host -}}
{{- end -}}
{{- $secrets = append $secrets (dict
  "name" (include "lembos.ingressTlsSecret" (dict "root" . "host" ""))
  "type" "kubernetes.io/tls"
  "localCa" (dict
    "caSecret" (printf "%s-ingress-ca" (include "lembos.fullname" .))
    "caSubject" (printf "Lembos local CA (%s)" $domain)
    "hosts" (uniq $hosts)
    "validityDays" (int .Values.ingress.tls.generateValidityDays))) -}}
{{- end -}}

{{- toJson (dict
  "secrets" $secrets
  "labels" (dict
    "app.kubernetes.io/part-of" "lembos"
    "app.kubernetes.io/instance" .Release.Name
    "app.kubernetes.io/managed-by" "lembos-setup")) -}}
{{- end -}}

{{/* Every Secret the job may touch, for the Role's resourceNames. */}}
{{- define "lembos.setup.secretNames" -}}
{{- $names := list -}}
{{- range (include "lembos.setup.spec" . | fromJson).secrets -}}
{{- $names = append $names .name -}}
{{- with .localCa -}}
{{- $names = append $names .caSecret -}}
{{- with .client -}}{{- $names = append $names .secret -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson (uniq $names) -}}
{{- end -}}
