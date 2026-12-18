#!/usr/bin/env bash
set -euo pipefail
if [[ -z ${BASH_SOURCE[0]:-} ]]; then
  echo "管道安装请使用 DEPLOY.md 中的 bootstrap.sh。install.sh 需要完整仓库。" >&2
  exit 1
fi
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

requested=''
if [[ $# == 2 && $1 == --user && -n $2 ]]; then
  requested=$2
  shift 2
fi
[[ $# == 0 || ( $# == 1 && $1 == --prepare ) ]] || fail "请运行 bash install.sh [--user 普通账号 | --prepare]。"
if [[ $# == 0 ]]; then
  (( EUID == 0 )) || fail "首次部署请在 root 终端执行 cd $base && bash install.sh。"
else
  (( EUID != 0 )) && [[ $PWD != "$base" ]] || fail "本地测试请用普通账号在测试目录运行 bash install.sh --prepare。"
fi
require_user
for name in "${old_projects[@]}"; do
  [[ $PWD != "$parent/$name" ]] || fail "请勿在旧目录安装，请按 DEPLOY.md 迁移到 $base。"
done
lock_project
if [[ $# == 0 ]]; then
  require_project
  require_caddy
  ensure_dependencies
fi
if [[ $PWD == "$base" ]]; then check_target new; fi
for cmd in aria2c rclone curl jq openssl; do
  command -v "$cmd" >/dev/null || fail "请先安装 $cmd。"
done
check_data_paths
[[ ! -e $config/aria2.conf && ! -e $config/native.conf && ! -e $config/aria2.session ]] ||
  fail "已有 Aria2 状态，请用 upgrade.sh，避免重新初始化。"
if [[ ! -e .env && ! -L .env ]]; then install -m 600 .env.example .env; fi
[[ -f .env && -O .env && ! -L .env ]] || fail "请检查项目 .env 文件。"
chmod 600 .env
if [[ $# == 0 ]]; then
  run_user=$(setting RUN_USER)
  [[ -z $requested || -z $run_user || $requested == "$run_user" ]] || fail "已有运行账号，切换须先停机迁移。"
  if [[ -z $run_user ]]; then
    run_user=$requested
    if [[ -z $run_user ]]; then
      IFS= read -r -p "请输入下载和上传使用的普通账号：" run_user </dev/tty 2>/dev/tty ||
      fail "无法读取终端，请在 .env 填写 RUN_USER。"
    fi
    validate_account
    sed -i '/^RUN_USER=/d' .env
    printf '\nRUN_USER=%s\n' "$run_user" >>.env
  fi
fi
read_account "$@"
if [[ $# == 0 ]]; then
  read_webui
  # 首次安装没有要回退的站点，先保存哈希，授权或构建中断可直接续装。
  if (( save_webui )); then
    tmp=$(mktemp .env.tmp.XXXXXXXX)
    trap 'rm -f -- "$tmp"' EXIT
    write_webui_env >"$tmp"
    mv -T "$tmp" .env
    trap - EXIT
    save_webui=0
  fi
fi

# 只填首次安装的空值。密钥不经过命令行参数或终端。
if grep -qx 'ARIA2_RPC_SECRET=' .env; then
  [[ $(grep -c '^ARIA2_RPC_SECRET=' .env) == 1 ]] || fail "请检查重复的 ARIA2_RPC_SECRET。"
  tmp=$(mktemp .env.tmp.XXXXXXXX)
  trap 'if [[ -e $tmp ]]; then rm -- "$tmp"; fi' EXIT
  sed '/^ARIA2_RPC_SECRET=$/d' .env >"$tmp"
  printf '\nARIA2_RPC_SECRET=' >>"$tmp"
  openssl rand -hex 32 >>"$tmp"
  mv -T "$tmp" .env
fi
read_settings
mkdir -p data
[[ -O data ]] || fail "请检查 data 的属主。"
chmod 700 data
for path in "$config" data/downloads; do
  if [[ ! -e $path ]]; then
    mkdir -m 700 "$path"
    if [[ $run_user != "$(id -un)" ]]; then chown "$run_user:" "$path"; fi
  fi
done
check_storage
remote_as_user prepare "$rclone_mode"
if [[ $# == 0 ]]; then
  trap 'echo "部署未完成。请保留数据，排除上述错误后执行 cd $base && bash upgrade.sh。" >&2' EXIT
  start_project
  trap - EXIT
fi
