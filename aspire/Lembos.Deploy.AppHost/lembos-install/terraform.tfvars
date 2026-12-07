# The lab's settings for terraform/aws/examples/install, as a person keeps theirs beside the example. run.sh adds the
# certificate and the trusted CAs, which only exist on this machine, in lab.auto.tfvars.json.

name  = "lembos"
zones = 2

# A domain with no public DNS: the developer certificate's, which the machine trusts. Traefik answers on 4433, the port
# the app host publishes, because Floci answers AWS's own names on 443.
# No plain HTTP port: Floci gives every load balancer one address, and the components' own load balancers take its 80.
domain      = "dev.localhost"
https_port  = 4433
http_port   = null
private_dns = true

# The emulator's CA plays the part of AWS's RDS bundle.
database_ca_bundle_url = "https://floci-aws-lembos.dev.localhost:4566/_floci/ca.pem"

# The smallest instance, and no deletion protection: the lab is torn down and made again.
postgresql = {
  instance_class      = "db.t4g.micro"
  max_connections     = 150
  deletion_protection = false
}

# What the Worker builds in the lab's account, as the walkthrough and the sample do: VPCs, EKS clusters, databases and
# caches. A lab account is its own to build in; a real install grants only what its blueprints need.
worker_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]

# Where the platform reports to, as a team trying it out would want: Grafana at grafana.dev.localhost:4433.
observability = true

# The app host's MailPit, which asks for no login.
mail = {
  url          = "smtp://mailpit:1025"
  from_address = "lembos@dev.localhost"
}

# This checkout's chart, as the lab has always installed it. run.sh copies the repository with its layout kept.
chart = {
  path = "../../../../charts/lembos"
}
