#!/bin/sh
# Lembos installed in the lab's AWS account as a person installs it in theirs, following
# terraform/aws/examples/install's README: an AWS profile, a copy of the example with its settings, the state in S3,
# then terraform apply. Every start applies again; with nothing changed, it plans no changes.
#
# Only the way this machine reaches the account is the lab's own: Floci answers AWS's own names, and its CA is
# trusted, as a company's CA is on its machines. Nothing in the module, the example or the chart knows it is Floci.
# lab.tf and lab_override.tf, below, hold what the lab needs where Floci differs from AWS.
set -eu

# ── The machine ──

# Floci's CA, fetched over the Docker network, where Floci also answers on plain HTTP. Then Floci as the resolver: it
# answers *.amazonaws.com with its own address, and passes every other name on. Floci reports healthy before Docker's
# resolver knows its name on this network ("bad address 'floci-aws'"), so the first fetch waits up to a minute for it.
tries=0
until wget -q -O /usr/local/share/ca-certificates/floci.crt http://floci-aws:4566/_floci/ca.pem; do
  tries=$((tries + 1))
  [ "$tries" -lt 30 ] || { echo "Floci's CA could not be fetched from http://floci-aws:4566." >&2; exit 1; }
  sleep 2
done
update-ca-certificates 2>/dev/null
floci="$(getent hosts floci-aws | awk '{ print $1 }')"
printf 'nameserver %s\n' "$floci" > /etc/resolv.conf
# The AWS CLI reads its own bundle, not the machine's, unless told.
export AWS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

# ── The AWS profile ──

# The account's administrator key, and the role the install runs as: EKS refuses a cluster token signed with a key
# whose secret is public, as Floci's is (QuickstartAwsRole.cs). The app host makes the role once Floci is ready.
mkdir -p ~/.aws
cat > ~/.aws/credentials <<EOF
[deployer]
aws_access_key_id = floci
aws_secret_access_key = floci
EOF
cat > ~/.aws/config <<EOF
[profile lab]
role_arn = $LAB_ROLE_ARN
source_profile = deployer
region = $AWS_REGION
EOF
export AWS_PROFILE=lab

tries=0
until aws sts get-caller-identity --query Arn --output text; do
  tries=$((tries + 1))
  [ "$tries" -lt 30 ] || { echo "The role $LAB_ROLE_ARN cannot be assumed." >&2; exit 1; }
  sleep 2
done

# ── The example and its settings ──

# The upgrade test (aspire/Lembos.Deploy.Upgrade) installs the last release first, and then this checkout over it. For
# the first install it writes that release here: its example and module in deploy/, its settings in terraform.tfvars,
# the published chart it names in chart.auto.tfvars.json. It writes values.yaml for both installs, the lab's values
# with the sample on. The folder is git-ignored; without it, the lab installs this checkout with its own values.
override=/settings/override
source=/deploy
settings=/settings/terraform.tfvars
values=/values/values.aspire.yaml
[ -d "$override/deploy" ] && source="$override/deploy"
[ -f "$override/terraform.tfvars" ] && settings="$override/terraform.tfvars"
[ -f "$override/values.yaml" ] && values="$override/values.yaml"

# A fresh copy of this checkout on every start, its layout kept, so the example finds the module and the chart where
# its paths say. What a person may have left beside the example in place is not copied.
work=/lab/work
rm -rf "$work"
mkdir -p "$work"
rsync -a --exclude .terraform --exclude .terraform.lock.hcl --exclude '*.tfstate*' --exclude '*.tfvars' \
  --exclude '*.tfvars.json' --exclude '*_override.tf' --exclude /terraform/aws/examples/install/values.yaml \
  "$source/terraform" "$source/charts" "$work"/
cd "$work/terraform/aws/examples/install"

cp "$settings" terraform.tfvars
[ -f "$override/chart.auto.tfvars.json" ] && cp "$override/chart.auto.tfvars.json" .
umask 077

