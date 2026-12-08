#!/usr/bin/env bash
# The chart's alerts against the quickstart, each provoked and watched until it fires, then repaired and watched until
# it clears — so an alert that never fires, or never stops, is found here rather than in an outage. The lab's Prometheus,
# in the cluster's observability namespace, evaluates the chart's own rules with the chart's defaults: each wait is as
# long as a threshold, its `for`, and the condition taking effect make it.
#
#   scripts/test-alerts.sh                          every alert, one after another — about three hours
#   scripts/test-alerts.sh pods-restarting ...      the ones named
#
# Run one at a time. directory-sync upgrades the release and waits for every Deployment to be ready, so it fails while
# another scenario holds one broken on purpose, as pods-restarting does the Portal.
# triggers-owed needs a change that crosses services while Temporal is down, made from the Portal when it asks for
# one — an invitation will do. Run from the repository root, with `aspire start` up.
set -uo pipefail

# Named, because a sourced script reads its first argument from this one's: a scenario's name otherwise.
source scripts/lab-env.sh lembos
k() { kubectl --namespace lembos "$@"; }

kubectl --namespace observability get service prometheus-prometheus >/dev/null 2>&1 ||
  { echo "The lab's Prometheus is not running: aspire start, from the repository root."; exit 1; }
failures=0

say() { echo "$(date +%H:%M:%S)  $*"; }

# Runs a change to the quickstart, and stops the whole script if it fails. A scenario that cannot set up or repair what
# it breaks leaves the quickstart in a state the next one would misread, so going on would only produce wrong results.
# Not `set -e`: an alert that does not fire is counted by `await`, and the scenario still repairs what it broke.
run() {
  local output
  output="$("$@" 2>&1)" || { say "STOP  $1 failed, and the quickstart may need repairing by hand:"; echo "$output" >&2; exit 1; }
}

# The firing alerts named $1, one line each: the label that tells them apart, and the summary.
firing() {
  kubectl get --raw /api/v1/namespaces/observability/services/prometheus-prometheus:9090/proxy/api/v1/alerts \
    | jq -r --arg name "$1" '.data.alerts[] | select(.labels.alertname == $name and .state == "firing")
        | "\(.labels.service_name // .labels.taskqueue // .labels.outcome // .labels.k8s_deployment_name): \(.annotations.summary)"'
}

# Waits up to $3 minutes for $1 to be firing (or, with $2 = clears, to fire no more).
await() {
  local name=$1 until=$2 minutes=$3 started=$SECONDS
  while ((SECONDS - started < minutes * 60)); do
    local now; now="$(firing "$name")"
    if [[ "$until" == fires && -n "$now" ]] || [[ "$until" == clears && -z "$now" ]]; then
      say "ok    $name $until after $(((SECONDS - started) / 60))m${now:+ — $now}"
      return 0
    fi
    sleep 30
  done
  say "FAIL  $name did not $until within ${minutes}m"
  failures=$((failures + 1))
  return 1
}

temporal() { k exec deploy/lembos-temporal -- temporal "$@"; }

# ── The scenarios ──

# The Worker's queues with nothing polling them: the Worker held at zero by pausing its KEDA scaler there. The next
# liveness sweep waits on `execution`, and so does any work started meanwhile.
work-waiting() {
  run k annotate scaledobject lembos-worker autoscaling.keda.sh/paused-replicas=0 --overwrite
  say "the Worker is scaled to zero — check a connection from the Portal to see it wait too"
  await LembosWorkWaiting fires 30
  run k annotate scaledobject lembos-worker autoscaling.keda.sh/paused-replicas-
  await LembosWorkWaiting clears 15
}

# Triggers owed: Temporal stopped, and a change that needs a workflow committed meanwhile.
triggers-owed() {
  run k scale deploy/lembos-temporal --replicas=0
  say "Temporal is stopped — invite someone from the Portal, so a trigger is owed"
  await LembosWorkflowTriggersOwed fires 40
  run k scale deploy/lembos-temporal --replicas=1
  await LembosWorkflowTriggersOwed clears 20
}

