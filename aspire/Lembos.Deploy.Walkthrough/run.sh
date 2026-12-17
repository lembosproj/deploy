#!/usr/bin/env bash
# Runs the walkthrough against the quickstart this repository's app host runs.
#
#   run.sh            against the quickstart as it is — it must be fresh, or the test is inconclusive
#   run.sh --fresh    makes the quickstart anew first: scripts/lab-reset.sh, then aspire start
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

# What the lab shows when the install or the test fails: a release that times out, or a sign-in that never comes back,
# says nothing of which pod was not ready. Read through the cluster's container, as this machine may not reach its API.
diagnose() {
  local cluster floci pod
  cluster="$(docker ps -q --filter label=io.floci.service=eks --filter label=io.floci.resource-id=lembos | head -1)"
  if [[ -n "$cluster" ]]; then
    echo "── The lab's pods" >&2
    docker exec "$cluster" kubectl get pods -A -o wide >&2 || true
    # A pod that cannot resolve the cluster's own names: CoreDNS answers them from the API, which it may not reach.
    echo "── Cluster names from Traefik's pod" >&2
    docker exec "$cluster" kubectl -n traefik exec deploy/traefik -- \
      sh -c 'nslookup lembos-temporal.lembos.svc.cluster.local; nslookup kubernetes.default.svc.cluster.local' >&2 || true
    echo "── CoreDNS" >&2
    docker exec "$cluster" kubectl -n kube-system logs deploy/coredns --tail=40 >&2 || true
    echo "── The lab's latest events" >&2
    docker exec "$cluster" kubectl get events -A --sort-by=.lastTimestamp 2>/dev/null | tail -40 >&2 || true
    for pod in $(docker exec "$cluster" kubectl get pods -n lembos --no-headers 2>/dev/null |
      awk '{ split($2, ready, "/"); if (ready[1] != ready[2] && $3 != "Completed") print $1 }'); do
      echo "── lembos/$pod, not ready" >&2
      docker exec "$cluster" kubectl -n lembos describe pod "$pod" 2>/dev/null | tail -30 >&2 || true
      docker exec "$cluster" kubectl -n lembos logs "$pod" --all-containers --tail=80 >&2 || true
    done
  fi
  floci="$(docker ps --format '{{.Names}}' | grep -E '^floci-aws-[0-9a-f]+$' | head -1 || true)"
  if [[ -n "$floci" ]]; then
    echo "── Floci's latest warnings and errors" >&2
    docker logs "$floci" 2>&1 | grep -E ' (WARN|ERROR) ' | tail -40 >&2 || true
  fi
}

if [[ "${1:-}" == "--fresh" ]]; then
  "$repo/scripts/lab-reset.sh"
  (cd "$repo" && aspire start)

  # Up when the install has finished and the Portal answers by sending a browser to Identity. The Portal answers
  # while the install still applies, and a sign-in then did not come back to the Portal, so both are waited for.
  # A runner installs more slowly than a laptop, so the wait is twice what a first start takes there. An install that
  # failed, with a code other than 0 or no start at all, ends the wait: polling on would only spend the 20 minutes.
  echo "Waiting for the platform to answer…"
  answered=""
  failed=""
  for _ in $(seq 1 240); do
    install="$(cd "$repo" && aspire describe lembos-install --format Json --non-interactive --nologo 2>/dev/null \
      | jq -r '(.resources[0] // .) | "\(.state) \(.exitCode // .properties["resource.exitCode"] // "")"' || true)"
    case "$install" in
      "FailedToStart "* | Exited\ [1-9]* | Finished\ [1-9]*) failed="$install"; break ;;
      "Exited 0" | "Finished 0")
        code="$(curl -sk -o /dev/null -w '%{http_code}' https://portal.dev.localhost:4433/ || true)"
        [[ "$code" == "302" ]] && { answered=1; break; } ;;
    esac
    sleep 5
  done
  # The install's own output is kept only by the running app host, so it is shown here, before anything stops it.
  if [[ -z "$answered" ]]; then
    if [[ -n "$failed" ]]; then
      echo "The install failed ($failed). What it said:" >&2
    else
      echo "The platform did not answer within 20 minutes. What the install said:" >&2
    fi
    (cd "$repo" && aspire logs lembos-install --non-interactive) >&2 || true
    diagnose
    exit 1
  fi
fi

# Run as the test application it is, not through dotnet test, which keeps the test's output until it ends: run
# directly, MSTest echoes each line of progress as it happens (testconfig.json), and that is the progress shown.
# A test that could not run, inconclusive on a lab that is not up or not fresh, fails the run rather than passing it.
dotnet run --project "$here" -- --progress off --minimum-expected-tests 1 || { status=$?; diagnose; exit "$status"; }
