#!/usr/bin/env bash
# The chart's refusals, one case each: a render that must fail, and the words its message must contain — so a
# refusal that stopped firing, or started naming the wrong value, fails here rather than at somebody's install.
# Then the Development cases the same checks must let through. Run from the repository root, after
# `helm dependency build charts/lembos`.
set -uo pipefail

chart=charts/lembos
apis=(--api-versions postgresql.cnpg.io/v1/Cluster --api-versions postgresql.cnpg.io/v1/Database
  --api-versions gateway.networking.k8s.io/v1/HTTPRoute --api-versions gateway.networking.k8s.io/v1/BackendTLSPolicy
  --api-versions keda.sh/v1alpha1/ScaledObject --api-versions monitoring.coreos.com/v1/PrometheusRule)
# values-ha.yaml asks for these on the command line, as CI renders it.
relay=platform.integrations.credentials.mail
ha=(-f "$chart/values-ha.yaml" --set-string "$relay.type=SmtpRelay"
  --set-string "$relay.url=smtp://relay.example.org:587" --set-string "$relay.username=lembos"
  --set "$relay.uses.mail=true" --set-string secrets.credentials.mail.secret=rendered-by-ci
  --set 'global.forwardedHeaders.knownNetworks={10.244.0.0/16}'
  --set-json 'networkPolicy.ingressController.namespaceSelector={"matchLabels":{"kubernetes.io/metadata.name":"ingress-nginx"}}'
  --set-string transcripts.external.bucket=lembos-transcripts --set-string transcripts.external.region=eu-west-1)
defaults=(-f "$chart/ci/default-values.yaml")
failures=0

refuses() {
  local name=$1 expected=$2; shift 2
  local output
  if output=$(helm template lembos "$chart" --namespace lembos "$@" 2>&1 >/dev/null); then
    echo "FAIL  $name: rendered, and should have been refused"
    failures=$((failures + 1))
  elif [[ "$output" != *"$expected"* ]]; then
    echo "FAIL  $name: refused, but not for '$expected':"
    echo "      $output"
    failures=$((failures + 1))
  else
    echo "ok    $name"
  fi
}