# The directory's credentials broken: a directory-sourced platform read through GitHub with a GitHub App key GitHub
# never issued, declared as the installation credential a directory is read with. The sync's retries take a quarter of
# an hour before it fails. Repaired by turning the directory, its sign-in and its credential off and removing the
# schedule it left; the alert clears once the failure has left prometheusRules.directorySync.failureWindow.
directory-sync() {
  local key; key="$(mktemp)"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$key" 2>/dev/null
  run helm upgrade lembos charts/lembos --namespace lembos --reuse-values --wait --timeout 10m \
    --set platform.userManagement.mode=DirectorySourced \
    --set platform.directory.provider=GitHub --set-string platform.directory.group=lembos-alert-test \
    --set platform.directory.credential=alert-test-directory \
    --set platform.integrations.signIn.GitHub.enabled=true --set platform.integrations.signIn.GitHub.type=GitHub \
    --set-string secrets.signIn.GitHub.clientId=lembos-alert-test \
    --set-string secrets.signIn.GitHub.clientSecret=lembos-alert-test \
    --set platform.integrations.credentials.alert-test-directory.enabled=true \
    --set platform.integrations.credentials.alert-test-directory.type=GitHubApp \
    --set-string platform.integrations.credentials.alert-test-directory.appId=1 \
    --set-file secrets.credentials.alert-test-directory.secret="$key"
  rm -f "$key"
  # Now rather than at the next interval: the alert is about the sync failing, not about waiting for one. The Worker
  # registers the schedule when it starts, so it is given five minutes to.
  local tries=0
  until temporal schedule trigger --schedule-id directory-sync >/dev/null 2>&1; do
    ((++tries < 30)) || { say "STOP  no directory-sync schedule after 5m: the Worker did not register one"; exit 1; }
    sleep 10
  done
  say "the directory sync runs with credentials GitHub refuses"
  await LembosDirectorySyncFailing fires 50
  run helm upgrade lembos charts/lembos --namespace lembos --reuse-values --wait --timeout 10m \
    --set platform.userManagement.mode=SelfManaged \
    --set platform.integrations.signIn.GitHub.enabled=false \
    --set platform.integrations.credentials.alert-test-directory.enabled=false
  run temporal schedule delete --schedule-id directory-sync
  await LembosDirectorySyncFailing clears 80
}

# A crash loop: the Portal given a memory limit it cannot start under. The old pod keeps serving, so this is
# restarts and not an outage.
pods-restarting() {
  # The request too: a limit below the chart's request is refused before any pod starts.
  run k patch deploy/lembos-portal --type json -p '[
    {"op": "replace", "path": "/spec/template/spec/containers/0/resources/limits/memory", "value": "48Mi"},
    {"op": "replace", "path": "/spec/template/spec/containers/0/resources/requests/memory", "value": "48Mi"}]'
  say "the Portal's new pod is killed for memory as it starts"
  await LembosPodsRestarting fires 30
  run k rollout undo deploy/lembos-portal
  await LembosPodsRestarting clears 20
}

# An outage: the Orchestrator's pods ask for a node that no node and no node pool provides, so none can start. Not a
# cordon: an autoscaler such as EKS Auto Mode launches a node for a pod a cordon left waiting, and it starts there.
# Recreate, so the old pod stops before its replacement waits; the Deployment's own strategy is put back after.
service-unavailable() {
  local strategy
  strategy="$(k get deploy/lembos-orchestrator -o jsonpath='{.spec.strategy}')"
  run k patch deploy/lembos-orchestrator --type merge -p '{"spec": {"strategy": {"type": "Recreate", "rollingUpdate": null},
    "template": {"spec": {"nodeSelector": {"lembos.dev/alert-test": "nowhere"}}}}}'
  say "the Orchestrator asks for a node nothing provides, so no pod of it can start"
  await LembosServiceUnavailable fires 20
  run k rollout undo deploy/lembos-orchestrator
  run k patch deploy/lembos-orchestrator --type merge -p "{\"spec\": {\"strategy\": $strategy}}"
  await LembosServiceUnavailable clears 15
}

scenarios=("$@")
((${#scenarios[@]})) || scenarios=(directory-sync pods-restarting work-waiting service-unavailable triggers-owed)

for scenario in "${scenarios[@]}"; do
  declare -F "$scenario" >/dev/null || { echo "No scenario $scenario."; exit 2; }
  say "── $scenario ──"
  "$scenario"
done

if ((failures > 0)); then
  echo "$failures alert test(s) failed."
  exit 1
fi
