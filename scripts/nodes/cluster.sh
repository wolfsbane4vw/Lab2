#!/usr/bin/env bash
# Initial creation and joining are explicit operations; this is not recovery.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/nodes.sh"

action="${1:-}"
if [[ "$action" != "init" && "$action" != "join" && "$action" != "resume" ]]; then
  echo "Usage: bash cluster.sh init|join|resume [asg-name]" >&2
  exit 1
fi

load_script_settings "${2:-}"
nodes="$(discover_nodes "$asg_name")"
require_nodes "$nodes" 3
node_ips="$(jq -r '.[].ssh_target' <<< "$nodes")"

while IFS= read -r ip; do
  wait_for_ssh "$ip"
  wait_for_installation "$ip"
done <<< "$node_ips"

rows="$(jq -r '.[] | [.instance_id, .ssh_target] | @tsv' <<< "$nodes")"
seed_ips="$(jq -r 'map(.private_ip) | join(",")' <<< "$nodes")"

# Check every initial node before changing any node. Existing data needs recovery.
check_fresh() {
  ssh_script "$1" <<'REMOTE'
set -euo pipefail
timeout 300 cloud-init status --wait
if systemctl is-active --quiet mariadb ||
   [[ -e /var/lib/mysql/grastate.dat || -e /var/lib/mysql/gvwstate.dat ]]; then
  echo "Refusing fresh setup: MariaDB is running or previous Galera state exists." >&2
  exit 1
fi
if ! grep -q '^wsrep_cluster_name=' /etc/mysql/mariadb.conf.d/60-galera.cnf; then
  echo "Common Galera configuration is missing. Use the updated Terraform launch template." >&2
  exit 1
fi
REMOTE
}

configure_node() {
    local node_id="$1" ssh_target="$2"
    local private_ip="${ssh_target#*@}"
    ssh_script "$ssh_target" "$node_id" "$private_ip" "$seed_ips" <<'REMOTE'
set -euo pipefail
if systemctl is-active --quiet mariadb; then
  echo "Refusing to overwrite a running node's configuration." >&2
  exit 1
fi
cat > /etc/mysql/mariadb.conf.d/90-galera-node.cnf <<EOF
[mysqld]
wsrep_on=ON
wsrep_node_name=$1
wsrep_node_address=$2
wsrep_cluster_address=gcomm://$3
EOF
REMOTE
}

status_sql="SHOW GLOBAL STATUS WHERE Variable_name IN (
  'wsrep_cluster_status', 'wsrep_local_state_comment',
  'wsrep_ready', 'wsrep_connected');"

node_ready() {
  local status
  status="$(ssh_sql "$1" "$status_sql")" || return 1
  awk '
    $1 == "wsrep_cluster_status" && $2 == "Primary" { ok++ }
    $1 == "wsrep_local_state_comment" && $2 == "Synced" { ok++ }
    $1 == "wsrep_ready" && $2 == "ON" { ok++ }
    $1 == "wsrep_connected" && $2 == "ON" { ok++ }
    END { exit (ok != 4) }
  ' <<< "$status"
}

wait_ready() {
  local attempt
  for attempt in {1..30}; do
    if node_ready "$1" 2>/dev/null; then
      return 0
    fi
    sleep 2
  done
  echo "Node $1 did not become ready. Inspect its MariaDB journal; do not rebootstrap." >&2
  return 1
}

if [[ "$action" == "resume" ]]; then
  action="init"
  while IFS= read -r ip; do
    if node_ready "$ip" 2>/dev/null; then
      action="join"
      break
    fi
  done <<< "$node_ips"
fi

if [[ "$action" == "init" ]]; then
  while IFS=$'\t' read  -r node_id ssh_target; do
    echo "Checking fresh node $node_id"
    check_fresh "$ssh_target"
  done <<< "$rows"

  while IFS=$'\t' read -r node_id ssh_target; do
    echo "Configuring $node_id"
    configure_node "$node_id" "$ssh_target"
  done <<< "$rows"

  first_ip="$(jq -r '.[0].ssh_target' <<< "$nodes")"
  echo "Bootstrapping once on $first_ip"
  check_fresh "$first_ip"
  ssh_node "$first_ip" sudo -n galera_new_cluster
  wait_ready "$first_ip"
else
  # Joining never bootstraps. Require a healthy existing cluster first.
  primary_found=false
  while IFS=$'\t' read -r node_id ssh_target; do
    if node_ready "$ssh_target" 2>/dev/null; then
      primary_found=true
      break
    fi
  done <<< "$rows"
  if [[ "$primary_found" != true ]]; then
    echo "No healthy existing cluster found. Join will not bootstrap or recover one." >&2
    exit 1
  fi
fi

while IFS=$'\t' read -r node_id ssh_target; do
  if [[ "$action" == "join" ]]; then
    if service_state="$(ssh_node "$ssh_target" systemctl is-active mariadb)"; then
      if [[ "$service_state" != "active" ]]; then
        echo "Unexpected MariaDB state on $node_id: $service_state" >&2
        exit 1
      fi

      echo "Existing node $node_id is running; checking Galera readiness."
    else
      status=$?

      if (( status != 3 )) || [[ "$service_state" != "inactive" ]]; then
        echo "Cannot safely join $node_id: could not confirm MariaDB is inactive." >&2
        echo "Exit status: $status; service state: ${service_state:-unknown}" >&2
        exit 1
      fi

      echo "Checking whether stopped node $node_id is fresh..."
      check_fresh "$ssh_target"

      echo "Joining fresh node $node_id to the existing cluster..."
      configure_node "$node_id" "$ssh_target"
    fi
  fi

  ssh_node "$ssh_target" sudo -n systemctl start mariadb

  echo "Waiting for Galera readiness on $node_id..."
  wait_ready "$ssh_target"
  echo "Node $node_id is Primary, Synced, ready and connected."
done <<< "$rows"

bash "$project_dir/scripts/nodes/check-nodes.sh" cluster "$(jq 'length' <<< "$nodes")" "$asg_name"

if ! verified_nodes="$(discover_nodes "$asg_name")" ||
   [[ "$verified_nodes" != "$nodes" ]]; then
  echo "Cluster membership changed during verification. Retry before updating peers." >&2
  exit 1
fi

echo "Checking saved Galera peer addresses and MariaDB startup settings..."

while IFS= read -r ip; do
  refresh_node_peers "$ip" "$seed_ips"
  ssh_node "$ip" '
    if [ "$(systemctl is-enabled mariadb)" != enabled ]; then
      sudo -n systemctl enable mariadb
    fi
  '
done <<< "$node_ips"

readiness_target="$(jq -r '.[0].ssh_target' <<< "$nodes")"
ensure_readiness_account "$readiness_target"

echo "Galera peer addresses are up to date. MariaDB is set to start at boot."
