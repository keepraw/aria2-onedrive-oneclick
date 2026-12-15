#!/usr/bin/env bash
# 独立的首次安装入口。整段读完才调用 main，子命令不能从管道读取脚本。
set +x +a
set -euo pipefail

parent=/opt
etc=/etc
project=keepraw-download
base=$parent/$project
old_projects=(aria2-onedrive aria2-onedrive-oneclick)
caddy_dir=$etc/caddy
repo=https://github.com/keepraw/keepraw-download.git
ops_commit=7c03128049afa53bcfafb4f114d33aad4ef769f8
ops_sha256=eaeb8ec80de0083bda931606c8af8a53d4b37e4f9e616cd8942f7ed8e60b19b6

fail() {
  echo "$*" >&2
  exit 1
}

check_paths() {
  local name path site=$caddy_dir/sites/$project.caddy
  if [[ -e $base || -L $base ]]; then
    fail "$base 已存在，不覆盖。已部署或已迁移请按 DEPLOY.md 运行 bash upgrade.sh。首次安装中断或尚未迁移请先核对目录，见 DEPLOY.md。"
  fi
  for name in "${old_projects[@]}"; do
    for path in "$parent/$name" "$caddy_dir/sites/$name.caddy"; do
      [[ ! -e $path && ! -L $path ]] ||
        fail "发现 $path。请按 DEPLOY.md「从旧目录迁移」核对部署、停机备份并运行 bash migrate.sh。"
    done
  done
  [[ ! -e $site && ! -L $site ]] || fail "$site 已存在，请按 DEPLOY.md 检查原部署或恢复备份。"
}

check_host() {
  [[ $EUID == 0 ]] || fail "请在 root 的私密交互终端中运行。"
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

check_docker() {
  local endpoint containers ports name label
  endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
  [[ $endpoint == unix:///var/run/docker.sock || $endpoint == unix:///run/docker.sock ]] ||
    fail "请使用本机 Docker 默认套接字。"
  [[ $(docker compose version --short) =~ ^v?([2-9]|[1-9][0-9]+)\. ]] ||
    fail "请先为已有的 Docker 安装 Compose v2 或更新的插件。"
  # 分别按项目名和工作目录查询，任一匹配（含已停止的容器）都不能首次安装。
  for name in "${old_projects[@]}" "$project"; do
    for label in "project=$name" "project.working_dir=$parent/$name"; do
      containers=$(docker ps -aq --filter "label=com.docker.compose.$label") ||
        fail "无法访问本机 Docker，请检查服务。"
      [[ -z $containers ]] || fail "发现 $name 相关容器（含已停止）。请按 DEPLOY.md 核对旧部署或迁移。"
    done
  done
  # 禁用 userland-proxy 时，已发布的端口可能不出现在 ss 中。
  ports=$(docker ps --format '{{.Ports}}')
  [[ ! $ports =~ :(80|443|8140|8141)'->' ]] || fail "Docker 已发布项目所需端口，请先排查冲突。"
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

check_fresh_host() {
  # ops 会写入软件源、启动服务，并接管新装 Caddy 的默认配置。
  local path
  for path in "$caddy_dir" "$etc"/apt/sources.list.d/caddy-stable.list /usr/share/keyrings/caddy-stable-archive-keyring.gpg; do
    [[ ! -e $path && ! -L $path ]] || fail "发现已有 Caddy 配置，请先手动完成 ops 初始化。"
  done
  if command -v caddy >/dev/null; then fail "检测到已有 Caddy，请先核对主机配置。"; fi
  if ! command -v docker >/dev/null; then
    for path in /var/lib/docker "$etc"/{docker,apt/keyrings/docker.asc,apt/sources.list.d/docker.{list,sources}}; do
      [[ ! -e $path && ! -L $path ]] || fail "发现已有 Docker 配置，请先手动完成 ops 初始化。"
    done
  fi
}

initialize_host() {
  curl -fsSL "https://raw.githubusercontent.com/keepraw/ops/$ops_commit/host/bootstrap.sh" -o "$stage/ops.sh"
  printf '%s  %s\n' "$ops_sha256" "$stage/ops.sh" | sha256sum --check --status ||
    fail "ops 初始化脚本校验失败，未执行。"
  check_paths
  check_fresh_host
  check_ports
  printf '%s\n' 'APT::Get::Remove "false";' 'APT::Get::Upgrade "false";' >"$stage/apt.conf"
  APT_CONFIG=$stage/apt.conf bash "$stage/ops.sh"
}

main() {
  [[ $# == 0 ]] || fail "首次安装无需参数，请按 README.md 运行。"
  umask 022
  check_host
  [[ -z ${DOCKER_HOST:-} && -z ${DOCKER_CONTEXT:-} ]] || fail "请先取消 DOCKER_HOST 和 DOCKER_CONTEXT，使用本机 Docker。"
  mkdir -p "$parent"
  exec 8<"$parent"
  flock -n 8 || fail "已有安装任务正在运行。"
  check_paths
  local init=0 pkg
  local -a missing=()
  if [[ -e $caddy_dir || -L $caddy_dir ]] || command -v caddy >/dev/null; then
    check_caddy
    command -v docker >/dev/null || fail "已有宿主机 Caddy，请先按 DEPLOY.md 配好本机 Docker 和 Compose。"
  else
    check_fresh_host
    init=1
  fi
  if command -v docker >/dev/null; then check_docker; fi
  if ! command -v ss >/dev/null; then install_packages iproute2; fi
  check_ports
  for pkg in git jq openssl; do
    if ! command -v "$pkg" >/dev/null; then missing+=("$pkg"); fi
  done
  if (( ${#missing[@]} )); then install_packages ca-certificates "${missing[@]}"; fi

  stage=$(mktemp -d "$parent/.keepraw-download-install.XXXXXXXX")
  trap 'rm -r -- "$stage"' EXIT
  GIT_TERMINAL_PROMPT=0 git clone --branch main --single-branch "$repo" "$stage/project"
  if (( init )); then initialize_host; fi
  check_caddy
  check_docker
  check_ports
  runuser -u caddy -- test -x "$parent" || fail "请先允许 caddy 用户穿过 $parent。"
  check_paths
  mv -nT "$stage/project" "$base"
  [[ ! -e $stage/project ]] || fail "目标目录已出现，未覆盖。"
  cd -- "$base"
  bash ./install.sh </dev/tty
}

main "$@" </dev/null
