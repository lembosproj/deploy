#!/usr/bin/env bash
# Runs the walkthrough against the quickstart this repository's app host runs.
#
#   run.sh            against the quickstart as it is — it must be fresh, or the test is inconclusive
#   run.sh --fresh    makes the quickstart anew first: scripts/lab-reset.sh, then aspire start
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

if [[ "${1:-}" == "--fresh" ]]; then
  "$repo/scripts/lab-reset.sh"
  (cd "$repo" && aspire start)

  # Up when the chart's services are: the Portal answers by sending a browser to Identity.
  echo "Waiting for the platform to answer…"
  for _ in $(seq 1 120); do
    code="$(curl -sk -o /dev/null -w '%{http_code}' https://portal.dev.localhost:4433/ || true)"
    [[ "$code" == "302" ]] && break
    sleep 5
  done
fi

# Run as the test application it is, not through dotnet test, which keeps the test's output until it ends: run
# directly, MSTest echoes each line of progress as it happens (testconfig.json), and that is the progress shown.
# A test that could not run, inconclusive on a lab that is not up or not fresh, fails the run rather than passing it.
dotnet run --project "$here" -- --progress off --minimum-expected-tests 1
