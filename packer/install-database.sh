#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
snapshot="20260501T000000Z"
mariadb_version="1:10.11.14-0ubuntu0.24.04.1"
galera_version="26.4.16-2build4"

timeout 300 cloud-init status --wait

apt-get update --snapshot "$snapshot"
apt-get -o DPkg::Lock::Timeout=600 install -y --snapshot "$snapshot" \
  "mariadb-server=$mariadb_version" \
  "mariadb-backup=$mariadb_version" \
  "galera-4=$galera_version" \
  rsync python3

systemctl disable --now mariadb

dpkg-query -W -f='${Package} ${Version}\n' \
  mariadb-server mariadb-backup galera-4
