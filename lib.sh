#!/usr/bin/env bash
# 供同目录下的管理脚本使用。
set +x +a
umask 077
unset secret ARIA2_RPC_SECRET DOMAIN WEBUI_PASSWORD WEBUI_PASSWORD_HASH TZ BT_ENABLED
parent=/opt
project=keepraw-download
base=$parent/$project
old_projects=(aria2-onedrive aria2-onedrive-oneclick keepraw-download-docker)
caddy_dir=/etc/caddy
site=$caddy_dir/sites/$project.caddy
caddy_user=caddy
unit=/etc/systemd/system/$project.service
config=data/config

fail() {
  echo "$*" >&2
  exit 1
}

lock_project() {
  exec 9<.
  flock -n 9 || fail "此目录已有管理脚本正在运行。"
}

require_user() {
  if (( EUID == 0 )) && [[ $PWD != "$base" ]]; then
    fail "root 仅用于 $base 的正式部署。本地测试请用普通账号。"
  fi
  [[ $PWD != *[[:cntrl:]]* && -O . ]] || fail "请在当前用户拥有的项目目录中运行。"
}

# 新安装由 root 直接管理。旧版普通账号部署仍用原属主升级和下线。
admin() {
  if (( EUID == 0 )); then
    "$@"
  else
    sudo "$@"
  fi
}

require_project() {
  require_user
  [[ $PWD == "$base" && -w . ]] || fail "公网部署请在 $base 运行。"
  [[ $(id -un) =~ ^[a-z_][a-z0-9_-]*$ ]] || fail "请使用常规 Linux 用户名。"
}

# 只管理自己创建的站点和 unit。旧 Compose 站点使用不同的标记。
check_managed() {
  local path
  for path in "$site" "$unit"; do
    [[ ! -L $path && ( ! -e $path || ( -f $path && $(admin head -n 1 "$path") == "# Managed by $project (native)" ) ) ]] ||
      fail "无法确认 $path 归属。旧版请按 DEPLOY.md 停机迁移。"
  done
  if [[ -f $unit ]]; then
    grep -Fxq "User=$(id -un)" "$unit" || fail "请由原部署用户管理服务。"
  fi
}

check_target() {
  local name listeners fragment
  check_managed
  for name in "${old_projects[@]}"; do
    [[ ! -e $caddy_dir/sites/$name.caddy && ! -L $caddy_dir/sites/$name.caddy ]] ||
      fail "发现旧站点，请先按 DEPLOY.md 停机迁移。"
    if [[ $1 == new && ( -e $parent/$name || -L $parent/$name ) ]]; then
      fail "发现旧项目目录，请先核对部署并迁移。"
    fi
  done
  if [[ $1 != upgrade && ( -e $site || -e $unit ) ]]; then fail "已有部署，请核对后运行 upgrade.sh。"; fi
  if [[ ! -e $unit ]]; then
    fragment=$(systemctl show -p FragmentPath --value "$project.service")
    [[ -z $fragment ]] || fail "已有同名服务。"
  fi
  if [[ ! -e $site ]]; then
    listeners=$(ss -H -ltn 'sport = :8140')
    [[ -z $listeners ]] || fail "8140 已被占用，请先排查。"
  fi
  if ! systemctl is-active --quiet "$project.service"; then
    listeners=$(ss -H -ltn 'sport = :8141')
    [[ -z $listeners ]] || fail "8141 已被占用，请先排查。"
  fi
}

