# Lab2 — MariaDB Galera on AWS

Three Galera servers start from an image with MariaDB already installed. An AWS test client checks database access through an internal load balancer.

## Architecture

```mermaid
flowchart LR
    laptop["Operator laptop<br/>Terraform, watcher, scaling scripts"]

    subgraph region["AWS region"]
        base_ami["Lab 1 base AMI"]
        database_ami["Lab 2 database AMI"]
        alarm["CloudWatch alarm<br/>Simulated load ≥ 70%"]
        asg["EC2 Auto Scaling group<br/>Starts at 3, scales to 5"]

        subgraph vpc["Default AWS VPC"]
            client["EC2 test client<br/>Public IP, Python SQL client, SSH jump host"]
            nlb["Internal Network Load Balancer"]

            subgraph galera["MariaDB Galera cluster · no public IPs"]
                db1["DB node 1"] <-->|Galera replication| db2["DB node 2"]
                db2 <--> db3["DB node 3"]
                db3 <--> db1
            end

            client -->|SQL · TCP 3306| nlb
            nlb -->|SQL · TCP 3306| galera
            nlb -.->|HTTP /ready · port 9200| galera
            client -.->|SSH jump · TCP 22| galera
        end

        base_ami -.->|Test client image| client
        base_ami -.->|Packer adds pinned MariaDB and Galera| database_ami
        database_ami -.->|Database launch template| asg
        alarm -->|Requests 5 instances| asg
        asg -->|Launches and replaces instances| galera
    end

    laptop -.->|SSH · TCP 22 · operator IP only| client
    laptop -.->|Publishes simulated load| alarm
    laptop -.->|Requests scale-in when alarm is OK| asg
```

The diagram shows the three starting database nodes. The watcher or scaling script joins new instances to Galera over SSH through the test client. Controlled scale-in removes one node at a time.

## Setup

Run from the project root with Terraform `>= 1.5, < 2.0`, AWS CLI v2, Bash, OpenSSH, OpenSSL, `curl`, and `jq`. Use the account and region where you built the Lab 1 image.

The commands use the Terraform defaults `taltech` and `eu-north-1`. If yours differ, set `aws_profile` and `aws_region` in `terraform/terraform.tfvars` and update the commands below.

```bash
aws sso login --profile taltech
```

Build the database image with Packer if there’s no available `lab2-galera-*` image or you’ve changed the pinned package versions. Replace `YOUR_PUBLIC_IP` with your public IPv4 address.

```bash
packer init packer
packer build -var 'aws_profile=taltech' -var 'aws_region=eu-north-1' \
  -var 'ssh_cidr=YOUR_PUBLIC_IP/32' packer
```

## Deploy

```bash
bash scripts/deploy.sh
```

Review and confirm the Terraform plan, then follow the database password prompts. If the first deployment is interrupted during setup, run `bash scripts/deploy.sh --resume-setup`.

## Verify redeployment

```bash
bash -c '
  set -euo pipefail
  source scripts/lib/nodes.sh
  discover_nodes | jq -r ".[].ssh_target" | while IFS= read -r node; do
    printf "%s " "$node"
    ssh_node "$node" systemctl show mariadb --property=MainPID --value
  done
'
```

```bash
bash scripts/deploy.sh
```

```bash
bash -c '
  set -euo pipefail
  source scripts/lib/nodes.sh
  discover_nodes | jq -r ".[].ssh_target" | while IFS= read -r node; do
    printf "%s " "$node"
    ssh_node "$node" systemctl show mariadb --property=MainPID --value
  done
'
# Confirm the MariaDB process IDs match the first run.
```

## Test scaling

```bash
# Stop any standalone watcher or load publisher before running this test.
bash scripts/demo-scaling.sh
```

## Test instance recovery

```bash
# Start with three healthy nodes. Leave the watcher running in this terminal.
bash scripts/nodes/watch-cluster.sh
```

```bash
# After `Continuing to watch`, terminate one database instance in the AWS EC2 console.
# Pick an instance ID from the watcher's three-node list.
# Once the watcher joins the replacement, run this in a second terminal from Lab2.
bash scripts/nodes/check-nodes.sh cluster 3
# Confirm a new instance ID, the same Galera cluster ID, and three passing nodes.
# Press Ctrl+C in the watcher terminal when finished.
```

## Standalone watcher

Run `bash scripts/nodes/watch-cluster.sh` on an awake laptop with a valid AWS login. It keeps polling through an EC2 instance failure and joins the replacement. If only MariaDB stops and the instance stays healthy, Auto Scaling leaves it in place. Stop the watcher before manual joining or running `bash scripts/nodes/scale-in.sh`. Scale-in removes one server at a time and requires the alarm to be `OK`. Both join and scale-in refresh the saved addresses that MariaDB uses at startup.

## Cleanup

Stop any running scaling test, watcher, or load publisher. Run the teardown script with the same AWS setup you used to deploy. It detects your public IPv4 address automatically. Review the plan before typing `yes` to delete the lab infrastructure and database data.

```bash
bash scripts/teardown.sh
```
