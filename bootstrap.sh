#!/usr/bin/env bash
# 独立的首次安装入口。整段读完才调用 main，子命令不能从管道读取脚本。
set +x +a
set -euo pipefail

parent=/opt
etc=/etc
project=keepraw-download
base=$parent/$project
old_projects=(aria2-onedrive aria2-onedrive-oneclick keepraw-download-docker)
caddy_dir=$etc/caddy
repo=https://github.com/keepraw/keepraw-download.git

fail() {
  echo "$*" >&2
  exit 1
}

check_paths() {
  local name path site=$caddy_dir/sites/$project.caddy
  if [[ -e $base || -L $base ]]; then
    if [[ -d $base && ! -L $base && -O $base && -d $base/.git && -f $base/install.sh && -f $base/.env &&
          ( ! -e $base/data || -d $base/data/config ) && ! -e $base/data/config/aria2.conf && ! -e $base/data/config/native.conf &&
          ! -e $base/data/config/aria2.session && ! -e $base/data/config/script.conf && ! -e $site && ! -e $etc/systemd/system/$project.service ]]; then
      fail "若上次在设置账号、域名、密码或远端时中断，请在原目录更新脚本并继续首次安装，无需删除目录：
cd $base && git pull --ff-only && bash install.sh"
    fi
    fail "$base 已存在，不覆盖。请按 DEPLOY.md 核对安装状态。已部署的原生版可在备份后执行：
cd $base && bash upgrade.sh"
  fi
  for name in "${old_projects[@]}"; do
    for path in "$parent/$name" "$caddy_dir/sites/$name.caddy"; do
      [[ ! -e $path && ! -L $path ]] ||
        fail "发现 $path。请按 DEPLOY.md「从 Docker 版迁移」核对部署、停机备份并运行 bash migrate.sh。"
    done
  done
  [[ ! -e $site && ! -L $site ]] || fail "$site 已存在，请按 DEPLOY.md 检查原部署或恢复备份。"
}

check_host() {
  (( EUID == 0 )) || fail "请先用 su - 切换到 root，或在 root 的交互终端中运行安装命令。"
  check_paths
  ( : </dev/tty >/dev/tty ) 2>/dev/null || fail "需要可交互的控制终端，SSH 请分配 TTY。"
  [[ -r $etc/os-release && -d /run/systemd/system ]] || fail "需要由 systemd 管理的 Debian 或 Ubuntu 主机。"
  # shellcheck source=/dev/null
  source "$etc/os-release"
  case "${ID:-}:${VERSION_ID:-}:${VERSION_CODENAME:-}" in
    debian:12:bookworm|debian:13:trixie|ubuntu:22.04:jammy|ubuntu:24.04:noble|ubuntu:26.04:resolute) ;;
    *) fail "一键安装支持 Debian 12/13 和 Ubuntu 22.04/24.04/26.04 LTS。" ;;
  esac
  local cmd
  for cmd in apt-get dpkg systemctl curl sha256sum flock runuser; do
    command -v "$cmd" >/dev/null || fail "宿主机缺少 $cmd，请先补齐基础工具。"
  done
  case $(dpkg --print-architecture) in
    amd64|arm64) ;;
    *) fail "只支持 amd64 和 arm64。" ;;
  esac
}

