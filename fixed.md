# Lab 2 fixes

## Deployment and infrastructure

- Add `bash scripts/deploy.sh` as the single entry point after AWS login. It detects the laptop’s public IPv4 address, reuses or generates the SSH key, prepares the database AMI, and saves a Terraform plan for review. After approval, it applies the plan, initializes a newly created cluster, and verifies Galera membership, replication, and SQL access through the load balancer.
- Discover the latest available x86-64 `gim-bank-tracker-base-*` AMI owned by the lab account. Remove the manual AMI ID variable. Build a `lab2-galera-*` image from that base with Packer. Deploy using the newest available Lab 2 image and build a new one explicitly when the package versions or recipe change. Pin the MariaDB server and backup packages to `1:10.11.14-0ubuntu0.24.04.1` and Galera to `26.4.16-2build4` in an Ubuntu Noble archive snapshot. Verify the package versions during the bake and remove APT installation from database startup. [Ubuntu package index](https://packages.ubuntu.com/search?keywords=adb&suite=noble-updates), [Ubuntu Snapshot Service](https://snapshot.ubuntu.com/)
- Require IMDSv2 on the database nodes and test client. Remove public IPs from database nodes and connect to their private IPs through the existing test client as an SSH jump host. Make the NLB internal, allow SQL ingress from the test client’s security group, and enable cross-zone balancing so a zone with no healthy target can use targets in other zones. [AWS NLB security groups](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/load-balancer-security-groups.html), [AWS NLB cross-zone balancing](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/edit-load-balancer-attributes.html)
- Define the AWS profile and region in Terraform. Export them with the ASG name, alarm name, target group ARN, and test-client connection details. Have the watcher, scaling demo, and node utilities read these outputs through a shared helper. Discover node membership live from AWS.

## Cluster lifecycle and idempotence

- Keep the laptop watcher and poll every 30 seconds. If three nodes drop to two, report degraded membership and keep polling. When a replacement is ready, join it using verified, synchronized members of the existing Primary component. Retry transient discovery and startup failures. If quorum is lost, report the condition and wait. Reserve bootstrap for explicit initialization of verified fresh nodes.
- When membership changes, refresh the saved Galera peer list on surviving and newly joined members. Use confirmed members’ private IPs, update the file atomically only when its contents change, and leave running MariaDB processes connected. Refresh the survivors’ peer lists after controlled scale-in as well. [MariaDB Galera cluster addresses](https://mariadb.com/docs/galera-cluster/galera-management/configuration/galera-cluster-address)
- Require the CloudWatch alarm to be `OK` before draining, before stopping MariaDB, and immediately before termination. If the alarm becomes unreadable or leaves `OK` after draining, abort and attempt to restore the candidate to service while termination is still unrequested. Retain the existing ASG membership and Galera survivor checks. [AWS CloudWatch alarm behavior](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/CloudWatch_Alarms.html)
- On repeat deployment, reuse the image and key, preserve the existing test-client password, and verify the cluster using the existing test data. A healthy repeat deploy should leave MariaDB processes running and peer files unchanged. If deployment finds an existing ASG with no healthy Primary component, stop with recovery instructions.

## Rollout and acceptance checks

- Use a fresh stack for the revised lab. Keep cleanup of the previous stack separate and require an explicit decision before destroying its data. Document the one-command deployment, watcher operation, scale-in, and lab limits in the README.
- Run Bash, Terraform, and Packer validation. Fix the local AWS provider loading issue before relying on `terraform validate`. Add mock checks for a watcher surviving a three-to-two-to-three replacement, alarm failures before and during scale-in, and an unchanged peer file on repeat reconciliation.
- In an authenticated AWS session, deploy twice and confirm the second run reuses the AMI and preserves MariaDB process IDs. Verify private SSH, IMDSv2, and SQL access through the internal NLB. Run the three-to-five-to-three demo, replace one of three nodes with the watcher running, and reboot a survivor after replacement to confirm it rejoins using the refreshed peers.

## Teacher feedback covered

### Lab 2

| Teacher feedback | Planned fix |
| --- | --- |
| The AMI lookup uses an ID copied from Lab 1. | Look up `gim-bank-tracker-base-*` by name with `most_recent = true`. |
| New nodes depend on the laptop watcher, which exits when one of three nodes fails. | Use the teacher’s watcher option. Keep polling through the failure and join the replacement when it is ready. |
| Standalone scale-in can fight the scale-out policy while the alarm is in `ALARM`. | Check for `OK` before draining, stopping MariaDB, and terminating the candidate. |
| Running nodes keep stale peer lists after membership changes. | Refresh saved peer lists after joins, replacements, and controlled scale-in without restarting MariaDB. |
| MariaDB is installed from APT at boot without a version pin. | Bake pinned MariaDB and Galera packages into the database AMI. |
| The database NLB is public even though the test client is in the same VPC. | Use an internal NLB and allow SQL traffic from the test client’s security group. |
| Scripts have independent ASG, AWS profile, and region defaults. | Read those values from Terraform outputs through shared script logic. |

### Lab 1 feedback applied to Lab 2

| Teacher feedback | How it applies to Lab 2 |
| --- | --- |
| Deploy in one command and automate manual setup. | **Covered.** The deploy command discovers the AMI, detects the SSH CIDR, provisions the stack, and verifies it. The two console-created secrets belong to the Lab 1 application. |
| Skip repeat deployment work and avoid unnecessary restarts. | **Covered.** Reuse the AMI and SSH key, preserve the client password, and update peer files only when they change. |
| Make Ansible roles self-contained. | **Lab 1 only.** Lab 2 deploys with Terraform, Packer, and Bash. |
| Make `deploy.yml --limit backend` work with private addresses from inventory. | **Lab 1 only.** Lab 2 has no Ansible inventory or backend play. Its scripts discover private database addresses from AWS. |
| Declare Terraform requirements, require IMDSv2, and remove public IPs from internal instances. | **Covered.** Lab 2 already declares the Terraform version and its AWS provider. The plan adds IMDSv2 and moves database SSH behind the test client. |
| Replace Prisma schema pushes with versioned migrations. | **Lab 1 only.** Prisma belongs to the Lab 1 application. |
| Run the application backend under a dedicated user. | **Lab 1 only.** The feedback refers to Lab 1’s application backend. |
| Serve HTTPS or close port 443. | **Lab 1 only.** Lab 2 exposes a MariaDB listener on port 3306. |
