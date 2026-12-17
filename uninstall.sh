#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 ]] || fail "下线不会删除数据，请运行 bash uninstall.sh，不带参数。"
require_project
lock_project
require_caddy
check_data_paths
check_managed
old=$(active_webui)
update_site remove "$old"
remove_service
if (( EUID == 0 )); then
  source ./mcp.sh
  remove_mcp
fi
echo "已下线。$base 下的 .env 和 data/ 均已保留。"
