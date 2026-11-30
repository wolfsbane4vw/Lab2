#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if (( $# != 0 )); then
  echo "Usage: bash scripts/teardown.sh" >&2
  exit 1
fi

if ! public_ip="$(curl -4fsS --max-time 10 https://checkip.amazonaws.com)" ||
   [[ -z "$public_ip" ]]; then
  echo "Could not detect your public IPv4 address." >&2
  exit 1
fi

terraform -chdir="$project_dir/terraform" init -input=false

exec terraform -chdir="$project_dir/terraform" destroy -var "ssh_cidr=$public_ip/32"
