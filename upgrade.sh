#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 || ( $# == 1 && ( $1 == --site-only || $1 == --reset-password ) ) ]] ||
  fail "请运行 bash upgrade.sh [--site-only | --reset-password]。"
require_project
lock_project
require_caddy
check_compose
read_webui "${1:-}"
if [[ $# == 0 ]]; then
  [[ -d data/downloads && -s $config/rclone.conf && -s $config/script.conf ]] ||
    fail "数据不完整，请先按 DEPLOY.md 安装、迁移或恢复。"
  read_remote
  project_rclone listremotes 2>/dev/null | grep -Fx -- "$remote:" >/dev/null ||
    fail "请检查 script.conf 所选的 remote 和项目 rclone.conf。"
fi
start_project "${1:-}"
