#!/usr/bin/env bash
set -euo pipefail
if [[ -z ${BASH_SOURCE[0]:-} ]]; then
  echo "请先克隆仓库，再按 DEPLOY.md 运行 bash install.sh。" >&2
  exit 1
fi
cd -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 || ( $# == 1 && $1 == --prepare ) ]] || fail "请运行 bash install.sh [--prepare]。"
if [[ $PWD == "$base" && -e $legacy ]]; then
  fail "发现旧目录。请按 DEPLOY.md 迁移，已有新目录数据时用 upgrade.sh。"
fi
lock_project
[[ ! -e $config/aria2.conf && ! -e $config/aria2.session ]] ||
  fail "已有 Aria2 状态，请用 upgrade.sh，避免重新初始化。"
if [[ $# == 0 ]]; then
  require_project
  require_caddy
fi
if [[ ! -e .env && ! -L .env ]]; then install -m 600 .env.example .env; fi
[[ -f .env && ! -L .env ]] || fail "请检查项目 .env 文件。"
chmod 600 .env
if [[ $# == 0 ]]; then read_webui "$@"; fi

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
check_compose
mkdir -p "$config" data/downloads
chmod 700 data "$config" data/downloads

# 仅初始化新项目。已有项目凭据优先，绝不以宿主机副本覆盖。
if [[ ! -e $config/rclone.conf ]]; then
  host_config=${RCLONE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rclone/rclone.conf}
  if command -v rclone >/dev/null; then
    host_config=$(rclone config file 2>/dev/null | tail -n 1)
  fi
  if [[ -s $host_config ]]; then
    install -m 600 "$host_config" "$config/rclone.conf"
  else
    echo "请在私密终端中配置 OneDrive，完成后退出 rclone 配置菜单。"
    project_rclone config </dev/tty
  fi
fi
[[ -s $config/rclone.conf ]] || fail "未找到有效的 rclone.conf。"
chmod 600 "$config/rclone.conf"

remotes=$(project_rclone listremotes 2>/dev/null) || fail "无法启动 rclone 或读取项目配置。"
[[ -n $remotes ]] || fail "请在项目 rclone.conf 中配置 remote。"
if [[ -f $config/script.conf ]]; then
  read_remote
elif grep -Fxq 'o:' <<<"$remotes"; then
  remote=o
elif [[ $remotes != *$'\n'* ]]; then
  remote=${remotes%:}
else
  printf '可用的 remote：\n%s\n' "$remotes"
  read -r -p "请输入 remote 名称，不带冒号：" remote </dev/tty
fi
grep -Fxq -- "$remote:" <<<"$remotes" || fail "所选 remote 不在项目 rclone.conf 中。"
project_rclone lsd -- "$remote:" >/dev/null 2>&1 || fail "无法访问所选 remote，请检查授权。"
if [[ ! -e $config/script.conf ]]; then
  project_rclone mkdir -- "$remote:RemoteDownloads" >/dev/null 2>&1 || fail "创建远端目录失败。"
  cat >"$config/script.conf" <<EOF
drive-name=$remote
drive-dir=/RemoteDownloads
delete-empty-dir=true
delete-dot-aria2=true
delete-dot-torrent=true
EOF
fi
if [[ ! -e $config/rclone.env ]]; then
  cat >"$config/rclone.env" <<'EOF'
RCLONE_CONFIG=/config/rclone.conf
RCLONE_TRANSFERS=2
RCLONE_RETRIES=3
RCLONE_RETRIES_SLEEP=10s
EOF
fi
chmod 600 "$config/script.conf" "$config/rclone.env"
if [[ $# == 0 ]]; then start_project "$@"; fi