check_data_paths() {
  local path
  for path in .env data data/AriaNg.zip "$config" data/downloads data/webui "$config"/{aria2.conf,native.conf,aria2.session,rclone.conf,script.conf,rclone.env}; do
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
  local LC_ALL=C.UTF-8
  local +x password confirmation
  while true; do
    IFS= read -rs -p "请设置 WebUI 密码（用户 admin，至少 9 个字符，最多 72 字节）：" password </dev/tty 2>/dev/tty ||
      fail "无法读取终端。无人值守安装请预先填写 .env 的 WEBUI_PASSWORD_HASH。"
    printf '\n' >/dev/tty
    # 下限按字符计，bcrypt 的上限按字节计。
    if [[ ${#password} -lt 9 ]]; then
      echo "密码至少需要 9 个字符，请重新输入。" >/dev/tty
    elif [[ $(printf '%s' "$password" | wc -c) -gt 72 ]]; then
      echo "密码不能超过 72 字节，请重新输入。" >/dev/tty
    elif [[ $password != *[![:space:]]* || $password == *[[:cntrl:]]* ]]; then
      echo "密码不能全为空白或含控制字符，请重新输入。" >/dev/tty
    else
      IFS= read -rs -p "请再次输入 WebUI 密码：" confirmation </dev/tty 2>/dev/tty || fail "无法读取密码确认。"
      printf '\n' >/dev/tty
      [[ $password == "$confirmation" ]] && break
      echo "两次密码不一致，请重新输入。" >/dev/tty
    fi
  done
  webui_hash=$(printf '%s\n' "$password" | caddy hash-password --algorithm bcrypt) || fail "生成密码哈希失败。"
}

# 不执行 .env。兼容旧版单引号密钥，拒绝重复或可注入多行配置的值。
setting() {
  local key=$1 value
  [[ $(grep -Ec "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" .env) -le 1 ]] || fail ".env 中 $key 重复。"
  value=$(sed -n "s/^$key=//p" .env)
  if [[ $value == \'*\' ]]; then value=${value:1:-1}; fi
  printf '%s' "$value"
}

read_settings() {
  [[ -f .env && ! -L .env && -O .env ]] || fail "请检查 .env 的路径和归属。"
  secret=$(setting ARIA2_RPC_SECRET)
  [[ -n $secret && $secret != *[[:space:][:cntrl:]]* ]] || fail "请检查 .env 中的 ARIA2_RPC_SECRET。"
  timezone=$(setting TZ)
  timezone=${timezone:-Asia/Shanghai}
  [[ $timezone =~ ^[A-Za-z0-9_+/-]+$ ]] || fail "时区格式错误。"
  bt=$(setting BT_ENABLED)
  bt=${bt:-false}
  [[ $bt == true || $bt == false ]] || fail "BT_ENABLED 只能为 true 或 false。"
}

project_rclone() {
  rclone --config "$PWD/$config/rclone.conf" "$@"
}

list_remotes() {
  remotes=$(project_rclone listremotes 2>/dev/null) || fail "无法启动 rclone 或读取项目配置。"
}

read_remote() {
  [[ -f $config/script.conf && $(grep -c '^drive-name=' "$config/script.conf") == 1 ]] ||
    fail "请检查 script.conf，应只有一行 drive-name。"
  [[ $(grep -c '^drive-dir=' "$config/script.conf") == 1 ]] || fail "请检查 script.conf 中的 drive-dir。"
  drive_dir=$(sed -n 's/^drive-dir=//p' "$config/script.conf")
  [[ $drive_dir == /* && $drive_dir != *[[:cntrl:]]* && /$drive_dir/ != */../* ]] || fail "远端目录需以 / 开头，不能含 .. 路径段。"
  remote=$(sed -n 's/^drive-name=//p' "$config/script.conf")
}

check_remote() {
  if [[ -z $remote || $remote == *:* || $remote == *[[:cntrl:]]* ]] ||
    ! grep -Fxq -- "$remote:" <<<"$remotes"; then
    fail "所选 remote 不在项目 rclone.conf 中，请核对名称和 script.conf。"
  fi
}

# 认证参数只走管道。对任务只请求钩子需要的字段。
rpc() {
  printf '%s' "$secret" |
    jq -Rsc --arg method "$1" --arg gid "${2:-}" '
      {jsonrpc:"2.0", id:"keepraw", method:$method,
       params:(["token:"+.] + if $gid == "" then [] else [$gid, ["status","files","followedBy"]] end)}' |
    curl -q -fsS --noproxy '*' --max-time 5 --data-binary @- http://127.0.0.1:8141/jsonrpc 2>/dev/null |
    jq -ce 'select(.id == "keepraw" and .result != null)'
}

fetch_ariang() (
  local version=1.3.15 checksum=d2317e441966ad31f1e342cb6a6cc1c51808fb0a10cf6e39cb30b0517b3e7823
  local tmp
  tmp=$(mktemp -d data/.ariang.XXXXXXXX)
  trap 'rm -r -- "$tmp"' EXIT
  if [[ ! -f data/AriaNg.zip ]] || ! printf '%s  data/AriaNg.zip\n' "$checksum" | sha256sum --check --status; then
    curl -q -fsSL "https://github.com/mayswind/AriaNg/releases/download/$version/AriaNg-$version.zip" -o "$tmp/AriaNg.zip"
    printf '%s  %s\n' "$checksum" "$tmp/AriaNg.zip" | sha256sum --check --status || fail "AriaNg 校验失败。"
    mv -T "$tmp/AriaNg.zip" data/AriaNg.zip
  fi
  unzip -q data/AriaNg.zip -d "$1"
  if ! grep -Fq 'ng-app="ariaNg"' "$1/index.html" || ! grep -Fq '</body>' "$1/index.html"; then
    fail "AriaNg 入口格式已变更，无法安全初始化。"
  fi
)

build_webui() {
  local dir=$1
  fetch_ariang "$dir/public"
  sed 's/ng-app="ariaNg"/ng-csp="no-unsafe-eval"/; s|</body>|<script src="/webui.js"></script></body>|' \
    "$dir/public/index.html" >"$dir/index.html"
  cp webui.js "$dir/"
  printf '%s' "$secret" | jq -Rsc --arg domain "$domain" '{domain:$domain, secret:.}' >"$dir/webui.json"
  # Caddy 只能穿过父目录、读取本站资源，不能列出 data 或读取 OneDrive 凭据。
  setfacl -m "u:$caddy_user:--x" data data/webui
  setfacl -R -m "u:$caddy_user:rX" "$dir"
  admin runuser -u "$caddy_user" -- test -r "$dir/webui.json" || fail "请检查 caddy 用户对项目路径的访问权限。"
}

write_site() {
  local auth=basic_auth
  # Caddy 2.8 之前的指令名（包括 Debian 的 2.6）。
  if [[ $(caddy version) =~ ^v?2\.[0-7]\. ]]; then auth=basicauth; fi
  cat <<EOF
# Managed by $project (native)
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
http://:8140 {
	bind 127.0.0.1
	root * $1/public
	file_server
}
EOF
}

# 只从受管站点取回当前发布目录，不根据用户提供的路径递归删除。
active_webui() {
  local dir
  [[ -f $site ]] || return 0
  for dir in "$base"/data/webui/site.????????; do
    # awk 的列号由 awk 解析。
    # shellcheck disable=SC2016
    if [[ -d $dir && ! -L $dir ]] && admin awk -v dir="$dir" '$1 == "root" && $2 == dir { found=1 } END { exit !found }' "$site"; then
      printf '%s\n' "$dir"
      return
    fi
  done
  fail "无法确认站点引用的启动目录，请检查 $site。"
}

reload_caddy() {
  admin caddy validate --config "$caddy_dir/Caddyfile" && admin systemctl reload caddy
}

# 先在导入范围外生成配置。重载或保存密码失败时恢复原站点和原启动文件。
update_site() (
  local mode=$1 old=$2 assets=${3:-} tmp changed=0 had_site=0 env_tmp=''
  check_managed
  if [[ $mode == remove && ! -e $site ]]; then return; fi
  tmp=$(admin mktemp -d "$caddy_dir/sites/.keepraw-download.XXXXXXXX")
  # shellcheck disable=SC2317
  finish_site() {
    if [[ -n $env_tmp ]]; then rm -f -- "$env_tmp"; fi
    if (( changed )); then
      if (( had_site )); then
        admin mv -T "$tmp/previous" "$site" || { echo "无法恢复站点，备份留在 $tmp。" >&2; return 1; }
      else
        admin rm -f -- "$site"
      fi
      reload_caddy || echo "原站点重载失败，请立即检查宿主机 Caddy。" >&2
    fi
    admin rm -r -- "$tmp" || echo "请手动清理临时目录 $tmp。" >&2
  }
  trap finish_site EXIT
  if [[ -f $site ]]; then
    admin cp -p "$site" "$tmp/previous"
    had_site=1
  fi
  if [[ $mode == remove ]]; then
    admin rm -- "$site"
  else
    if (( save_webui )); then
      env_tmp=$(mktemp .env.tmp.XXXXXXXX)
      awk '!/^(DOMAIN|WEBUI_PASSWORD_HASH)=/' .env >"$env_tmp"
      printf "DOMAIN=%s\nWEBUI_PASSWORD_HASH='%s'\n" "$domain" "$webui_hash" >>"$env_tmp"
    fi
    write_site "$assets" | admin install -m 640 -g "$caddy_user" /dev/stdin "$tmp/new"
    if (( had_site )); then
      admin cmp -s "$tmp/previous" "$site" || fail "站点已被修改，未覆盖。"
      admin mv -T "$tmp/new" "$site"
    else
      admin mv -nT "$tmp/new" "$site"
      admin test ! -e "$tmp/new" || fail "站点已出现，未覆盖。"
    fi
  fi
  changed=1
  reload_caddy
  if [[ -n $env_tmp ]]; then mv -T "$env_tmp" .env; fi
  changed=0
  if [[ -n $old ]]; then rm -r -- "$old" || echo "请手动清理旧站点目录 $old。" >&2; fi
)

install_service() {
  # unit 由管理员安装，ExecStart 及其子进程以调用账号运行。
  [[ -x ./upload.sh ]] || fail "请检查 upload.sh 的执行权限。"
  local filter=''
  if [[ $bt == true ]]; then filter='/^SocketBindDeny=/d'; fi
  sed -e "s/^User=.*/User=$(id -un)/" -e "$filter" keepraw-download.service |
    admin install -m 644 /dev/stdin "$unit"
  admin systemctl daemon-reload
  admin systemctl enable "$project.service"
  admin systemctl restart "$project.service"
}

remove_service() {
  if [[ -f $unit ]]; then
    admin systemctl disable --now "$project.service"
    admin rm -- "$unit"
    admin systemctl daemon-reload
  fi
}

start_project() (
  local old assets='' fresh=0
  check_target upgrade
  old=$(active_webui)
  if [[ -n $old ]]; then
    printf '%s\n' "$secret" | cmp -s - <(jq -er .secret "$old/webui.json") ||
      fail "RPC 密钥与当前站点不一致。轮换密钥请先下线。"
  fi
  if [[ -z $old || $(jq -er .domain "$old/webui.json") != "$domain" ]]; then
    admin caddy adapt --config "$caddy_dir/Caddyfile" 2>/dev/null |
      jq -e --arg domain "$domain" '
        [.. | objects | .host? | arrays | .[] | strings | ascii_downcase] | index($domain) == null' >/dev/null ||
      fail "无法确认域名空闲，请检查 Caddy 配置及同域名旧站点。"
  fi
  mkdir -p data/webui
  assets=$(mktemp -d "$base/data/webui/site.XXXXXXXX")
  # shellcheck disable=SC2317
  cleanup_start() {
    if [[ -n $assets ]]; then rm -r -- "$assets"; fi
    if (( fresh )); then remove_service; fi
  }
  trap cleanup_start EXIT
  build_webui "$assets"
  if [[ -z ${1:-} ]]; then
    if [[ ! -f $unit ]]; then fresh=1; fi
    install_service
  fi
  local ready=0
  for _ in {1..30}; do
    if systemctl is-active --quiet "$project.service" && rpc aria2.getVersion >/dev/null; then
      ready=1
      break
    fi
    sleep 0.3
  done
  (( ready )) || fail "无法确认运行中的 RPC 和 .env 一致，请检查服务。"
  update_site install "$old" "$assets"
  trap - EXIT
  echo "请打开 https://$domain/ ，使用 admin 和 WebUI 密码登录。AriaNg 会自动连接本站。"
)
