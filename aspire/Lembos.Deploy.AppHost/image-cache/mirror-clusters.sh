#!/bin/sh
# Points every cluster Floci runs at the lab's image caches (ImageCache.cs): a hosts.toml for each registry, which k3s's
# containerd reads on every pull. A cluster is looked at again every few seconds, so one that Floci starts later, or
# one whose files are gone after a restart, is pointed at them too.
#
# IMAGE_CACHES lists "registry=upstream=cache" entries, docker.io last.
set -u

certs=/var/lib/rancher/k3s/agent/etc/containerd/certs.d
last="${IMAGE_CACHES##* }"
marker="$certs/${last%%=*}/hosts.toml"

while :; do
  for cluster in $(docker ps -q --filter label=io.floci.service=eks); do
    docker exec "$cluster" test -f "$marker" 2>/dev/null && continue

    for entry in $IMAGE_CACHES; do
      registry="${entry%%=*}"
      rest="${entry#*=}"
      upstream="${rest%=*}"
      cache="${rest##*=}"
      # The registry itself stays the server: containerd tries the cache first, and the registry where the cache does
      # not answer.
      printf 'server = "%s"\n\n[host."http://%s:5000"]\n  capabilities = ["pull", "resolve"]\n' "$upstream" "$cache" |
        docker exec -i "$cluster" sh -c "mkdir -p '$certs/$registry' && cat > '$certs/$registry/hosts.toml'" ||
        continue 2
    done

    echo "$(docker inspect -f '{{.Name}}' "$cluster" | tr -d /) pulls through the image caches."
  done
  sleep 3
done
