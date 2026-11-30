# Lab2 — MariaDB Galera on AWS

Three Galera servers start from an image with MariaDB already installed. An AWS test client checks database access through an internal load balancer.

## Deploy

Run from the project root with Terraform `>= 1.5, < 2.0`, AWS CLI v2, Bash, OpenSSH, OpenSSL, and `jq`. The lab uses the default VPC.

Copy `terraform/terraform.tfvars.example` to `terraform/terraform.tfvars` on first setup and set `ssh_cidr` to your public IPv4 address followed by `/32`. Use the account and region where you built the Lab 1 image. If your profile or region differs from `taltech` or `eu-north-1`, update `aws_profile` and `aws_region` in `terraform.tfvars` and in the commands below.

```bash
aws sso login --profile taltech
```

Build with Packer if there’s no available `lab2-galera-*` image or you’ve changed the package versions. Packer finds the Lab 1 image by name. Use the same `ssh_cidr` as above.

```bash
packer init packer
packer build -var 'aws_profile=taltech' -var 'aws_region=eu-north-1' \
  -var 'ssh_cidr=YOUR_PUBLIC_IP/32' packer
```

Terraform selects the newest available Lab 2 image for new database servers. Review the plan for replacements if you have an older deployment.

```bash
bash scripts/create-test-key.sh  # First-time setup only.
bash scripts/plan.sh
# Review the plan before applying.
terraform -chdir=terraform apply tfplan
```

The scripts read their AWS settings from `terraform -chdir=terraform output -json script_settings` after apply.

## Initialize and test

Use `init` only on a fresh cluster.

```bash
bash scripts/nodes/check-nodes.sh installation
bash scripts/nodes/cluster.sh init
bash scripts/nodes/test-replication.sh
bash scripts/nodes/setup-client.sh
bash scripts/nodes/test-load-balancer.sh
```

## Scaling

Start with three healthy servers and stop any separate watcher or load publisher. Run `bash scripts/demo-scaling.sh` to scale from three to five and back, checking replication and database access at both sizes.

Outside the demo, run `bash scripts/nodes/watch-cluster.sh` on an awake laptop with a valid AWS login. It keeps polling through a server failure and joins the replacement. Stop it before manual joining or running `bash scripts/nodes/scale-in.sh`. Scale-in removes one server at a time and requires the alarm to be `OK`. Both join and scale-in refresh the saved addresses that MariaDB uses at startup.

## Cleanup

Stop any running demo, watcher, or load publisher. Run `terraform -chdir=terraform destroy` to remove the lab infrastructure and database data.
