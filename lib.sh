#!/usr/bin/env bash
# 供同目录下的管理脚本使用。
umask 077
unset ARIA2_RPC_SECRET DOMAIN TZ COMPOSE_FILE COMPOSE_PROJECT_NAME
base=/opt/aria2-onedrive-oneclick
# Used by install.sh and migrate.sh, which source this file.
# shellcheck disable=SC2034
legacy=/opt/aria2-onedrive
caddy_dir=/etc/caddy
config=data/config

fail() {
  echo "$*" >&2
  exit 1
}

require_project() {
  [[ $EUID == 0 && $PWD == "$base" ]] || fail "请在 $base 的仓库中以 root 运行。"
  docker compose version >/dev/null || fail "请先按 keepraw/ops 初始化 Docker 和 Compose。"
}

require_caddy() {
  local main=$caddy_dir/Caddyfile
  if ! command -v caddy >/dev/null || ! command -v systemctl >/dev/null ||
    [[ ! -d $caddy_dir/sites || ! -f $main ]]; then
    fail "请先按 keepraw/ops 初始化宿主机 Caddy。"
  fi
  [[ $(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$main") == 'import sites/*.caddy' ]] ||
    fail "请核对 $main，只应包含 import sites/*.caddy。"
}

read_domain() {
  local LC_ALL=C
  local label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
  [[ $(grep -c '^DOMAIN=' .env) == 1 ]] || fail ".env 需要且只能有一行 DOMAIN=。"
  domain=$(sed -n 's/^DOMAIN=//p' .env)
  [[ ${#domain} -le 253 && $domain =~ ^($label\.)+[a-zA-Z]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] ||
    fail "请在 .env 中填写一行 DOMAIN=完整域名，不加引号、协议、端口或路径。"
}

check_compose() {
  [[ -f .env && ! -L .env ]] || fail "缺少项目 .env 文件。"
  chmod 600 .env
  docker compose config --quiet 2>/dev/null || fail "请检查 .env、ARIA2_RPC_SECRET 和 Compose 配置。"
}

project_rclone() {
  local -a flags=()
  if [[ $1 == config ]]; then flags=(-it); fi
  docker run --rm "${flags[@]}" --user "$(id -u):$(id -g)" \
    -e RCLONE_CONFIG=/config/rclone.conf -v "$PWD/$config:/config" \
    rclone/rclone@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134 "$@"
}

read_remote() {
  remote=$(sed -n 's/^drive-name=//p' "$config/script.conf")
  [[ -n $remote && $remote != *$'\n'* && $remote != *:* ]] ||
    fail "请检查 script.conf 中的 drive-name。"
}

# 临时文件不匹配 sites/*.caddy。更新失败时恢复原文件，首次安装则撤掉新文件。
update_site() (
  local site=$caddy_dir/sites/aria2-onedrive-oneclick.caddy main=$caddy_dir/Caddyfile
  local tmp changed=0 reloading=0
  [[ ! -L $site && ( ! -e $site || -f $site ) ]] || fail "站点路径异常，已停止。"
  if [[ $1 == remove && ! -e $site ]]; then return; fi
  tmp=$(mktemp -d "$caddy_dir/sites/.aria2.XXXXXXXX")
  # Invoked by the EXIT trap below.
  # shellcheck disable=SC2317
  finish_site() {
    if (( changed )); then
      if [[ -f $tmp/previous ]] && ! mv -T "$tmp/previous" "$site"; then
        echo "无法恢复原站点文件，副本保留在 $tmp/previous。" >&2
        return 1
      fi
      if [[ $had_site == 0 && -e $site ]] && ! rm -- "$site"; then
        echo "无法撤掉新站点，请检查 $site。" >&2
        return 1
      fi
      echo "已撤销站点文件变更。" >&2
      if (( reloading )); then
        if ! caddy validate --config "$main" || ! systemctl reload caddy; then
          echo "原配置未能重新加载，请检查宿主机 Caddy。" >&2
        fi
      fi
    fi
    rm -r -- "$tmp"
  }
  local had_site=0
  trap finish_site EXIT
  if [[ -f $site ]]; then
    cp -p "$site" "$tmp/previous"
    had_site=1
  fi
  if [[ $1 == remove ]]; then
    changed=1
    rm -- "$site"
  else
    cat >"$tmp/new" <<EOF
$domain {
	encode zstd gzip
	handle /jsonrpc {
		reverse_proxy 127.0.0.1:8141
	}
	handle {
		reverse_proxy 127.0.0.1:8140
	}
}
EOF
    chmod 644 "$tmp/new"
    changed=1
    mv -T "$tmp/new" "$site"
  fi
  caddy validate --config "$main"
  reloading=1
  systemctl reload caddy
  changed=0
)
