#!/usr/bin/env bash
# Upgrades the lab from the last release to this checkout, and checks that nothing was lost on the way.
#
#   run.sh           from the newest release tag before this commit
#   run.sh v1.0.5    from that release
#
# It makes the lab anew: everything the lab holds is removed first, as scripts/lab-reset.sh does.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
lab="$repo/aspire/Lembos.Deploy.AppHost"
override="$lab/lembos-install/override"
export UPGRADE_STATE="${UPGRADE_STATE:-$repo/artifacts/upgrade}"

release="${1:-$(git -C "$repo" tag --list 'v*.*.*' --sort=-v:refname --merged HEAD --no-contains HEAD | grep -v '[-]' | head -1)}"
[[ -n "$release" ]] || { echo "No release tag comes before this commit. Fetch the tags: git fetch --tags" >&2; exit 1; }
echo "Upgrading from $release to $(git -C "$repo" rev-parse --short HEAD)."

# The lab's values with the Northwind sample on: its organization, catalog, blueprints and credentials, and its
# sandbox environment, built in the lab's account. Its production environment waits for an approval.
sample_on() {
  awk '/^  sampleData:/ { sample = 1 } sample && /^    enabled:/ { sub(/false/, "true"); sample = 0 } { print }'
}

# Until the install has finished: lembos-install exits 0 once every pod of the chart is ready, after `helm upgrade`
# too. A runner installs more slowly than a laptop, so the wait is 30 minutes.
wait_for_install() {
  echo "Waiting for the install to finish…"
  local install=""
  for _ in $(seq 1 360); do
    install="$(cd "$repo" && aspire describe lembos-install --format Json --non-interactive --nologo 2>/dev/null \
      | jq -r '(.resources[0] // .) | "\(.state) \(.exitCode // .properties["resource.exitCode"] // "")"' || true)"
    case "$install" in
      "Exited 0" | "Finished 0") return 0 ;;
      "FailedToStart "* | Exited\ [1-9]* | Finished\ [1-9]*) break ;;
    esac
    sleep 5
  done
  # The install's own output is kept only by the running app host, so it is shown here, before anything stops it.
  echo "The install did not finish ($install). What it said:" >&2
  (cd "$repo" && aspire logs lembos-install --non-interactive) >&2 || true
  return 1
}

# Until the install runs again after a start, so a wait does not read the run before it.
until_running() {
  for _ in $(seq 1 30); do
    [[ "$(cd "$repo" && aspire describe lembos-install --format Json --non-interactive --nologo 2>/dev/null \
      | jq -r '(.resources[0] // .) | .state' || true)" == "Running" ]] && return 0
    sleep 2
  done
}

# One check of Upgrade.cs, run as the test application it is, so its progress shows as it happens.
check() {
  dotnet run --project "$here" -- --progress off --minimum-expected-tests 1 --filter "Name=$1"
}

trap 'rm -rf "$override"' EXIT
rm -rf "$override" "$UPGRADE_STATE"
mkdir -p "$override/deploy" "$UPGRADE_STATE"

# ── The release ──

# Its example and module, its lab settings, and the chart it published, as a person who installed it has them.
git -C "$repo" archive "$release" terraform | tar -x -C "$override/deploy"
mkdir -p "$override/deploy/charts"
git -C "$repo" show "$release:aspire/Lembos.Deploy.AppHost/lembos-install/terraform.tfvars" > "$override/terraform.tfvars"
jq -n --arg version "${release#v}" '{ chart: { version: $version } }' > "$override/chart.auto.tfvars.json"
git -C "$repo" show "$release:aspire/Lembos.Deploy.AppHost/values.aspire.yaml" | sample_on > "$override/values.yaml"
grep -q '^    enabled: true' "$override/values.yaml" || { echo "The values of $release have no sampleData to turn on." >&2; exit 1; }

"$repo/scripts/lab-reset.sh"
(cd "$repo" && aspire start)
# A slow network can run past one of the release's Helm waits while the cluster pulls its images one at a time. A
# person applies again, when the images are already pulled, so the test does too, once. The upgrade gets no
# second try: it is the change under test.
if ! wait_for_install; then
  echo "Applying $release again, as a person would after a Helm wait ran out…"
  (cd "$repo" && aspire resource lembos-install start --non-interactive --nologo)
  until_running
  wait_for_install
fi
check BeforeTheUpgrade_TheSampleIsBuilt_AndWhatItHoldsIsRecorded

# ── The upgrade ──

# This checkout over it, applied as every start applies: terraform apply, which upgrades the Helm release.
rm -rf "$override/deploy" "$override/terraform.tfvars" "$override/chart.auto.tfvars.json"
sample_on < "$lab/values.aspire.yaml" > "$override/values.yaml"
(cd "$repo" && aspire stop)
(cd "$repo" && aspire start)
wait_for_install
check AfterTheUpgrade_NothingIsLost