# A render that must hold every given string: a setting the chart must carry through, not one it must refuse.
holds() {
  local name=$1; shift
  local expected=()
  while [[ $1 != -- ]]; do expected+=("$1"); shift; done
  shift
  local output missing=()
  if ! output=$(helm template lembos "$chart" --namespace lembos "$@" 2>&1); then
    echo "FAIL  $name: refused:"
    echo "      $output"
    failures=$((failures + 1))
    return
  fi
  for text in "${expected[@]}"; do [[ "$output" == *"$text"* ]] || missing+=("$text"); done
  if ((${#missing[@]} > 0)); then
    echo "FAIL  $name: the render lacks ${missing[*]}"
    failures=$((failures + 1))
  else
    echo "ok    $name"
  fi
}

renders() {
  local name=$1; shift
  local output
  if output=$(helm template lembos "$chart" --namespace lembos "$@" 2>&1 >/dev/null); then
    echo "ok    $name"
  else
    echo "FAIL  $name: refused:"
    echo "      $output"
    failures=$((failures + 1))
  fi
}

# ── The services' listeners ──
refuses "a directory with no credential to read it" "platform.directory.credential" "${defaults[@]}" \
  --set platform.userManagement.mode=DirectorySourced --set platform.integrations.signIn.GitHub.enabled=true \
  --set platform.integrations.signIn.GitHub.type=GitHub --set-string platform.directory.group=acme \
  --set-string secrets.signIn.GitHub.clientId=lembos --set-string secrets.signIn.GitHub.clientSecret=rendered-by-ci
refuses "a mesh nobody named" "listeners.mesh.name" "${defaults[@]}" "${apis[@]}" --set listeners.mode=mesh
refuses "Gateway API with no BackendTLSPolicy" "BackendTLSPolicy" "${defaults[@]}" \
  --api-versions gateway.networking.k8s.io/v1/HTTPRoute --set gateway.enabled=true --set 'gateway.parentRefs[0].name=public'

# ── Temporal ──
refuses "the UI published without sign-in" "temporal.ui.auth.enabled" "${defaults[@]}" "${apis[@]}" \
  --set temporal.ui.ingress.enabled=true --set temporal.ui.auth.enabled=false
refuses "half of Temporal's certificates given" "existingClientSecret" "${defaults[@]}" "${apis[@]}" \
  --set-string temporal.tls.existingSecret=temporal-server
refuses "an external frontend reached anonymously" "temporal.external.clientCertificate.existingSecret" \
  "${defaults[@]}" "${apis[@]}" --set temporal.mode=external --set-string temporal.external.host=temporal.example.org
refuses "the UI before an API-key-only frontend" "temporal.ui.enabled: false" "${defaults[@]}" "${apis[@]}" \
  --set temporal.mode=external --set-string temporal.external.host=temporal.example.org \
  --set-string temporal.external.apiKey.value=cloud-key
refuses "the official chart's frontend on another certificate" "temporal-ha.server.tls.frontend" "${ha[@]}" "${apis[@]}" \
  --set-string temporal-ha.server.tls.frontend.secretName=another
refuses "the official chart's frontend without client authentication" "requireClientAuth must be true" "${ha[@]}" "${apis[@]}" \
  --set temporal-ha.server.tls.frontend.requireClientAuth=false
refuses "Temporal's datastore in plain TCP to a TLS PostgreSQL" "sql.tls.enabled must be true" "${ha[@]}" "${apis[@]}" \
  --set temporal-ha.server.config.persistence.datastores.default.sql.tls.enabled=false

# ── PostgreSQL ──
refuses "an external PostgreSQL that may fall back to plain" "postgresql.external.sslMode is Prefer" "${defaults[@]}" "${apis[@]}" \
  --set postgresql.mode=external --set-string postgresql.external.host=pg.example.org \
  --set-string postgresql.external.username=lembos --set-string postgresql.external.password=x \
  --set-string postgresql.external.sslMode=Prefer
refuses "an SSL mode Npgsql does not have" "Require, VerifyCA or VerifyFull" "${defaults[@]}" "${apis[@]}" \
  --set postgresql.mode=external --set-string postgresql.external.host=pg.example.org \
  --set-string postgresql.external.username=lembos --set-string postgresql.external.password=x \
  --set-string postgresql.external.sslMode=Strict

# ── Redis ──
refuses "an external Redis in plain TCP" "redis.external.tls is false" "${defaults[@]}" "${apis[@]}" \
  --set redis.mode=external --set-string redis.external.host=redis.example.org --set redis.external.tls=false
refuses "an external Redis anyone may use" "redis.external has no password" "${defaults[@]}" "${apis[@]}" \
  --set redis.mode=external --set-string redis.external.host=redis.example.org
refuses "redis-ha's HAProxy without TLS" "redis-ha.haproxy.tls" "${ha[@]}" "${apis[@]}" \
  --set redis-ha.haproxy.tls.enabled=false

# ── Mail ──
refuses "a relay reached in clear" "$relay.security is None, so every invitation" "${defaults[@]}" "${apis[@]}" \
  --set-string "$relay.security=None" --set-string "$relay.username="
refuses "a login over a hop in clear, even in Development" "$relay.security is None with a username" \
  "${defaults[@]}" "${apis[@]}" --set global.environment=Development --set-string "$relay.security=None"
refuses "a relay with no login" "$relay.username is empty" "${defaults[@]}" "${apis[@]}" \
  --set-string "$relay.username="
refuses "a login with no password" "secrets.credentials.mail.secret is required" "${defaults[@]}" "${apis[@]}" \
  --set-string secrets.credentials.mail.secret=
# The values schema refuses it first; past --skip-schema-validation, the chart still does.
refuses "a security mode MailKit is not given" "It must be StartTls, Tls or None" "${defaults[@]}" "${apis[@]}" \
  --skip-schema-validation --set-string "$relay.security=Ssl"
refuses "mail sent through a credential that is not a relay" "$relay.uses.mail is set on a HttpsToken" \
  "${defaults[@]}" "${apis[@]}" --set-string "$relay.type=HttpsToken"
refuses "two relays" "each marked uses.mail" "${defaults[@]}" "${apis[@]}" \
  --set-string platform.integrations.credentials.catcher.type=SmtpRelay \
  --set-string platform.integrations.credentials.catcher.url=smtp://mailpit:1025 \
  --set platform.integrations.credentials.catcher.uses.mail=true
refuses "nowhere to send mail" "Declare the relay as a credential" "${defaults[@]}" "${apis[@]}" \
  --set "$relay.enabled=false"
refuses "MailPit's inbox on the ingress" "mailpit.ingress.enabled" "${defaults[@]}" "${apis[@]}" \
  --set mailpit.enabled=true

# ── Transcripts ──
external=(--set transcripts.mode=external)
blob=transcripts.external.azureBlob
refuses "a provider the Orchestrator has no store for" "transcripts.external.provider" "${defaults[@]}" "${external[@]}" \
  --set-string transcripts.external.provider=gcs
refuses "a container with no account" "transcripts.external.azureBlob.serviceUrl" "${defaults[@]}" "${external[@]}" \
  --set-string transcripts.external.provider=azureBlob --set-string "$blob.container=transcripts"
refuses "S3 keys for a container" "transcripts.external.accessKeyId" "${defaults[@]}" "${external[@]}" \
  --set-string transcripts.external.provider=azureBlob --set-string "$blob.serviceUrl=https://acme.blob.core.windows.net" \
  --set-string "$blob.container=transcripts" --set-string transcripts.external.accessKeyId=AKIA \
  --set-string transcripts.external.secretAccessKey=rendered-by-ci
renders "a container signed in to as the pod's identity" "${defaults[@]}" "${external[@]}" \
  --set-string transcripts.external.provider=azureBlob --set-string "$blob.serviceUrl=https://acme.blob.core.windows.net" \
  --set-string "$blob.container=transcripts"

# ── Alerts ──
refuses "a PrometheusRule on a cluster without the Operator" "PrometheusRule, and this cluster has none" "${defaults[@]}" \
  --set prometheusRules.enabled=true
refuses "a duration Prometheus does not write" "prometheusRules.workWaiting.for" "${defaults[@]}" "${apis[@]}" \
  --set prometheusRules.enabled=true --set-string prometheusRules.workWaiting.for=5min

# ── What Development lets through ──
# With what the install example gives the lab's values, as chart CI renders them: the mail secret, the public port and
# where Traefik runs.
renders "a development install with plain dependencies beside it" "${apis[@]}" \
  -f aspire/Lembos.Deploy.AppHost/values.aspire.yaml \
  --set-string postgresql.external.password=x --set-string redis.external.password=x \
  --set-string secrets.credentials.mail.existingSecret=lembos-mail --set global.publicPort=4433 \
  --set-json 'networkPolicy.ingressController.namespaceSelector={"matchLabels":{"kubernetes.io/metadata.name":"traefik"}}'
renders "MailPit's inbox on a development ingress" "${defaults[@]}" "${apis[@]}" \
  --set global.environment=Development --set mailpit.enabled=true --set "$relay.enabled=false"
renders "the services under a named mesh" "${defaults[@]}" "${apis[@]}" \
  --set listeners.mode=mesh --set-string listeners.mesh.name=linkerd

# ── What the services trust ──
# Why: with a CA bundle of the installation's own, for its mail relay or registry, the CA the chart generated for the
# ingress was left out, and the Portal could not reach Identity through the ingress ("PartialChain").
holds "a CA of one's own beside the generated ingress CA" "name: test-ca" "path: ingress-ca.crt" -- \
  "${defaults[@]}" "${apis[@]}" --set ingress.tls.generate=true --set-string global.trustedCertificates.configMapName=test-ca

# ── The Temporal UI ──
# Why: publishing the UI turns its sign-in on, and until the new pods were ready the Service kept serving the old ones,
# which sign nobody in. A new pod that could not start left the UI published without sign-in for as long as it failed.
holds "a published UI served only by pods that sign in" $'lembos.dev/temporal-ui-sign-in: "true"\n  ports:' -- \
  "${defaults[@]}" "${apis[@]}" --set temporal.ui.ingress.enabled=true
# Why: the setup job's CA files end without a newline. Joined by a plain cat, one file's END line ran into the next
# file's BEGIN line, OpenSSL dropped that certificate, and the UI waited for Identity for ever.
holds "the UI's trust bundle a file at a time" 'do cat "$f" 2>/dev/null; echo; done > /tmp/trust.pem' -- \
  "${defaults[@]}" "${apis[@]}" --set temporal.ui.ingress.enabled=true

if ((failures > 0)); then
  echo "$failures refusal test(s) failed."
  exit 1
fi
