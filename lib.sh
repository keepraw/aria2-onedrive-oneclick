#!/usr/bin/env bash
# 供同目录下的管理脚本使用。
set +x +a
umask 077
unset ARIA2_RPC_SECRET DOMAIN WEBUI_PASSWORD WEBUI_PASSWORD_HASH TZ COMPOSE_FILE COMPOSE_PROJECT_NAME
parent=/opt
project=keepraw-download
base=$parent/$project
old_projects=(aria2-onedrive aria2-onedrive-oneclick)
caddy_dir=/etc/caddy
site=$caddy_dir/sites/$project.caddy
caddy_group=caddy
config=data/config

fail() {
  echo "$*" >&2
  exit 1
}

lock_project() {
  exec 9<.
  flock -n 9 || fail "此目录已有管理脚本正在运行。"
}

require_project() {
  [[ $EUID == 0 && $(pwd -P) == "$base" ]] || fail "请在 $base 的仓库中以 root 运行。"
  local endpoint
  endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
  [[ -z ${DOCKER_HOST:-} && -z ${DOCKER_CONTEXT:-} &&
    ( $endpoint == unix:///var/run/docker.sock || $endpoint == unix:///run/docker.sock ) ]] ||
    fail "请取消 DOCKER_HOST 和 DOCKER_CONTEXT，使用本机 Docker 默认套接字。"
  docker compose version >/dev/null || fail "请先按 keepraw/ops 初始化 Docker 和 Compose。"
}

# 两个标签须分别检查。-p 或移动目录后，可能只有一个标签仍与原部署相符。
project_containers() {
  docker ps -aq --filter "label=com.docker.compose.$1" | sort
}

check_old_projects() {
  local name path label ids
  for name in "${old_projects[@]}"; do
    path=$parent/$name
    if [[ $1 == install && ( -e $path || -L $path ) ]]; then
      fail "发现 $path。请按 DEPLOY.md 迁移，已迁移请用 upgrade.sh。"
    fi
    path=$caddy_dir/sites/$name.caddy
    [[ ! -e $path && ! -L $path ]] ||
      fail "发现旧站点 $path。请按 DEPLOY.md 备份、移出导入范围、验证并重载 Caddy。"
    for label in "project=$name" "project.working_dir=$parent/$name"; do
      ids=$(project_containers "$label") || fail "无法核对旧项目容器，请检查本机 Docker。"
      [[ -z $ids ]] || fail "发现 $name 相关容器（含已停止）。请按 DEPLOY.md 核对并在旧目录执行 down。"
    done
  done
}

check_target() {
  local named here running='' listeners ports
  named=$(project_containers "project=$project") || fail "无法核对 $project 容器。"
  here=$(project_containers "project.working_dir=$base") || fail "无法核对 $base 容器。"
  [[ $named == "$here" ]] || fail "Compose 项目名与工作目录不匹配，请按 DEPLOY.md 核对容器归属。"
  if [[ $1 == new ]]; then
    [[ ! -e $site && ! -L $site && -z $named ]] ||
      fail "已有 $project 站点或容器，拒绝覆盖。请按 DEPLOY.md 核对原部署。"
  else
    check_managed_site
  fi
  if [[ $1 == down ]]; then return; fi
  if [[ -n $named ]]; then
    running=$(docker ps -q --filter "label=com.docker.compose.project=$project") || fail "无法核对 $project 运行状态。"
  fi
  if [[ -z $running ]]; then
    listeners=$(ss -H -ltn '( sport = :8140 or sport = :8141 )') || fail "请安装 iproute2 并检查监听端口。"
    ports=$(docker ps --format '{{.Ports}}') || fail "无法核对 Docker 端口。"
    [[ -z $listeners && ! $ports =~ :(8140|8141)'->' ]] || fail "8140 或 8141 已被占用，请先排查。"
  fi
}

check_managed_site() {
  [[ ! -L $site && ( ! -e $site || ( -f $site && $(head -n 1 "$site") == "# Managed by $project" ) ) ]] ||
    fail "无法确认 $site 由本项目生成，拒绝修改。请按 DEPLOY.md 检查并备份。"
}

check_data_paths() {
  local path
  for path in data "$config" data/downloads data/webui "$config"/{aria2.conf,aria2.session,rclone.conf,script.conf,rclone.env}; do
    [[ ! -L $path ]] || fail "请检查 $path，不能使用软链接。"
  done
}

require_caddy() {
  local main=$caddy_dir/Caddyfile
  if ! command -v caddy >/dev/null || ! command -v systemctl >/dev/null ||
    [[ ! -d $caddy_dir/sites || ! -f $main || -L $caddy_dir || -L $caddy_dir/sites || -L $main ]]; then
    fail "请先按 keepraw/ops 初始化宿主机 Caddy。"
  fi
  [[ $(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$main") == 'import sites/*.caddy' ]] ||
    fail "请核对 $main，只应包含 import sites/*.caddy。"
}

read_webui() {
  local LC_ALL=C
  local label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
  # The dollar signs are literal separators in bcrypt hashes.
  # shellcheck disable=SC2016
  local bcrypt='^\$2[aby]\$(0[4-9]|[12][0-9]|3[01])\$[./a-zA-Z0-9]{53}$'
  local key stored lines
  command -v jq >/dev/null || fail "请先安装 jq。"
  for key in DOMAIN WEBUI_PASSWORD_HASH; do
    lines=$(grep -Ec "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" .env || :)
    [[ $lines == 0 || ( $lines == 1 && $(grep -c "^$key=" .env) == 1 ) ]] ||
      fail "请检查 .env 中的 $key，只能有一行，等号前不加空格。"
  done
  save_webui=0
  domain=$(sed -n 's/^DOMAIN=//p' .env)
  if [[ -z $domain ]]; then
    IFS= read -r -p "请输入公网完整域名（如 dl.example.com）：" domain </dev/tty 2>/dev/tty ||
      fail "无法读取终端。无人值守安装请预先填写 .env 的 DOMAIN 和 WEBUI_PASSWORD_HASH。"
    save_webui=1
  fi
  [[ ${#domain} -le 253 && $domain =~ ^($label\.)+[a-zA-Z]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] ||
    fail "请在 .env 中填写一行 DOMAIN=完整域名，不加引号、协议、端口或路径。"
  domain=${domain,,}
  stored=$(sed -n 's/^WEBUI_PASSWORD_HASH=//p' .env)
  if [[ -z $stored || ${1:-} == --reset-password ]]; then
    prompt_password
    save_webui=1
  else
    [[ $stored == \'*\' ]] || fail "WEBUI_PASSWORD_HASH 必须是单引号包裹的 bcrypt 哈希。"
    webui_hash=${stored:1:-1}
  fi
  [[ $webui_hash =~ $bcrypt ]] || fail "WebUI 哈希无效，请运行 bash upgrade.sh --reset-password。"
}

prompt_password() {
  local LC_ALL=C
  local +x password confirmation
  IFS= read -rs -p "请设置 WebUI 密码（用户 admin，12–72 字节）：" password </dev/tty 2>/dev/tty ||
    fail "无法读取终端。无人值守安装请预先填写 .env 的 WEBUI_PASSWORD_HASH。"
  printf '\n' >/dev/tty
  IFS= read -rs -p "请再次输入 WebUI 密码：" confirmation </dev/tty 2>/dev/tty || fail "无法读取密码确认。"
  printf '\n' >/dev/tty
  [[ $password == "$confirmation" ]] || fail "两次密码不一致。"
  [[ ${#password} -ge 12 && ${#password} -le 72 && $password == *[![:space:]]* && $password != *[[:cntrl:]]* ]] ||
    fail "WebUI 密码需为 12–72 字节，不能全为空白或含控制字符。"
  webui_hash=$(printf '%s\n' "$password" | caddy hash-password --algorithm bcrypt) || fail "生成密码哈希失败。"
}

check_compose() {
  [[ -f .env && ! -L .env ]] || fail "缺少项目 .env 文件。"
  chmod 600 .env
  if [[ $PWD != "$base" ]]; then
    # 本地 --prepare 不需要宿主机 Caddy 或 jq。
    docker compose config --quiet 2>/dev/null || fail "请检查 .env、ARIA2_RPC_SECRET 和 Compose 配置。"
    return
  fi
  docker compose config --format json 2>/dev/null | jq -e --arg name "$project" --arg root "$PWD/data" '
    .name == $name and
    (.services.aria2.volumes |
      any(.target == "/config" and .source == ($root + "/config")) and
      any(.target == "/downloads" and .source == ($root + "/downloads")))' >/dev/null ||
    fail "请检查 .env、ARIA2_RPC_SECRET、Compose 项目名和数据目录。"
}

project_rclone() {
  local -a flags=()
  if [[ $1 == config ]]; then flags=(-it); fi
  docker run --rm "${flags[@]}" --log-driver none --user "$(id -u):$(id -g)" \
    -e RCLONE_CONFIG=/config/rclone.conf -v "$PWD/$config:/config" \
    rclone/rclone@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134 "$@"
}

list_remotes() {
  remotes=$(project_rclone listremotes 2>/dev/null) || fail "无法启动 rclone 或读取项目配置。"
}

read_remote() {
  [[ -f $config/script.conf && $(grep -c '^drive-name=' "$config/script.conf") == 1 ]] ||
    fail "请检查 script.conf，应只有一行 drive-name。"
  remote=$(sed -n 's/^drive-name=//p' "$config/script.conf")
}

check_remote() {
  if [[ -z $remote || $remote == *:* || $remote == *[[:cntrl:]]* ]] ||
    ! grep -Fxq -- "$remote:" <<<"$remotes"; then
    fail "所选 remote 不在项目 rclone.conf 中，请核对名称和 script.conf。"
  fi
}

start_project() {
  if [[ ! -e $site ]]; then
    # 即使旧站点改过文件名，也不能让已导入的同名主机转发到新容器。
    caddy adapt --config "$caddy_dir/Caddyfile" 2>/dev/null |
      jq -e --arg domain "$domain" '
        [.. | objects | .host? | arrays | .[] | strings | ascii_downcase] | index($domain) == null' >/dev/null ||
      fail "无法确认域名空闲，请检查 Caddy 配置及同域名旧站点，按 DEPLOY.md 迁移。"
  fi
  if [[ -z ${1:-} ]]; then
    # 在线更新不能先换掉容器的密钥，否则站点回退后旧页面将无法连接。
    local active
    active=$(active_webui)
    if [[ -n $active && -f $active/webui.json ]]; then
      rpc_config | jq -er .secret | cmp -s - <(jq -er .secret "$active/webui.json") ||
        fail "RPC 密钥与当前站点不一致。请核对 .env，轮换密钥请按 DEPLOY.md 先下线。"
    fi
    docker compose pull
    # 交互授权或拉取镜像期间可能有人恢复了旧部署。
    check_old_projects upgrade
    check_target upgrade
    docker compose up -d
  fi
  update_site install
  echo "请打开 https://$domain/ ，使用 admin 和 WebUI 密码登录。AriaNg 会自动连接本站。"
}

active_webui() {
  local dir
  [[ -f $site && ! -L $site && ! -L data && ! -L data/webui ]] || return 0
  for dir in "$base"/data/webui/site.????????; do
    if [[ -d $dir && ! -L $dir ]] &&
      awk -v dir="$dir" '$1 == "root" && $2 == dir { found=1 } END { exit !found }' "$site"; then
      printf '%s\n' "$dir"
      return
    fi
  done
}

rpc_config() {
  # 按 Compose 的实际解析结果编码 JSON，密钥只走管道。
  docker compose config --format json 2>/dev/null |
    jq -ce --arg domain "$domain" '
      .services.aria2.environment.RPC_SECRET | select(type == "string" and length > 0)
      | {domain: $domain, secret: .}'
}

# 仅复制镜像入口。容器只提供原始静态资源，不能从 8140 取得启动凭据。
build_webui() {
  local dir=$1
  docker compose cp ariang:/AriaNg/index.html "$dir/index.html"
  if ! grep -Fq 'ng-app="ariaNg"' "$dir/index.html" || ! grep -Fq '</body>' "$dir/index.html"; then
    fail "AriaNg 入口格式已变更，无法安全初始化。"
  fi
  sed -i 's/ng-app="ariaNg"/ng-csp="no-unsafe-eval"/; s|</body>|<script src="/webui.js"></script></body>|' "$dir/index.html"
  cp webui.js "$dir/"

  rpc_config >"$dir/webui.json" || fail "无法读取 RPC 配置。"
  docker compose exec -T aria2 printenv RPC_SECRET | cmp -s - <(jq -r .secret "$dir/webui.json") ||
    fail "无法确认运行中的 RPC 密钥与 .env 一致，请检查容器和升级步骤。"

  chgrp "$caddy_group" "$dir" "$dir"/*
  chmod 640 "$dir"/*
  chmod 750 "$dir"
  if (( EUID == 0 )); then
    runuser -u caddy -- test -r "$dir/webui.json" || fail "请检查 caddy 用户对项目路径的访问权限。"
  fi
}

write_site() {
  local auth=basic_auth
  # Caddy 2.8 之前的指令名（包括 Debian 的 2.6）。
  if [[ $(caddy version) =~ ^v?2\.[0-7]\. ]]; then auth=basicauth; fi
  cat <<EOF
# Managed by $project
$domain {
	$auth bcrypt {
		admin $webui_hash
	}
	header {
		Cache-Control "private, no-store"
		Referrer-Policy no-referrer
		X-Content-Type-Options nosniff
		Cross-Origin-Resource-Policy same-origin
		Content-Security-Policy "default-src 'self'; connect-src 'self' wss://$domain; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
	}
	encode zstd gzip
	@foreign {
		header Origin *
		not header Origin https://$domain
	}
	@cross header_regexp Sec-Fetch-Site ^(cross-site|same-site)$
	@wrongOrigin not header Origin https://$domain
	@missingHeader not header X-AriaNg-Bootstrap 1
	@entry path / /index.html /webui.js
	route {
		respond @foreign 403
		respond @cross 403
		handle /jsonrpc {
			respond @wrongOrigin 403
			reverse_proxy 127.0.0.1:8141 {
				header_up -Authorization
				header_up -Cookie
				header_down -Access-Control-Allow-Origin
				header_down -Access-Control-Allow-Credentials
			}
		}
		handle /webui.json {
			respond @missingHeader 403
			file_server {
				root $1
			}
		}
		handle @entry {
			file_server {
				root $1
			}
		}
		handle {
			reverse_proxy 127.0.0.1:8140 {
				header_up -Authorization
				header_up -Cookie
			}
		}
	}
}
EOF
}

# 临时文件不匹配 sites/*.caddy。更新失败时恢复原文件，首次安装则撤掉新文件。
update_site() (
  local main=$caddy_dir/Caddyfile
  local tmp changed=0 reloading=0 env_tmp='' assets='' old
  check_managed_site
  if [[ $1 == remove && ! -e $site ]]; then return; fi
  tmp=$(mktemp -d "$caddy_dir/sites/.keepraw-download.XXXXXXXX")
  # Invoked by the EXIT trap below.
  # shellcheck disable=SC2317
  finish_site() {
    if [[ -n $env_tmp ]]; then rm -f -- "$env_tmp"; fi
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
    if [[ -n $assets ]]; then rm -r -- "$assets"; fi
    rm -r -- "$tmp"
  }
  local had_site=0
  trap finish_site EXIT
  old=$(active_webui)
  if [[ -f $site ]]; then
    cp -p "$site" "$tmp/previous"
    had_site=1
  fi
  if [[ $1 == remove ]]; then
    changed=1
    rm -- "$site"
  else
    [[ -d data && ! -L data && ! -L data/webui ]] || fail "请检查 data 和 data/webui 目录。"
    mkdir -p data/webui
    chgrp "$caddy_group" data data/webui
    chmod 710 data data/webui
    assets=$(mktemp -d "$base/data/webui/site.XXXXXXXX")
    build_webui "$assets"
    if (( save_webui )); then
      env_tmp=$(mktemp .env.tmp.XXXXXXXX)
      awk '!/^(DOMAIN|WEBUI_PASSWORD_HASH)=/' .env >"$env_tmp"
      printf "DOMAIN=%s\nWEBUI_PASSWORD_HASH='%s'\n" "$domain" "$webui_hash" >>"$env_tmp"
    fi
    write_site "$assets" >"$tmp/new"
    chgrp "$caddy_group" "$tmp/new"
    chmod 640 "$tmp/new"
    if (( had_site )); then
      if [[ -L $site ]] || ! cmp -s "$tmp/previous" "$site"; then fail "站点已被修改，未覆盖。"; fi
      mv -T "$tmp/new" "$site"
    else
      mv -nT "$tmp/new" "$site"
      [[ ! -e $tmp/new ]] || fail "站点文件已出现，未覆盖。"
    fi
    changed=1
  fi
  caddy validate --config "$main"
  reloading=1
  systemctl reload caddy
  if [[ -n $env_tmp ]]; then mv -T "$env_tmp" .env; fi
  changed=0
  assets=''
  # 新站点和密码均已生效，此时才能移除旧版本的启动文件。
  if [[ -n $old ]]; then rm -r -- "$old"; fi
)
