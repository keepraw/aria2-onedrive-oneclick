#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 || ( $# == 1 && ( $1 == --site-only || $1 == --reset-password ) ) ]] ||
  fail "请运行 bash upgrade.sh [--site-only | --reset-password]。"
require_project
lock_project
require_caddy
check_data_paths
[[ -d data/downloads && -s $config/script.conf && ! -e $config/aria2.conf ]] ||
  fail "数据不完整或为旧版配置，请先按 DEPLOY.md 安装、迁移或恢复。"
read_settings
check_managed
read_account "$@"
ensure_dependencies
chmod 600 .env
read_webui "${1:-}"
check_storage
remote_as_user check "$rclone_mode"
start_project "${1:-}"
