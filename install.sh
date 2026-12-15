#!/usr/bin/env bash
set -euo pipefail
if [[ -z ${BASH_SOURCE[0]:-} ]]; then
  echo "管道安装请使用 README.md 中的 bootstrap.sh。install.sh 需要完整仓库。" >&2
  exit 1
fi
cd -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 || ( $# == 1 && $1 == --prepare ) ]] || fail "请运行 bash install.sh [--prepare]。"
if [[ $PWD == "$base" && ( -e $legacy || -L $legacy ) ]]; then
  fail "发现旧目录。请按 DEPLOY.md 迁移，已有新目录数据时用 upgrade.sh。"
fi
lock_project
for path in data "$config" data/downloads "$config"/{rclone.conf,script.conf,rclone.env}; do
  [[ ! -L $path ]] || fail "请检查 $path，安装时不跟随软链接。"
done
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

# 只在缺少项目配置时复制一份。宿主机没有 rclone 时也能找到旧版配置。
host_rclone_config() {
  local file
  if [[ -n ${RCLONE_CONFIG:-} ]]; then
    printf '%s\n' "$RCLONE_CONFIG"
  elif command -v rclone >/dev/null; then
    rclone config file 2>/dev/null | tail -n 1
  else
    for file in "${XDG_CONFIG_HOME:-$HOME/.config}/rclone/rclone.conf" "$HOME/.config/rclone/rclone.conf" "$HOME/.rclone.conf"; do
      if [[ -f $file ]]; then printf '%s\n' "$file"; break; fi
    done
  fi
}

select_remote() {
  if [[ -e $config/script.conf ]]; then
    read_remote
    return
  fi
  if [[ -z $remotes ]]; then
    echo "请在私密终端用 n 新建 OneDrive remote，完成授权、保存后用 q 退出。"
    project_rclone config </dev/tty >/dev/tty 2>&1 || fail "配置失败，请在交互终端中完成 OneDrive 授权。"
    [[ -s $config/rclone.conf ]] || fail "未找到有效的 rclone.conf。"
    chmod 600 "$config/rclone.conf"
    list_remotes
    [[ -n $remotes ]] || fail "请在项目 rclone.conf 中配置 remote。"
  fi
  if [[ $remotes == *$'\n'* ]]; then
    printf '可用的 remote：\n%s\n' "$remotes" >/dev/tty || fail "有多个 remote，请在交互终端中指定一个。"
    IFS= read -r -p "请输入上传用的 remote 名称，不带冒号：" remote </dev/tty 2>/dev/tty ||
      fail "无法读取 remote 名称。"
    return
  fi
  remote=${remotes%:}
}

if [[ ! -e $config/rclone.conf ]]; then
  host_config=$(host_rclone_config) || fail "无法确定宿主机 rclone 配置路径。"
  if [[ -f $host_config && -s $host_config ]]; then
    echo "将宿主机 rclone 配置及其中所有远端凭据复制到项目，仅使用选定的远端。"
    install -m 600 "$host_config" "$config/rclone.conf"
  fi
fi
remotes=''
if [[ -e $config/rclone.conf ]]; then
  [[ -f $config/rclone.conf ]] || fail "请检查项目 rclone.conf。"
  chmod 600 "$config/rclone.conf"
  list_remotes
fi
select_remote
check_remote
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
