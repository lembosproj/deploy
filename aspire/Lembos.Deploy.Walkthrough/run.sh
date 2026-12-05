#!/usr/bin/env bash
# Runs the walkthrough against the quickstart this repository's app host runs.
#
#   run.sh            against the quickstart as it is — it must be fresh, or the test is inconclusive
#   run.sh --fresh    wipes the quickstart first: its cluster, its PostgreSQL and Redis data, and MailPit's inbox
#
# The wipe touches only this app host's own containers and volumes, found by the hash Aspire names them with.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

if [[ "${1:-}" == "--fresh" ]]; then
  (cd "$repo" && aspire stop) || true

  volume="$(docker volume ls -q | grep -E '^lembos\.deploy\.apphost-[0-9a-f]+-k3s-data$' | head -1 || true)"
  if [[ -n "$volume" ]]; then
    hash="${volume#lembos.deploy.apphost-}"; hash="${hash%-k3s-data}"
    containers="$(docker ps -a --format '{{.Names}}' | grep -E "^(k3s|postgres|redis|mailpit)-${hash:0:8}$" || true)"
    [[ -n "$containers" ]] && docker rm -f $containers >/dev/null
    docker volume rm $(docker volume ls -q | grep -E "^lembos\.deploy\.apphost-${hash}-(k3s-data|k3s-node|postgres-data|redis-data)$") >/dev/null
  fi
  rm -rf "$repo/aspire/Lembos.Deploy.AppHost/.k3s"

  (cd "$repo" && aspire start)

  # Up when the chart's services are: the Portal answers by sending a browser to Identity.
  echo "Waiting for the platform to answer…"
  for _ in $(seq 1 120); do
    code="$(curl -sk -o /dev/null -w '%{http_code}' https://portal.dev.localhost:9433/ || true)"
    [[ "$code" == "302" ]] && break
    sleep 5
  done
fi

dotnet test --project "$here"
