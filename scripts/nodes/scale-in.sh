#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/../lib/nodes.sh"

recovery_stage=""

load_script_settings "${1:-}"

require_alarm_ok() {
  local state

  if ! state="$(aws cloudwatch describe-alarms \
    "${aws_options[@]}" \
    --alarm-names "$alarm_name" \
    --query 'MetricAlarms[0].StateValue' \
    --output text)"; then
    echo "Could not read the CloudWatch alarm. Scale-in cancelled." >&2
    return 1
  fi

  if [[ "$state" != "OK" ]]; then
    echo "CloudWatch alarm state is ${state:-unknown}. Scale-in requires OK." >&2
    return 1
  fi
}

restore_candidate() {
  local start_mariadb="$1"

  if [[ "$start_mariadb" == "true" ]]; then
    if ! ssh_node "$candidate_ip" \
      sudo -n timeout 180 systemctl start mariadb; then
      echo "Could not start MariaDB on $candidate_id." >&2
      return 1
    fi
  fi

  if ! aws elbv2 register-targets \
    "${aws_options[@]}" \
    --target-group-arn "$target_group_arn" \
    --targets "Id=$candidate_id,Port=3306"; then
    echo "Could not put $candidate_id back in the load balancer." >&2
    return 1
  fi

  echo "Put $candidate_id back in the load balancer."
}

restore_on_exit() {
  local status="$1"

  if (( status != 0 )); then
    case "$recovery_stage" in
      draining) restore_candidate false || true ;;
      stopping) restore_candidate true || true ;;
    esac
  fi
}

trap 'restore_on_exit "$?"' EXIT

drain_candidate() {
  local health

  health="$(
    aws elbv2 describe-target-health \
      "${aws_options[@]}" \
      --target-group-arn "$target_group_arn" \
      --output json
  )"

  # Require all current ASG members to be healthy NLB targets.
  if ! jq -e --argjson group "$group" '
    .TargetHealthDescriptions |
    (map(.Target.Id) | sort) ==
      ($group.AutoScalingGroups[0].Instances |
       map(.InstanceId) | sort)
    and all(.[]; .TargetHealth.State == "healthy"
                 and .Target.Port == 3306)
  ' <<< "$health" > /dev/null; then
    echo "NLB targets do not match the healthy ASG members." >&2
    return 1
  fi

  require_alarm_ok || return 1
  echo "Draining NLB connections from $candidate_id..."

  recovery_stage=draining
  aws elbv2 deregister-targets \
    "${aws_options[@]}" \
    --target-group-arn "$target_group_arn" \
    --targets "Id=$candidate_id,Port=3306"

  if ! aws elbv2 wait target-deregistered \
    "${aws_options[@]}" \
    --target-group-arn "$target_group_arn" \
    --targets "Id=$candidate_id,Port=3306"; then
    echo "Could not confirm draining completed. Stopping." >&2
    echo "The target may remain deregistered; inspect before continuing." >&2
    return 1
  fi

  echo "NLB draining completed for $candidate_id."
}

stop_candidate() {
  local nodes
  local attempt
  local remaining_size=$((current_size - 1))

  nodes="$(discover_nodes "$asg_name")"

  candidate_ip="$(
    jq -er --arg id "$candidate_id" '
      .[] | select(.instance_id == $id) | .ssh_target
    ' <<< "$nodes"
  )"

  # Recheck all members after draining, before stopping the database.
  bash "$project_dir/scripts/nodes/check-nodes.sh" \
    cluster "$current_size" "$asg_name"

    require_alarm_ok || return 1

  echo "Stopping MariaDB on $candidate_id..."

  recovery_stage=stopping

  ssh_node "$candidate_ip" \
    sudo -n timeout 180 systemctl stop mariadb

  # Membership changes can take a little time to propagate.
  for attempt in {1..15}; do
    if bash "$project_dir/scripts/nodes/check-nodes.sh" \
      cluster "$remaining_size" "$asg_name" "$candidate_id"; then
      echo "Remaining $remaining_size members are healthy."
      return 0
    fi

    sleep 2
  done

  echo "Survivor verification failed. No instance will be terminated." >&2
  echo "The candidate's database is stopped; inspect before continuing." >&2
  return 1
}

