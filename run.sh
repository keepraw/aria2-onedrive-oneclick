#!/usr/bin/env bash
# 本地前台和 systemd 共用同一个入口。
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh
if [[ ${1:-} == --webui && $# == 1 ]]; then
  require_user
  check_data_paths
  [[ $PWD != "$base" ]] || fail "公网部署由 Caddy 管理网页。"
  mkdir -p data
  dir=$(mktemp -d data/.preview.XXXXXXXX)
  trap 'rm -r -- "$dir"' EXIT
  fetch_ariang "$dir/public"
  caddy file-server --listen 127.0.0.1:8140 --root "$dir/public"
  exit
fi
[[ $# == 0 ]] || fail "请运行 bash run.sh [--webui]。"
read_runtime
[[ -s $rclone_file && -s $config/script.conf && -x ./upload.sh ]] ||
  fail "请检查远端授权、script.conf 和 upload.sh 执行权限。本地测试请先运行 bash install.sh --prepare。"
exec 8<"$config"
flock -n 8 || fail "当前数据目录已有下载服务在运行。"
touch "$config/aria2.session"
chmod 600 "$config/aria2.session"
export TZ="$timezone"
if [[ $rclone_mode == project ]]; then export HOME="$PWD/data/config"; fi
# aria2c 需要普通配置文件。密钥不进入命令行、环境或日志。
tmp=$(mktemp "$config/.native.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
cat >"$tmp" <<CONFIG
dir=$PWD/data/downloads
input-file=$PWD/$config/aria2.session
save-session=$PWD/$config/aria2.session
save-session-interval=30
continue=true
auto-file-renaming=true
allow-overwrite=false
disk-cache=64M
enable-rpc=true
rpc-listen-all=false
rpc-listen-port=8141
rpc-allow-origin-all=false
rpc-secret=$secret
disable-ipv6=true
listen-port=6888
dht-listen-port=6888
enable-dht=$bt
enable-dht6=false
dht-file-path=$PWD/$config/dht.dat
seed-time=0
on-download-complete=$PWD/upload.sh
download-result=hide
console-log-level=warn
summary-interval=0
CONFIG
mv -T "$tmp" "$config/native.conf"
exec aria2c --conf-path="$PWD/$config/native.conf"
