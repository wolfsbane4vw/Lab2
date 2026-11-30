#!/usr/bin/env bash
# Shared laptop-side helpers. Callers enable set -euo pipefail.
project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
key_path="$project_dir/terraform/database-key.pem"
ssh_options=(
  -i "$key_path"
  -o BatchMode=yes
  -o ConnectTimeout=10
  -o StrictHostKeyChecking=accept-new
)

load_script_settings() {
  local settings aws_profile aws_region

  if ! settings="$(terraform -chdir="$project_dir/terraform" output -json script_settings)"; then
    echo "Could not read script_settings. Apply the Terraform plan first." >&2
    return 1
  fi

  aws_profile="$(jq -er '.aws_profile' <<< "$settings")" || return 1
  aws_region="$(jq -er '.aws_region' <<< "$settings")" || return 1
  asg_name="$(jq -er '.asg_name' <<< "$settings")" || return 1
  alarm_name="$(jq -er '.alarm_name' <<< "$settings")" || return 1
  target_group_arn="$(jq -er '.target_group_arn' <<< "$settings")" || return 1

  if [[ -n "${1:-}" && "$1" != "$asg_name" ]]; then
    echo "The requested group differs from Terraform's group: $asg_name" >&2
    return 1
  fi

  aws_options=(--profile "$aws_profile" --region "$aws_region" --no-cli-pager)
}

discover_nodes() {
  load_script_settings "${1:-}" || return 1

  aws ec2 describe-instances \
    "${aws_options[@]}" \
    --filters \
      "Name=tag:aws:autoscaling:groupName,Values=$asg_name" \
      "Name=instance-state-name,Values=running" \
      --query 'Reservations[].Instances[].{instance_id:InstanceId,private_ip:PrivateIpAddress}' \
      --output json |
      jq -e '
        if type == "array" and all(.[];
          (.instance_id | type == "string" and length > 0) and
          (.private_ip | type == "string" and length > 0)
          ) then
            sort_by(.instance_id) |
            map(. + {ssh_target: (.instance_id + "@" + .private_ip)})

        else error("Discovery requires instance IDs and private IPs")
        end'

}

require_nodes() {
  local nodes="$1"
  local minimum="${2:-1}"
  if ! jq -e --argjson minimum "$minimum" 'length >= $minimum' <<< "$nodes" > /dev/null; then
    echo "Expected at least $minimum running ASG nodes." >&2
    return 1
  fi
}

ssh_through_test_client() {
  local target="$1" input_flag="$2"
  shift 2

  local ip="${target#*@}"
  local host_key_name="${target%@*}"
  local client_ip proxy_command

  if ! client_ip="$(terraform -chdir="$project_dir/terraform" output -raw test_client_public_ip)" ||
     [[ -z "$client_ip" ]]; then
    echo "Could not read the test client's public IP from Terraform." >&2
    return 1
  fi

  printf -v proxy_command '%q ' \
    ssh "${ssh_options[@]}" -W '%h:%p' "ubuntu@$client_ip"

  ssh "$input_flag" "${ssh_options[@]}" \
    -o "HostKeyAlias=$host_key_name" \
    -o "ProxyCommand=$proxy_command" "ubuntu@$ip" "$@"
}

# Commands must not consume the caller's loop input.
ssh_node() {
  local target="$1"
  shift
  ssh_through_test_client "$target" -n "$@"
}

# Remote scripts need SSH to pass their input through.
ssh_script() {
  local target="$1"
  shift
  ssh_through_test_client "$target" -T 'sudo -n bash -s --' "$@"
}

refresh_node_peers() {
  local ip="$1"
  local peers="$2"

  ssh_script "$ip" "$peers" <<'REMOTE'
    set -euo pipefail

    config=/etc/mysql/mariadb.conf.d/90-galera-node.cnf

    if [[ -z "$1" ]] || ! grep -q '^wsrep_cluster_address=' "$config"; then
      echo "Cannot refresh peers: peer list or Galera configuration is missing." >&2
      exit 1
    fi

    updated="$(mktemp "${config}.XXXXXX")"
    trap 'rm -f "$updated"' EXIT

    sed "s|^wsrep_cluster_address=.*|wsrep_cluster_address=gcomm://$1|" \
      "$config" > "$updated"

    if ! cmp -s "$config" "$updated"; then
      chmod --reference="$config" "$updated"
      mv "$updated" "$config"
    fi
REMOTE
}

# SQL is constructed internally by the callers, not accepted from external input.
ssh_sql() {
  local ip="$1"
  local sql="$2"
  ssh_node "$ip" "sudo -n timeout 15 mariadb --batch --skip-column-names --execute=\"$sql\""
}

ensure_readiness_account() {
  ssh_sql "$1" \
    "CREATE USER IF NOT EXISTS 'lab2_health'@'localhost' IDENTIFIED VIA unix_socket;"
}

wait_for_ssh() {
  local ip="$1"
  local attempt

  echo "Waiting for SSH on $ip..."

  for attempt in {1..60}; do
    if ssh_node "$ip" true 2>/dev/null; then
      echo "SSH ready on $ip"
      return 0
    fi

    sleep 5
  done

  echo "SSH did not become available on $ip after 60 attempts." >&2
  return 1
}

wait_for_installation() {
  local ip="$1"
  echo "Waiting for startup to finish on $ip, then checking preinstalled packages..."

  ssh_script "$ip" <<'REMOTE'
set -euo pipefail

timeout 600 cloud-init status --wait

for package in mariadb-server mariadb-backup galera-4 rsync; do
  status="$(
    dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true
  )"

  if [[ "$status" != "install ok installed" ]]; then
    echo "Required package is missing: $package" >&2
    exit 1
  fi
done
REMOTE
}
