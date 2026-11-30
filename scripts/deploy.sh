#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

resume_setup=false
if [[ "${1:-}" == "--resume-setup" ]]; then
  resume_setup=true
  shift
fi

if (( $# != 0 )); then
  echo "Usage: bash scripts/deploy.sh [--resume-setup]" >&2
  exit 1
fi

if ! public_ip="$(curl -4fsS --max-time 10 https://checkip.amazonaws.com)" ||
   [[ -z "$public_ip" ]]; then
  echo "Could not detect your public IPv4 address." >&2
  exit 1
fi

bash "$project_dir/scripts/create-test-key.sh"

plan_path="$(mktemp "${TMPDIR:-/tmp}/lab2-plan.XXXXXX")"
trap 'rm -f -- "$plan_path"' EXIT

LAB2_PLAN_PATH="$plan_path" \
  bash "$project_dir/scripts/plan.sh" -var "ssh_cidr=$public_ip/32"

echo "Review the Terraform plan above."
if ! read -r -p "Apply this plan? Type yes: " confirmation ||
   [[ "$confirmation" != "yes" ]]; then
  echo "Deployment cancelled."
  exit 1
fi

fresh_stack="$(
  terraform -chdir="$project_dir/terraform" show -json "$plan_path" |
    jq -r '
      (any(.prior_state.values.root_module.resources[]?; .mode == "managed") | not)
      and any(.resource_changes[]?;
        .address == "aws_autoscaling_group.database" and
        .change.actions == ["create"])
    '
)"

terraform -chdir="$project_dir/terraform" apply "$plan_path"

if [[ "$fresh_stack" == "true" ]]; then
  bash "$project_dir/scripts/nodes/cluster.sh" init
elif [[ "$resume_setup" == "true" ]]; then
  bash "$project_dir/scripts/nodes/cluster.sh" resume
else
  nodes="$(bash "$project_dir/scripts/nodes/discover-nodes.sh")"
  node_count="$(jq -r 'length' <<< "$nodes")"

  if (( node_count < 3 )); then
    echo "Expected at least three running database servers." >&2
    exit 1
  fi

  bash "$project_dir/scripts/nodes/check-nodes.sh" cluster "$node_count"
fi

if [[ "$fresh_stack" == "true" || "$resume_setup" == "true" ]]; then
  bash "$project_dir/scripts/nodes/test-replication.sh"
  bash "$project_dir/scripts/nodes/setup-client.sh" --keep-password
fi

source "$project_dir/scripts/lib/nodes.sh"
load_script_settings

echo "Waiting for the load balancer to see healthy database servers..."
aws elbv2 wait target-in-service \
  "${aws_options[@]}" \
  --target-group-arn "$target_group_arn"

bash "$project_dir/scripts/nodes/test-load-balancer.sh"



