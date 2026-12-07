# Points kubectl at the lab's cluster, for the current shell:
#
#   source scripts/lab-env.sh
#   k get pods                  # kubectl in the lembos namespace
#   lembos-admin-password       # the administrator's password, also the app host's admin-password parameter
#
#   source scripts/lab-env.sh northwind-dev    # an environment's cluster instead, by its EKS cluster's name
#
# The cluster is the k3s container Floci runs for that EKS cluster: the install's, lembos, unless another is named. Its API is published on a port of this
# machine, which k3s's own kubeconfig is pointed at: `aws eks update-kubeconfig` names the address the cluster's pods
# use, which this machine does not reach. Source it again after the lab is made anew.

_lab_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
# Found by what Floci labels it with: its container's name carries the region only outside Floci's default one.
_lab_name="${1:-lembos}"
_lab_cluster="$(docker ps -q --filter label=io.floci.service=eks --filter "label=io.floci.resource-id=$_lab_name" | head -1)"
_lab_port="$(docker port "$_lab_cluster" 6443/tcp | head -1)"

mkdir -p "$_lab_root/aspire/Lembos.Deploy.AppHost/.lab"
if [[ "$_lab_name" == lembos ]]; then
    export KUBECONFIG="$_lab_root/aspire/Lembos.Deploy.AppHost/.lab/kubeconfig.yaml"
else
    export KUBECONFIG="$_lab_root/aspire/Lembos.Deploy.AppHost/.lab/kubeconfig-$_lab_name.yaml"
fi
(umask 077 && docker exec "$_lab_cluster" cat /etc/rancher/k3s/k3s.yaml |
  sed "s#https://127.0.0.1:6443#https://127.0.0.1:${_lab_port##*:}#" > "$KUBECONFIG")
unset _lab_root _lab_name _lab_cluster _lab_port

alias k='kubectl --namespace lembos'

# Grafana's admin user, whose password its chart generated.
lembos-grafana-password() {
    kubectl --namespace observability get secret prometheus-grafana -o jsonpath='{.data.admin-password}' | base64 -d
    echo
}

lembos-admin-password() {
    kubectl --namespace lembos get secret lembos-secrets -o jsonpath='{.data.identity-admin-password}' | base64 -d
    echo
}