# The administrator's password, the app host's admin-password parameter, in the values as a person would put it there.
cp "$values" values.yaml
printf '\nsecrets:\n  identityAdminPassword: %s\n' "$(jq -n --arg password "$LAB_ADMIN_PASSWORD" '$password')" >> values.yaml

# Traefik serves the developer certificate. The services trust it, for Identity's origin, and Floci's CA, for AWS's
# endpoints.
jq -n --rawfile crt "$CERTIFICATE_PATH" --rawfile key "$CERTIFICATE_KEY_PATH" \
  --rawfile floci /usr/local/share/ca-certificates/floci.crt '
  ($crt | rtrimstr("\n")) as $crt |
  {
    certificate: { certificate: ($crt + "\n"), private_key: $key },
    trusted_ca: ($crt + "\n" + $floci)
  }' > lab.auto.tfvars.json
umask 022

# The state in S3, as an install in an account keeps it, so the copy above can be thrown away on the next start.
state_bucket=lembos-lab-terraform-state
aws s3api head-bucket --bucket "$state_bucket" 2>/dev/null ||
  aws s3api create-bucket --bucket "$state_bucket" \
    --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
# Only this container applies the lab's state, one start at a time, so a lock it finds was left by a start that
# `aspire stop` ended: released, as a person would release it with terraform force-unlock.
aws s3api delete-object --bucket "$state_bucket" --key lembos/terraform.tfstate.tflock >/dev/null
cat > backend.tf <<EOF
terraform {
  backend "s3" {
    bucket       = "$state_bucket"
    key          = "lembos/terraform.tfstate"
    region       = "$AWS_REGION"
    use_lockfile = true
  }
}
EOF

# Floci chooses an EKS Auto Mode load balancer's subnets from the cluster's own subnets only, while AWS's load balancer
# controller finds the tagged ones anywhere in the VPC. The module gives the cluster its private subnets, so Traefik's
# internet-facing load balancer found none and its release timed out. The lab's account tags those subnets for public
# load balancers as well; the module and the example are left as an install in AWS runs them.
cat > lab.tf <<'EOF'
data "aws_subnets" "lab_cluster" {
  filter {
    name   = "vpc-id"
    values = [module.lembos.vpc_id]
  }
  tags = { "kubernetes.io/role/internal-elb" = "1" }

  # Read once the subnets exist: the VPC's id is known before them.
  depends_on = [module.lembos]
}

resource "aws_ec2_tag" "lab_public_load_balancers" {
  count       = var.zones
  resource_id = data.aws_subnets.lab_cluster.ids[count.index]
  key         = "kubernetes.io/role/elb"
  value       = "1"
}
EOF

# Floci builds its EBS driver the first time a cluster needs it, and volumes wait about four minutes for it. Loki and
# Tempo would spend most of Helm's five minutes waiting. An account in AWS has the driver from the start.
cat > lab_override.tf <<'EOF'
resource "helm_release" "loki" {
  timeout = 900
}

resource "helm_release" "tempo" {
  timeout = 900
}
EOF

# ── Apply ──

# The providers and their lock outlive the copy, so a start downloads nothing new.
export TF_PLUGIN_CACHE_DIR=/lab/plugins
mkdir -p "$TF_PLUGIN_CACHE_DIR"
[ -f /lab/.terraform.lock.hcl ] && cp /lab/.terraform.lock.hcl .

terraform init -input=false
cp .terraform.lock.hcl /lab/.terraform.lock.hcl
# `aspire stop` ends the container with SIGTERM, which sh does not pass on. Terraform gets it as an interrupt instead,
# so it stops between steps, records what it made and releases its lock.
terraform apply -input=false -auto-approve &
apply=$!
trap 'kill -INT "$apply" 2>/dev/null' TERM INT
until wait "$apply"; do
  kill -0 "$apply" 2>/dev/null || exit 1
done
trap - TERM INT
echo "Lembos is at $(terraform output -raw portal_url)"
