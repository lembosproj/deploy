#!/bin/sh
# Backs up an installation that runs the simple PostgreSQL and Redis, and restores it into an empty namespace.
# The steps and their order are the ones a restore on AKS proved (2026-11-22); lembos.dev/docs/run/backup explains
# them. A managed database or Redis is backed up by its provider, and this script refuses to run against one.
#
#   VERSION=<chart version> ./backup-restore.sh backup  <dir>
#   VERSION=<chart version> ./backup-restore.sh restore <dir>
#
# The backup stops every service until the next helm upgrade, so nothing writes while it is taken. The directory
# holds every Secret of the namespace in clear: keep it where you keep the cluster's credentials.
set -eu

NS=${NS:-lembos}
RELEASE=${RELEASE:-lembos}
CHART=${CHART:-oci://ghcr.io/lembosproj/charts/lembos}
VERSION=${VERSION:?the chart version the installation runs}
HELPER_IMAGE=${HELPER_IMAGE:-docker.io/library/alpine:3.22}
SERVICES="identity orchestrator portal worker"
DATABASES="identity orchestrator temporal temporal_visibility"
COMPONENTS="identity,orchestrator,portal,worker,temporal,temporal-ui"

kc() { kubectl -n "$NS" "$@"; }

require_simple() {
  for workload in "sts/$RELEASE-postgresql" "sts/$RELEASE-redis"; do
    kc get "$workload" >/dev/null 2>&1 || {
      echo "No $workload in $NS: this script handles the simple PostgreSQL and Redis only." >&2
      exit 1
    }
  done
}

# Row counts of every table, to compare a restore with its backup.
counts() {
  for db in $DATABASES; do
    kc exec -i "$RELEASE-postgresql-0" -- psql -U postgres -d "$db" -At -F' ' <<'EOF' | sed "s/^/$db /"
select table_schema||'.'||table_name, (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', table_schema, table_name), false, true, '')))[1]::text::bigint
from information_schema.tables where table_type='BASE TABLE' and table_schema not in ('pg_catalog','information_schema') order by 1;
EOF
  done
}

# helper <name> <uid> <claim> <mountPath>: a pod with one volume mounted, for tar and cat.
helper() {
  kc apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: $1}
spec:
  restartPolicy: Never
  securityContext: {runAsUser: $2, runAsGroup: $2, fsGroup: $2, runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: shell
      image: $HELPER_IMAGE
      command: ["sleep", "1800"]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      volumeMounts: [{name: data, mountPath: $4}]
  volumes:
    - name: data
      persistentVolumeClaim: {claimName: $3}
EOF
  kc wait --for=condition=Ready "pod/$1" --timeout=180s >/dev/null
}

stop_services() {
  for s in $SERVICES temporal temporal-ui; do kc scale "deploy/$RELEASE-$s" --replicas=0; done
  kc wait --for=delete pod -l "app.kubernetes.io/component in ($COMPONENTS)" --timeout=180s || true
}

backup() {
  dir=$1
  require_simple
  mkdir -p "$dir" && chmod 700 "$dir"
  umask 077
  stop_services
  # Counted after the stop, because Temporal's task queue drains while it shuts down.
  counts > "$dir/counts.txt"
  kc exec "$RELEASE-postgresql-0" -- pg_dumpall -U postgres --clean --if-exists > "$dir/postgres.sql"
  kc exec "$RELEASE-redis-0" -- sh -c 'export REDISCLI_AUTH="$REDIS_PASSWORD"; redis-cli SAVE >/dev/null && cat /data/dump.rdb' > "$dir/redis.rdb"
  # Every Secret Helm does not make: the setup job's, the ones made by hand, cert-manager's. Helm makes the rest
  # again from the values.
  kc get secret -o json | python3 -c '
import json, sys
d = json.load(sys.stdin)
d["items"] = [s for s in d["items"] if s["type"] != "helm.sh/release.v1"]
for s in d["items"]:
    for k in ("uid", "resourceVersion", "creationTimestamp", "managedFields", "ownerReferences"):
        s["metadata"].pop(k, None)
d.pop("metadata", None)
json.dump(d, sys.stdout)' > "$dir/secrets.json"
  helper lembos-transcripts-backup 1654 "$RELEASE-orchestrator-transcripts" /transcripts
  kc exec lembos-transcripts-backup -- tar czf - -C /transcripts . > "$dir/transcripts.tar.gz"
  kc delete pod lembos-transcripts-backup --wait=false
  helm -n "$NS" get values "$RELEASE" -o yaml > "$dir/values.yaml"
  echo "Backed up to $dir. The services are stopped; a helm upgrade with the same values starts them."
}

restore() {
  dir=$1
  for f in counts.txt postgres.sql redis.rdb secrets.json transcripts.tar.gz values.yaml; do
    [ -f "$dir/$f" ] || { echo "$dir/$f is missing." >&2; exit 1; }
  done
  if helm -n "$NS" status "$RELEASE" >/dev/null 2>&1; then
    echo "$RELEASE is already installed in $NS: restore into an empty namespace." >&2
    exit 1
  fi
  kubectl create namespace "$NS" 2>/dev/null || true
  # Before the install, so the setup job finds the Secrets and keeps them instead of making new ones.
  kc apply -f "$dir/secrets.json"
  set --
  for s in $SERVICES; do set -- "$@" --set "$s.replicas=0"; done
  helm upgrade --install "$RELEASE" "$CHART" --version "$VERSION" -n "$NS" -f "$dir/values.yaml" "$@" --wait --timeout 10m
  require_simple
  kc scale "deploy/$RELEASE-temporal" "deploy/$RELEASE-temporal-ui" --replicas=0
  kc wait --for=delete pod -l "app.kubernetes.io/component in (temporal,temporal-ui)" --timeout=180s || true
  # Two errors about the postgres role are expected: it cannot drop or create itself.
  kc exec -i "$RELEASE-postgresql-0" -- psql -U postgres -q < "$dir/postgres.sql" || true
  # Redis keeps its data as an append-only set whose base file is a snapshot, so the backup becomes that base file.
  kc scale "sts/$RELEASE-redis" --replicas=0
  kc wait --for=delete "pod/$RELEASE-redis-0" --timeout=120s || true
  helper lembos-redis-restore 999 "data-$RELEASE-redis-0" /data
  kc exec -i lembos-redis-restore -- sh -c 'cat > /data/appendonlydir/appendonly.aof.1.base.rdb && : > /data/appendonlydir/appendonly.aof.1.incr.aof' < "$dir/redis.rdb"
  kc delete pod lembos-redis-restore
  kc scale "sts/$RELEASE-redis" --replicas=1
  helper lembos-transcripts-restore 1654 "$RELEASE-orchestrator-transcripts" /transcripts
  kc exec -i lembos-transcripts-restore -- tar xzf - -C /transcripts < "$dir/transcripts.tar.gz"
  kc delete pod lembos-transcripts-restore --wait=false
  helm upgrade "$RELEASE" "$CHART" --version "$VERSION" -n "$NS" -f "$dir/values.yaml" --wait --timeout 10m
  if counts | diff "$dir/counts.txt" -; then
    echo "Every table's row count matches the backup."
  else
    echo "The row counts above differ from the backup's." >&2
    exit 1
  fi
}

case "${1:-}" in
  backup) backup "${2:?a directory}" ;;
  restore) restore "${2:?a directory}" ;;
  *) echo "usage: VERSION=<chart version> $0 backup|restore <dir>" >&2; exit 2 ;;
esac
