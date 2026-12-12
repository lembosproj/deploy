#!/usr/bin/env bash
# Removes the app host's lab, so the next `aspire start` installs Lembos in a new, empty account: the emulator's
# account and everything it started there, the install's providers, and MailPit's inbox.
#
#   scripts/lab-reset.sh
#
# Only this app host's own: what is on the network Aspire made for it, found by the hash Aspire names it with, and its
# volumes. The platform's own app host runs a Floci too, on a network of its own, and what that one started is left
# alone, even where it has the same names. The administrator's password is kept: it is a parameter in the app host's
# user secrets. The image caches are kept too (ImageCache.cs): they hold what the next start would download again.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"

(cd "$repo" && aspire stop) || true

network="$(docker network ls --format '{{.Name}}' | grep -E '^aspire-persistent-network-[0-9a-f]+-Lembos\.Deploy$' | head -1 || true)"
if [[ -n "$network" ]]; then
  hash="${network#aspire-persistent-network-}"
  hash="${hash%-Lembos.Deploy}"

  # Floci first: while it runs, it starts again what its state says should run.
  docker stop "floci-aws-${hash}" >/dev/null 2>&1 || true

  # What Floci started on it: the clusters, databases and caches, with their volumes, and their VPCs' networks. Not
  # Floci's image registry, a cache that every Floci on this machine shares.
  started="$(docker ps -a --filter label=floci=true --filter "network=$network" --format '{{.Names}}' |
    grep -v -x floci-aws-ecr-registry || true)"
  vpc_networks=""
  if [[ -n "$started" ]]; then
    volumes="$(docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}' $started)"
    vpc_networks="$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' $started |
      tr ' ' '\n' | grep '^floci-aws-vpc-' | sort -u || true)"
    docker rm -f $started >/dev/null
    [[ -n "${volumes// /}" ]] && docker volume rm -f $volumes >/dev/null
  fi

  # Floci, its UI and MailPit: persistent, so `aspire stop` leaves them running. The VPCs' networks go once Floci,
  # also on them, has gone.
  containers="$(docker ps -a --format '{{.Names}}' | grep -E "^(floci-aws|floci-aws-ui|mailpit)-${hash}$" || true)"
  [[ -n "$containers" ]] && docker rm -f $containers >/dev/null
  [[ -n "$vpc_networks" ]] && docker network rm $vpc_networks >/dev/null
fi

# Floci's account, and lembos-install's providers and lock.
docker volume rm -f lembos-deploy-floci lembos-deploy-install >/dev/null
rm -rf "$repo/aspire/Lembos.Deploy.AppHost/.lab"

echo "The lab is removed. aspire start installs it again."