terminate_candidate() {
  local latest_group
  local remaining_size=$((current_size - 1))

  # Refuse termination if ASG membership changed during draining.
  latest_group="$(
    aws autoscaling describe-auto-scaling-groups \
      "${aws_options[@]}" \
      --auto-scaling-group-names "$asg_name" \
      --output json
  )"

  if ! jq -e --argjson original "$group" \
    --argjson size "$current_size" '
      .AutoScalingGroups[0] as $latest |
      $latest.DesiredCapacity == $size and
      ($latest.Instances | map(.InstanceId) | sort) ==
        ($original.AutoScalingGroups[0].Instances |
         map(.InstanceId) | sort) and
      all($latest.Instances[];
          .LifecycleState == "InService"
          and .HealthStatus == "Healthy")
    ' <<< "$latest_group" > /dev/null; then
    echo "ASG changed during scale-in. Refusing termination." >&2
    echo "The candidate's database is stopped; inspect before continuing." >&2
    return 1
  fi

  require_alarm_ok || return 1

  echo "Terminating $candidate_id and reducing capacity to $remaining_size..."

  recovery_stage=""

  aws autoscaling terminate-instance-in-auto-scaling-group \
    "${aws_options[@]}" \
    --instance-id "$candidate_id" \
    --should-decrement-desired-capacity \
    --output json

  aws ec2 wait instance-terminated \
    "${aws_options[@]}" \
    --instance-ids "$candidate_id"

  local survivors verified_nodes peer_ips survivor_ips
  survivors="$(discover_nodes "$asg_name")"

  bash "$project_dir/scripts/nodes/check-nodes.sh" \
    cluster "$remaining_size" "$asg_name"

  if ! verified_nodes="$(discover_nodes "$asg_name")" ||
     [[ "$verified_nodes" != "$survivors" ]]; then
    echo "Membership changed after removal. Skipping peer updates." >&2
    return 1
  fi

  peer_ips="$(jq -r 'map(.private_ip) | join(",")' <<< "$survivors")"
  survivor_ips="$(jq -r '.[].ssh_target' <<< "$survivors")"

  while IFS= read -r ip; do
    refresh_node_peers "$ip" "$peer_ips"
  done <<< "$survivor_ips"

  echo "Scale-in completed: $remaining_size healthy members remain with refreshed peer lists."
}

group="$(
  aws autoscaling describe-auto-scaling-groups \
    "${aws_options[@]}" \
    --auto-scaling-group-names "$asg_name" \
    --output json
)"

current_size="$(
  jq -er '.AutoScalingGroups[0].DesiredCapacity //
          error("ASG not found")' <<< "$group"
)"

if (( current_size == 3 )); then
  echo "Already at three instances. Nothing to remove."
  exit 0
fi

if (( current_size < 3 )); then
  echo "Refusing scale-in below three instances." >&2
  exit 1
fi

# Do not scale in while instances are launching or terminating.
if ! jq -e --argjson size "$current_size" '
  .AutoScalingGroups[0].Instances |
  length == $size and
  all(.[]; .LifecycleState == "InService"
           and .HealthStatus == "Healthy")
' <<< "$group" > /dev/null; then
  echo "ASG membership is not stable and healthy. Try again later." >&2
  exit 1
fi

bash "$project_dir/scripts/nodes/check-nodes.sh" \
  cluster "$current_size" "$asg_name"

# Choose from the most populated AZ, preserving its remaining member.
candidate_id="$(
  jq -er '
    .AutoScalingGroups[0].Instances |
    group_by(.AvailabilityZone) |
    sort_by(length) |
    last |
    if length > 1 then
      sort_by(.InstanceId) | last | .InstanceId
    else
      error("No Availability Zone has a spare instance")
    end
  ' <<< "$group"
)"

echo "Cluster checks passed."
echo "Selected scale-in candidate: $candidate_id"

if ! jq -e --arg arn "$target_group_arn" \
  '.AutoScalingGroups[0].TargetGroupARNs == [$arn]' <<< "$group" > /dev/null; then
  echo "The group's load balancer target list differs from Terraform's settings." >&2
  exit 1
fi


drain_candidate
stop_candidate
terminate_candidate
