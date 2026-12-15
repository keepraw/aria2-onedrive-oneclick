#!/usr/bin/env bash
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 ]] || fail "下线不会删除数据，请运行 bash uninstall.sh，不带参数。"
require_project
lock_project
check_target down
require_caddy
check_compose
update_site remove
docker compose down
echo "已下线。$base 下的 .env 和 data/ 均已保留。"