check_caddy() {
  local main=$caddy_dir/Caddyfile
  if [[ ! -d $caddy_dir/sites || ! -f $main || -L $caddy_dir || -L $caddy_dir/sites || -L $main ]] ||
    [[ $(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$main") != 'import sites/*.caddy' ]]; then
    fail "已有 Caddy 配置不符合 keepraw/ops 规范，请先核对 $main 和 sites/。不会改写已有配置。"
  fi
  if [[ ! $(caddy version) =~ ^v?2\. ]] || ! systemctl is-active --quiet caddy; then
    fail "请确认宿主机 Caddy 2 已由 systemd 启动。"
  fi
}

check_ports() {
  local listeners line pid=''
  listeners=$(ss -H -ltn '( sport = :8140 or sport = :8141 )')
  [[ -z $listeners ]] || fail "8140 或 8141 已被占用，请先排查。"
  if [[ -f $caddy_dir/Caddyfile ]]; then
    pid=$(systemctl show -p MainPID --value caddy)
    [[ $pid =~ ^[1-9][0-9]*$ ]] || fail "无法确认宿主机 Caddy 进程。"
  fi
  listeners=$(ss -H -ltnp '( sport = :80 or sport = :443 )')
  listeners+=$'\n'$(ss -H -lunp 'sport = :443')
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    [[ -n $pid && $line == *"\"caddy\",pid=$pid,"* && $line != *pid=*pid=* ]] ||
      fail "80 或 443 已被其他服务占用，请先协调入口。不会停止服务或更换端口。"
  done <<<"$listeners"
}

install_packages() {
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove --no-upgrade "$@"
}

# 只在本次新装且仍为发行版默认欢迎页时初始化。已有主机先走 check_caddy。
initialize_caddy() {
  local main=$caddy_dir/Caddyfile current
  [[ ! -L $caddy_dir && -f $main && ! -L $main && ! -e $caddy_dir/sites && ! -L $caddy_dir/sites ]] ||
    fail "请先按 keepraw/ops 核对 Caddy。"
  current=$(sed '/^[[:space:]]*#/d' "$main" | tr -d '[:space:]')
  [[ $current == ':80{root*/usr/share/caddyfile_server}' ]] ||
    fail "Caddy 配置不是默认欢迎页，不会改写。"
  mkdir -m 755 "$caddy_dir/sites"
  cp -p -- "$main" "$main.before-keepraw-download"
  printf 'import sites/*.caddy\n' | install -m 644 /dev/stdin "$main"
  caddy validate --config "$main"
  systemctl enable --now caddy
  systemctl reload caddy
}

main() {
  [[ $# == 0 ]] || fail "首次安装无需参数，请按 README.md 运行。"
  umask 022
  check_host
  if [[ ! -d $parent ]]; then mkdir -m 755 "$parent"; fi
  exec 8<"$parent"
  flock -n 8 || fail "已有安装任务正在运行。"
  check_paths
  local init=0 cmd
  local -a missing=()
  if [[ -e $caddy_dir || -L $caddy_dir ]] || command -v caddy >/dev/null; then
    check_caddy
  else
    init=1
  fi
  command -v ss >/dev/null || install_packages iproute2
  check_ports
  for cmd in git jq openssl unzip rclone; do
    if ! command -v "$cmd" >/dev/null; then missing+=("$cmd"); fi
  done
  command -v aria2c >/dev/null || missing+=(aria2)
  command -v setfacl >/dev/null || missing+=(acl)
  if (( ${#missing[@]} )) || [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    install_packages ca-certificates "${missing[@]}"
  fi

  stage=$(mktemp -d)
  trap 'rm -r -- "$stage"' EXIT
  GIT_TERMINAL_PROMPT=0 git clone --branch main --single-branch "$repo" "$stage/project"
  check_paths
  if (( init )); then
    [[ ! -e $caddy_dir && ! -L $caddy_dir ]] || fail "Caddy 配置已出现，请重新核对。"
    check_ports
    install_packages caddy
    initialize_caddy
  fi
  check_caddy
  check_ports
  check_paths
  runuser -u caddy -- test -x "$parent" || fail "请先允许 caddy 用户穿过 $parent。"
  # mkdir 在目标已存在时失败，绝不递归修改现有目录的属主。
  mkdir -m 755 -- "$base"
  cp -a "$stage/project/." "$base/"
  cd -- "$base"
  echo "已准备 $base。首次配置中断可在该目录运行 bash install.sh，已有下载状态请运行 bash upgrade.sh。"
  bash ./install.sh </dev/tty
}

main "$@" </dev/null
