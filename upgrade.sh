#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 || ( $# == 1 && ( $1 == --site-only || $1 == --reset-password ) ) ]] ||
  fail "请运行 bash upgrade.sh [--site-only | --reset-password]。"
require_project
lock_project
check_old_projects upgrade
check_target upgrade
require_caddy
check_data_paths
check_compose
read_webui "${1:-}"
if [[ $# == 0 ]]; then
  [[ -d data/downloads && -s $config/rclone.conf && -s $config/script.conf ]] ||
    fail "数据不完整，请先按 DEPLOY.md 安装、迁移或恢复。"
  read_remote
  list_remotes
  check_remote
fi
start_project "${1:-}"
