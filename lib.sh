#!/usr/bin/env bash
# 供同目录下的管理脚本使用。
set +x +a
umask 077
unset CDPATH
if (( EUID == 0 )); then export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin; fi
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
settings_file=.env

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

# 仅旧版普通账号部署的管理员可显式选择沿用 sudo。
admin() {
  if (( EUID == 0 )); then
    "$@"
  else
    [[ ${KEEPRAW_LEGACY_SUDO:-} == 1 ]] || fail "请由 root 管理正式部署。"
    sudo "$@"
  fi
}

require_project() {
  if (( EUID != 0 )) && [[ ${KEEPRAW_LEGACY_SUDO:-} != 1 ]]; then
    fail "请用 root 执行 cd $base && bash ${0##*/}。旧版普通账号部署见 DEPLOY.md。"
  fi
  require_user
  [[ $PWD == "$base" && -w . ]] || fail "公网部署请在 $base 运行。"
  if (( EUID == 0 )); then
    local unsafe
    unsafe=$(find . ./*.sh ./*.mjs keepraw-download.service webui.js .env.example -maxdepth 0 \
      \( -type l -o ! -uid 0 -o -perm /022 \) -print -quit)
    [[ -z $unsafe ]] || fail "请检查 $unsafe，项目和管理脚本须由 root 持有且其他账号不可写。"
  fi
  [[ $(id -un) =~ ^[a-z_][a-z0-9_-]*$ ]] || fail "请使用常规 Linux 用户名。"
}

# 只管理自己创建的站点和 unit。旧 Compose 站点使用不同的标记。
check_managed() {
  local path owner
  for path in "$site" "$unit"; do
    [[ ! -L $path && ( ! -e $path || ( -f $path && $(admin head -n 1 "$path") == "# Managed by $project (native)" ) ) ]] ||
      fail "无法确认 $path 归属。旧版请按 DEPLOY.md 停机迁移。"
  done
  if [[ -f $unit ]]; then
    [[ -f .env && -O .env && ! -L .env ]] || fail "请先核对 .env 的归属。"
    owner=$(setting RUN_USER)
    grep -Fxq "User=${owner:-$(id -un)}" "$unit" || fail "运行账号与现有服务不一致，请按 DEPLOY.md 停机迁移。"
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
    if systemctl is-active --quiet "$project.service"; then fail "同名服务仍在运行。"; fi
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
  for path in .env data data/runtime.env data/AriaNg.zip "$config" data/downloads data/webui "$config"/{aria2.conf,native.conf,aria2.session,rclone.conf,script.conf,rclone.env}; do
    [[ ! -L $path ]] || fail "请检查 $path，不能使用软链接。"
  done
  if (( EUID == 0 )); then
    for path in .env data data/webui data/AriaNg.zip; do
      if [[ -e $path ]]; then
        [[ -O $path && -z $(find "$path" -maxdepth 0 -perm /022 -print -quit) ]] ||
          fail "$path 须由 root 持有且其他账号不可写。"
      fi
    done
  fi
}

# 版本读取与服务使用同一组系统路径，不读个人 rclone 配置或 npm 环境。
dependency_ready() {
  local file=/usr/bin/$1 minimum=$2 output
  [[ -x $file ]] || return 1
  if [[ -z $minimum ]]; then return 0; fi
  if [[ $1 == rclone ]]; then
    output=$(env -i PATH=/usr/bin:/bin HOME=/nonexistent "$file" --config /dev/null version) || return 1
  else
    output=$("$file" --version) || return 1
  fi
  [[ $output =~ ([0-9]+\.[0-9]+(\.[0-9]+)?) ]] && dpkg --compare-versions "${BASH_REMATCH[1]}" ge "$minimum"
}

# 一键安装、手动安装、旧实例升级及单独安装 MCP 共用。apt 不安装系统 Node/npm。
ensure_dependencies() (
  (( EUID == 0 )) || return 0
  umask 022
  local spec cmd pkg minimum
  local -a missing=() commands=(git:git:2.34 curl:curl jq:jq:1.6 setfacl:acl tar:tar gzip:gzip)
  if [[ ${1:-} != mcp ]]; then
    commands+=(ss:iproute2 openssl:openssl unzip:unzip rclone:rclone:1.53 aria2c:aria2:1.35)
  fi
  for spec in "${commands[@]}"; do
    IFS=: read -r cmd pkg minimum <<<"$spec"
    if ! dependency_ready "$cmd" "$minimum"; then missing+=("$pkg"); fi
  done
  for pkg in ca-certificates libstdc++6 libatomic1; do
    if [[ $(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || :) != 'install ok installed' ]]; then missing+=("$pkg"); fi
  done
  if (( ${#missing[@]} )); then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove "${missing[@]}" </dev/null
    for spec in "${commands[@]}"; do
      IFS=: read -r cmd pkg minimum <<<"$spec"
      dependency_ready "$cmd" "$minimum" || fail "请检查发行版软件源和 $pkg ${minimum:+(最低版本 $minimum)}。"
    done
  fi
  [[ -s /etc/ssl/certs/ca-certificates.crt ]] || fail "请修复 ca-certificates 证书库。"
)

require_caddy() {
  local main=$caddy_dir/Caddyfile
  if ! command -v caddy >/dev/null || ! command -v systemctl >/dev/null ||
    [[ ! -d $caddy_dir/sites || ! -f $main || -L $caddy_dir || -L $caddy_dir/sites || -L $main ]]; then
    fail "请先按 keepraw/ops 初始化宿主机 Caddy。"
  fi
  [[ $(caddy version) =~ ^v?2\. ]] && systemctl is-active --quiet caddy || fail "需要运行中的 Caddy 2。"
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

write_webui_env() {
  awk '!/^(DOMAIN|WEBUI_PASSWORD_HASH)=/' .env
  printf "DOMAIN=%s\nWEBUI_PASSWORD_HASH='%s'\n" "$domain" "$webui_hash"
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
  local key=$1 value lines
  lines=$(grep -Ec "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$settings_file" || :)
  [[ $lines == 0 || ( $lines == 1 && $(grep -c "^$key=" "$settings_file") == 1 ) ]] ||
    fail "请检查 $settings_file 中的 $key，只能写一行 KEY=值。"
  value=$(sed -n "s/^$key=//p" "$settings_file")
  if [[ $value == \'*\' ]]; then value=${value:1:-1}; fi
  printf '%s' "$value"
}

read_settings() {
  [[ -f $settings_file && ! -L $settings_file && -r $settings_file &&
    ( -O $settings_file || ( $settings_file == data/runtime.env && $(stat -c %u "$settings_file") == 0 ) ) ]] ||
    fail "请检查 $settings_file 的路径、权限和归属。"
  secret=$(setting ARIA2_RPC_SECRET)
  [[ -n $secret && $secret != *[[:space:][:cntrl:]]* ]] || fail "请检查 .env 中的 ARIA2_RPC_SECRET。"
  timezone=$(setting TZ)
  timezone=${timezone:-Asia/Shanghai}
  [[ $timezone =~ ^[A-Za-z0-9_+/-]+$ ]] || fail "时区格式错误。"
  bt=$(setting BT_ENABLED)
  bt=${bt:-false}
  [[ $bt == true || $bt == false ]] || fail "BT_ENABLED 只能为 true 或 false。"
}

# 仅接受本机已存在的普通账号。家目录来自 passwd，不用安装者的 HOME。
validate_account() {
  local entry name uid gid minimum=1
  [[ $run_user =~ ^[a-zA-Z_][a-zA-Z0-9_.-]*$ && $run_user != "$caddy_user" ]] ||
    fail "请输入已有的普通账号，不能使用 Caddy 账号。"
  entry=$(getent passwd "$run_user") || fail "找不到运行账号 $run_user。"
  IFS=: read -r name _ uid gid _ run_home _ <<<"$entry"
  if [[ -r /etc/login.defs ]]; then minimum=$(awk '$1=="UID_MIN" {print $2; exit}' /etc/login.defs); fi
  [[ $name == "$run_user" && $uid != 0 && $uid != 65534 && $gid != 0 && $uid -ge ${minimum:-1} &&
     $(id -u "$run_user") == "$uid" && $(id -g "$run_user") == "$gid" ]] ||
    fail "请选择已有的普通账号，不能使用 root 或系统账号。"
  [[ $run_home != / && $run_home =~ ^/[a-zA-Z0-9_./-]+$ && -d $run_home && $(stat -c %u "$run_home") == "$uid" && $(realpath -e -- "$run_home") == "$run_home" ]] ||
    fail "请核对运行账号的家目录。"
}

read_account() {
  run_user=$(setting RUN_USER)
  rclone_mode=$(setting RCLONE_MODE)
  if [[ ${1:-} == --prepare ]]; then
    run_user=$(id -un)
    rclone_mode=local
  elif [[ -n $run_user ]]; then
    validate_account
    rclone_mode=${rclone_mode:-user}
    [[ $rclone_mode == user || $rclone_mode == project ]] || fail "RCLONE_MODE 应为 user 或 project。"
  else
    # 不把安装者身份当作新服务的运行身份。仅允许读取已下线的旧数据。
    if (( EUID == 0 )) && [[ ${1:-} != legacy ]]; then
      fail "旧 root 部署未迁移，不会启动或升级。请先停机备份，按 DEPLOY.md 执行 migrate-user.sh。"
    fi
    [[ -z $rclone_mode || $rclone_mode == project ]] || fail "请核对 .env 中的 RUN_USER。"
    [[ -O "$config" && -O data/downloads && -O "$config/rclone.conf" && ! -L "$config/rclone.conf" ]] ||
      fail "无法确认旧实例账号和项目授权，请核对 .env、原单元及数据属主。"
    run_user=$(id -un)
    rclone_mode=project
  fi
}

as_service() {
  if [[ $run_user == "$(id -un)" ]]; then
    "$@"
  else
    (( EUID == 0 )) || fail "切换账号需由 root 操作。"
    runuser -u "$run_user" -- env -i PATH=/usr/bin:/bin HOME="$run_home" LANG=C.UTF-8 "$@"
  fi
}

# data 与站点由管理员控制，运行账号只能写配置和下载子目录。
check_storage() {
  local path
  [[ -O data && ! -L data && -d data ]] || fail "请检查 data 的属主。"
  for path in "$config" data/downloads; do
    [[ -d $path && ! -L $path && $(stat -c %u:%g "$path") == "$(id -u "$run_user"):$(id -g "$run_user")" ]] ||
      fail "$path 属主与运行账号不一致，请按 DEPLOY.md 核对数据。"
  done
  if [[ $run_user != "$(id -un)" ]]; then
    setfacl -m "u:$run_user:--x" data
    as_service test -r "$base/run.sh" && as_service test -x "$base/upload.sh" ||
      fail "请检查 $run_user 对项目路径和脚本的访问权限。"
  fi
}

# 用户服务只读取运行所需的字段，管理用的 .env 和网页密码哈希保留给 root。
read_runtime() {
  if [[ $PWD == "$base" && ! -O . ]]; then
    settings_file=data/runtime.env
  else
    require_user
  fi
  [[ -O $config && -O data/downloads ]] || fail "请用下载服务的运行账号执行。"
  check_data_paths
  read_settings
  if [[ $PWD == "$base" ]]; then
    run_user=$(setting RUN_USER)
    [[ -z $run_user || $run_user == "$(id -un)" ]] || fail "运行账号不匹配。"
    rclone_mode=$(setting RCLONE_MODE)
    rclone_mode=${rclone_mode:-project}
  else
    rclone_mode=local
  fi
  resolve_rclone
}

resolve_rclone() {
  rclone_file=$PWD/$config/rclone.conf
  case $rclone_mode in
    user)
      [[ $HOME == "$(getent passwd "$(id -un)" | cut -d: -f6)" ]] || fail "请使用运行账号的家目录。"
      rclone_file=$HOME/.config/rclone/rclone.conf
      [[ ! -L $HOME/.config && ! -L $HOME/.config/rclone && ! -L $rclone_file ]] ||
        fail "请使用真实的 rclone 配置目录和文件。"
      [[ -f $rclone_file || ! -f $HOME/.rclone.conf ]] ||
        fail "检测到旧路径 ~/.rclone.conf，请先迁至 ~/.config/rclone/rclone.conf 或选择项目授权。"
      ;;
    local)
      if [[ ! -e $rclone_file ]]; then
        local file
        file=${RCLONE_CONFIG:-$(rclone config file 2>/dev/null | tail -n 1 || :)}
        if [[ -s $file ]]; then rclone_file=$file
        elif [[ -s $HOME/.rclone.conf ]]; then rclone_file=$HOME/.rclone.conf
        fi
      fi ;;
    project) ;;
    *) fail "未知 rclone 配置来源。" ;;
  esac
}

project_rclone() {
  if [[ $rclone_mode == local ]]; then
    rclone --config "$rclone_file" "$@"
  else
    env -i PATH=/usr/bin:/bin HOME="$HOME" LANG=C.UTF-8 rclone --config "$rclone_file" --ask-password=false "$@"
  fi
}

list_remotes() {
  if [[ $rclone_mode != local ]]; then
    [[ $(project_rclone config file 2>/dev/null | tail -n 1) == "$rclone_file" ]] ||
      fail "rclone 实际配置文件与服务设置不一致。"
  fi
  remotes=$(project_rclone listremotes 2>/dev/null) || fail "无法启动 rclone 或读取所选配置。"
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
    fail "所选 remote 不在当前 rclone 配置中，请核对名称和 script.conf。"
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
    [[ -s $rclone_file ]] || fail "未找到有效的 rclone.conf。"
    chmod 600 "$rclone_file"
    list_remotes
    [[ -n $remotes ]] || fail "请在所选配置中配置 remote。"
  fi
  if [[ $remotes == *$'\n'* ]]; then
    printf '可用的 remote：\n%s\n' "$remotes" >/dev/tty || fail "有多个 remote，请在交互终端中指定一个。"
    IFS= read -r -p "请输入上传用的 remote 名称，不带冒号：" remote </dev/tty 2>/dev/tty ||
      fail "无法读取 remote 名称。"
    return
  fi
  remote=${remotes%:}
}

# 先切换账号，再解析用户可写的 rclone 配置。参数独立传递，不拼接 shell 命令。
remote_as_user() {
  as_service /bin/bash -c 'set -euo pipefail; source ./lib.sh; configure_remote "$@"' _ "$@"
}

configure_remote() {
  if [[ $1 != verify ]]; then
    [[ -O $config && -O data/downloads ]] || fail "请用下载服务的运行账号配置远端。"
    check_data_paths
  fi
  local rclone_mode=$2 remotes
  resolve_rclone
  if [[ $rclone_mode == project ]]; then export HOME="$PWD/$config"; fi
  if [[ $1 == prepare && $rclone_mode == user ]]; then mkdir -p "$HOME/.config/rclone"; fi
  remotes=''
  if [[ -e $rclone_file || $1 != prepare ]]; then
    [[ -f $rclone_file && ! -L $rclone_file && -O $rclone_file && -r $rclone_file &&
       -w $rclone_file && -w ${rclone_file%/*} ]] || fail "请检查运行账号的 rclone 配置及目录读写权限。"
    list_remotes
  fi
  if [[ $1 == verify ]]; then
    remote=$3
    check_remote
    project_rclone lsd -- "$remote:" >/dev/null 2>&1 || fail "无法访问新账号的 remote，请先核对授权。"
    return
  fi
  if [[ $1 == check ]]; then
    [[ -r $config/script.conf && -w $config && -w data/downloads ]] || fail "请检查配置和下载目录的权限。"
    read_remote
    check_remote
    project_rclone lsd -- "$remote:" >/dev/null 2>&1 || fail "无法核实原远端授权，服务未切换。"
    return
  fi
  chmod 700 "$config" data/downloads
  if [[ -e $rclone_file && $rclone_file == "$PWD/$config/rclone.conf" ]]; then chmod 600 "$rclone_file"; fi

  select_remote
  check_remote
  project_rclone lsd -- "$remote:" >/dev/null 2>&1 || fail "无法访问所选 remote，请检查授权。"
  if [[ ! -e $config/script.conf ]]; then
    project_rclone mkdir -- "$remote:RemoteDownloads" >/dev/null 2>&1 || fail "创建远端目录失败。"
    printf 'drive-name=%s\ndrive-dir=/RemoteDownloads\n' "$remote" >"$config/script.conf"
  fi
  chmod 600 "$config/script.conf"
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
      write_webui_env >"$env_tmp"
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
  [[ -x ./upload.sh ]] || fail "请检查 upload.sh 的执行权限。"
  local filter='' home_filter='' tmp
  if [[ $bt == true ]]; then filter='/^SocketBindDeny=/d'; fi
  if [[ $run_user != "$(id -un)" ]]; then
    tmp=$(mktemp data/.runtime.XXXXXXXX)
    printf "RUN_USER=%s\nRCLONE_MODE=%s\nARIA2_RPC_SECRET='%s'\nTZ=%s\nBT_ENABLED=%s\n" \
      "$run_user" "$rclone_mode" "$secret" "$timezone" "$bt" >"$tmp"
    setfacl -m "u:$run_user:r--" "$tmp"
    mv -T "$tmp" data/runtime.env
  fi
  if [[ $rclone_mode == user ]]; then
    home_filter="s|^ProtectHome=.*|ProtectHome=tmpfs\nEnvironment=HOME=$run_home\nBindPaths=$run_home/.config/rclone|"
  fi
  sed -e "s/^User=.*/User=$run_user/" -e "$filter" -e "$home_filter" keepraw-download.service |
    admin install -m 644 /dev/stdin "$unit"
  admin systemctl daemon-reload
  [[ $(systemctl show -p User --value "$project.service") == "$run_user" ]] ||
    fail "systemd 加载的账号不匹配，请检查服务覆盖配置。"
  local group
  group=$(systemctl show -p Group --value "$project.service")
  [[ -z $group || $group == "$(id -gn "$run_user")" || $group == "$(id -g "$run_user")" ]] ||
    fail "systemd 主组不匹配，请检查服务覆盖配置。"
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
    if (( EUID == 0 )); then
      source ./mcp.sh
      sync_mcp
    fi
    if [[ ! -f $unit ]]; then fresh=1; fi
    install_service
  fi
  local ready=0 pid
  for _ in {1..30}; do
    if systemctl is-active --quiet "$project.service" && rpc aria2.getVersion >/dev/null; then
      pid=$(systemctl show -p MainPID --value "$project.service")
      [[ $pid =~ ^[1-9][0-9]*$ && $(stat -c %u:%g "/proc/$pid") == "$(id -u "$run_user"):$(id -g "$run_user")" ]] ||
        fail "实际运行身份不符，请核对服务并停止异常实例。"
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
