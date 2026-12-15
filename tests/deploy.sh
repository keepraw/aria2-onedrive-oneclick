#!/usr/bin/env bash
# 使用真实 Compose 和 Caddy 解析配置。容器、远端和 systemd 操作全部模拟。
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
for file in *.sh tests/*.sh; do bash -n "$file"; done
tests=$PWD/tests
bash "$tests/bootstrap.sh"

work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
export work HOME=$work DOCKER_CONFIG=$work/docker DOCKER_HOST=unix://$work/no-daemon
export XDG_CONFIG_HOME=$work/xdg/config XDG_DATA_HOME=$work/xdg/data
unset COMPOSE_FILE COMPOSE_PROJECT_NAME ARIA2_RPC_SECRET DOCKER_CONTEXT RCLONE_CONFIG
mkdir -p "$work"/{project,bin,docker,caddy/sites}
cp -- *.sh compose*.yaml .env.example webui.js "$work/project/"
cd "$work/project"
echo 'import sites/*.caddy' >"$work/caddy/Caddyfile"
site=$work/caddy/sites/aria2-onedrive-oneclick.caddy

# 只替换临时副本的宿主机路径和 root 检查。
cat >>lib.sh <<'EOF'
base=$work/project
legacy=$work/old
caddy_dir=$work/caddy
caddy_group=$(id -gn)
require_project() { [[ $PWD == "$base" ]]; }
EOF
real_docker=$(command -v docker)
export real_docker
cat >"$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$1 $2" in
  'compose config') exec "$real_docker" "$@" ;;
  'compose pull'|'compose down') echo "$*" >>"$work/calls" ;;
  'compose up')
    echo "$*" >>"$work/calls"
    "$real_docker" compose config --format json | jq -r '.services.aria2.environment.RPC_SECRET' >"$work/runtime" ;;
  'compose exec')
    [[ $* == 'compose exec -T aria2 printenv RPC_SECRET' ]]
    cat "$work/runtime" ;;
  'compose cp')
    [[ $3 == ariang:/AriaNg/index.html ]]
    printf '%s\n' '<html ng-app="ariaNg"><body><script src="js/aria-ng-test.js"></script></body></html>' >"$4"
    if [[ -e $work/invalid-html ]]; then echo unexpected >"$4"; fi ;;
  'ps -aq') if [[ -e $work/running ]]; then echo old; fi ;;
  'run --rm')
    [[ $* == *"rclone/rclone@sha256:"* && $* == *'--log-driver none '* ]]
    [[ $* == *"RCLONE_CONFIG=/config/rclone.conf -v $PWD/data/config:/config"* ]]
    case " $* " in
      *' listremotes '*)
        cat "$work/oauth" >&2
        sed -n 's/^\[\(.*\)\]$/\1:/p' data/config/rclone.conf ;;
      *' config '*)
        [[ $3 == -it && -t 0 && -t 1 && -t 2 ]]
        read -r -p '模拟 rclone config：' name
        [[ $name == cloud ]]
        printf '[%s]\ntoken = %s\n' "$name" "$(cat "$work/oauth")" >>data/config/rclone.conf
        echo config >>"$work/calls" ;;
      *' lsd -- '*|*' mkdir -- '*)
        cat "$work/oauth" >&2
        [[ ! -e $work/auth-error ]]
        echo "${!#}" >>"$work/calls" ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
EOF
cat >"$work/bin/rclone" <<'EOF'
#!/usr/bin/env bash
[[ ! -e $work/no-host ]] || exit 1
[[ $* == 'config file' ]] && echo "$work/host.conf"
EOF
cat >"$work/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
[[ $* == 'reload caddy' ]] || exit 1
echo reload >>"$work/calls"
[[ ! -e $work/reload-error ]]
EOF
cat >"$work/bin/runuser" <<'EOF'
#!/usr/bin/env bash
[[ $* == "-u caddy -- test -r "* && -r ${!#} ]]
EOF
chmod +x "$work"/bin/*
export PATH=$work/bin:$PATH

expect_failure() {
  if setsid --wait bash "$@" >>"$work/out" 2>&1; then echo "意外成功 $*" >&2; exit 1; fi
}

# 多个 remote 包括 o 也必须选择。无终端、名称错误或授权失败时不能写入默认目标。
openssl rand -hex 32 >"$work/oauth"
printf '[disk]\ntoken = %s\n[o]\n' "$(cat "$work/oauth")" >"$work/host.conf"
cp .env.example .env
expect_failure upgrade.sh
expect_failure install.sh --prepare
grep -q '有多个 remote' "$work/out"
python3 "$tests/terminal.py" invalid install.sh --prepare
touch "$work/auth-error"
python3 "$tests/terminal.py" auth-error install.sh --prepare
grep -q '无法访问所选 remote' "$work/out"
rm "$work/auth-error"
[[ ! -e data/config/script.conf && ! -e $work/calls ]]
python3 "$tests/terminal.py" choose install.sh --prepare
[[ ! -e $site && ! -e data/webui ]]
grep -qx 'WEBUI_PASSWORD_HASH=' .env
cmp "$work/host.conf" data/config/rclone.conf
grep -qx 'drive-name=disk' data/config/script.conf
grep -qx 'drive-dir=/RemoteDownloads' data/config/script.conf
printf 'disk:\ndisk:RemoteDownloads\n' | cmp - "$work/calls"
cp data/config/script.conf "$work/preserved"
touch "$work/no-host"
setsid --wait bash install.sh --prepare >>"$work/out" 2>&1
cmp "$work/preserved" data/config/script.conf
echo '[o]' >data/config/rclone.conf
expect_failure install.sh --prepare
cmp "$work/preserved" data/config/script.conf
cp "$work/host.conf" data/config/rclone.conf
rm "$work/no-host"

# 默认和显式 BT 映射均由 Compose 实际合并。
grep -Eq '^ARIA2_RPC_SECRET=[0-9a-f]{64}$' .env
[[ $(stat -c %a .env) == 600 ]]
docker compose config --format json | jq -e '
  .name == "aria2-onedrive-oneclick" and
  (.services | keys == ["aria2","ariang"]) and (.networks | keys == ["default"]) and
  all(.services[]; .restart == "unless-stopped" and .container_name == null and
    .logging.options == {"max-file":"3","max-size":"10m"} and
    (.image | test("@sha256:[0-9a-f]{64}$"))) and
  .services.aria2.environment.SPECIAL_MODE == "rclone" and
  [.services.aria2.ports[], .services.ariang.ports[] | [.host_ip,.published,.target]] ==
    [["127.0.0.1","8141",6800],["127.0.0.1","8140",6880]]' >/dev/null
sed -i 's/^#COMPOSE_FILE=/COMPOSE_FILE=/' .env
docker compose config --format json | jq -e '
  [.services.aria2.ports[] | select(.published=="6888" and .target==6888) | .protocol]
  | sort == ["tcp","udp"]' >/dev/null

# 首次启动失败不留站点。重复准备不能替换项目密钥和凭据。
sed -i 's/^DOMAIN=$/DOMAIN=dl.example.com/; /^COMPOSE_FILE=/d' .env
cp .env "$work/first.env"
echo '[different]' >"$work/host.conf"
printf 'invalid.example.com {\n\tinvalid-directive\n}\n' >"$work/caddy/sites/other.caddy"
expect_failure install.sh
[[ ! -e $site && ! -e $work/runtime ]]
for scenario in mismatch long failure; do
  python3 "$tests/terminal.py" "$scenario" install.sh
  cmp "$work/first.env" .env
done
[[ ! -e $site ]]
[[ -z $(find data/webui -mindepth 1) ]]
grep -qx 'compose up -d' "$work/calls"
cmp "$work/first.env" .env
mv "$work/caddy/sites/other.caddy" "$work/invalid"

# 停机迁移必须保留旧树、隐藏文件和自定义目标，拒绝覆盖。
mv data "$work/old"
mv .env "$work/old/.env"
old=$work/old
rm -d "$old/webui"
sed -i '/^WEBUI_PASSWORD_HASH=/d' "$old/.env"
# Keep this value literal to verify the script does not source .env.
# shellcheck disable=SC2016
echo 'EXTRA=$(touch evaluated)' >>"$old/.env"
printf 'drive-name=disk\ndrive-dir=/My Files\nupload-log=/config/upload.log\n' >"$old/config/script.conf"
echo 'RCLONE_TRANSFERS=1' >"$old/config/rclone.env"
echo session >"$old/config/aria2.session"
echo partial >"$old/downloads/.file.aria2"
touch "$work/running"
expect_failure migrate.sh
[[ ! -e data && ! -e .env ]]
mv "$work/running" "$work/stopped"
real_mv=$(command -v mv)
export real_mv
cat >"$work/bin/mv" <<'EOF'
#!/usr/bin/env bash
if [[ ${!#} == .env && -e $work/migration-write-error ]]; then exit 1; fi
exec "$real_mv" "$@"
EOF
chmod +x "$work/bin/mv"
touch "$work/migration-write-error"
expect_failure migrate.sh
[[ ! -e data && ! -e .env ]]
mv "$work/migration-write-error" "$work/migration-recovered"
bash migrate.sh >>"$work/out"
expect_failure migrate.sh
expect_failure install.sh
cmp "$old/.env" .env
expect_failure upgrade.sh
python3 "$tests/terminal.py" upgrade upgrade.sh
diff -q <(grep -vE '^(DOMAIN|WEBUI_PASSWORD_HASH)=' .env) <(grep -v '^DOMAIN=' "$old/.env")
for path in config/{rclone.conf,rclone.env,aria2.session} downloads/.file.aria2; do
  cmp "$old/$path" "data/$path"
done
grep -qx 'upload-log=/config/upload.log' "$old/config/script.conf"
head -n 2 "$old/config/script.conf" | cmp - data/config/script.conf
[[ ! -e evaluated && $(head -n 1 "$site") == 'dl.example.com {' ]]
if grep -Fqf <(sed -n 's/^ARIA2_RPC_SECRET=//p' .env) "$work/out"; then exit 1; fi

# 使用 Caddy 实际的执行顺序检查全站认证、来源检查、启动文件和两个上游。
caddy adapt --config "$work/caddy/Caddyfile" 2>/dev/null | jq -e '
  [.. | objects | .handler? // empty] as $handlers |
  ($handlers | index("authentication")) as $auth |
  ($auth != null and $auth < ($handlers | index("file_server")) and $auth < ($handlers | index("reverse_proxy"))) and
  ([.. | objects | .http_basic? // empty] | length == 1 and .[0].accounts[0].username == "admin" and
    .[0].hash.algorithm == "bcrypt") and
  ([.. | objects | .["Cache-Control"]? // empty] | any(.[] | contains("no-store"))) and
  ([.. | objects | .["Cross-Origin-Resource-Policy"]? // empty] | any(. == ["same-origin"])) and
  ([.. | objects | .["Referrer-Policy"]? // empty] | any(. == ["no-referrer"])) and
  ([.. | objects | .Origin? // empty] | any(. == ["https://dl.example.com"])) and
  ([.. | objects | .["X-Ariang-Bootstrap"]? // empty] | any(. == ["1"])) and
  ([.. | objects | select(.match?[0].path? == ["/webui.json"]) | .. | .handler? // empty] ==
    ["subroute","static_response","file_server"]) and
  ([.. | objects | select(.match?[0].path? == ["/jsonrpc"]) | .. | .handler? // empty] ==
    ["subroute","static_response","reverse_proxy"]) and
  ([.. | objects | select(.handler? == "reverse_proxy")] | length == 2 and
    all(.[]; .headers.request.delete | sort == ["Authorization","Cookie"])) and
  ([.. | objects | .dial? // empty] == ["127.0.0.1:8141","127.0.0.1:8140"]) and
  ([.. | objects | select(.match?[0].path? == ["/jsonrpc"]) | .. | .dial? // empty] == ["127.0.0.1:8141"])
' >/dev/null
assert_assets() {
  local -a dirs=(data/webui/site.*)
  [[ ${#dirs[@]} == 1 ]]
  local dir=${dirs[0]}
  [[ $(stat -c %a "$site") == 640 && $(stat -c %a "$dir") == 750 && $(stat -c %a "$dir/webui.json") == 640 ]]
  [[ $(stat -c %a data/config) == 700 && $(stat -c %a .env) == 600 ]]
  grep -Fq "root $PWD/$dir" "$site"
  grep -Fq '<script src="/webui.js"></script></body>' "$dir/index.html"
  if grep -q ng-app "$dir/index.html"; then exit 1; fi
  cmp webui.js "$dir/webui.js"
  jq -e '.domain == "dl.example.com" and (.secret | length > 0)' "$dir/webui.json" >/dev/null
  jq -r .secret "$dir/webui.json" | cmp - "$work/runtime"
  if grep -Fqf "$work/runtime" "$work/out" "$work/calls" "$site" "$dir/index.html" "$dir/webui.js"; then exit 1; fi
}
assert_assets
cp .env "$work/existing.env"
setsid --wait bash upgrade.sh >>"$work/out" 2>&1
cmp .env "$work/existing.env"
assert_assets

# 密码更新失败（验证、重载和最后写入 .env）均回退到同一套站点和启动文件。
cp "$site" "$work/previous"
touch "$work/invalid-html"
expect_failure upgrade.sh --site-only
rm "$work/invalid-html"
for scenario in validation reload-error migration-write-error; do
  if [[ $scenario == validation ]]; then
    cp "$work/invalid" "$work/caddy/sites/other.caddy"
  else
    touch "$work/$scenario"
  fi
  python3 "$tests/terminal.py" failure upgrade.sh --reset-password
  cmp "$work/previous" "$site"
  cmp .env "$work/existing.env"
  assert_assets
  rm -f "$work/$scenario" "$work/caddy/sites/other.caddy"
done
python3 "$tests/terminal.py" reset upgrade.sh --reset-password
diff -q <(grep -v '^WEBUI_PASSWORD_HASH=' .env) <(grep -v '^WEBUI_PASSWORD_HASH=' "$work/existing.env")
if cmp -s .env "$work/existing.env"; then exit 1; fi
assert_assets

# 站点更新失败不应留下坏文件或破坏其他站点。
cp "$site" "$work/previous"
reloads=$(grep -cx reload "$work/calls")
sed -i 's/^DOMAIN=.*/DOMAIN=bad.example.com {/' .env
expect_failure upgrade.sh --site-only
sed -i 's/^DOMAIN=.*/DOMAIN=new.example.com/' .env
mv "$work/invalid" "$work/caddy/sites/other.caddy"
expect_failure upgrade.sh --site-only
cmp "$work/previous" "$site"
[[ $(grep -cx reload "$work/calls") == "$reloads" ]]
mv "$work/caddy/sites/other.caddy" "$work/invalid"
touch "$work/reload-error"
expect_failure upgrade.sh --site-only
cmp "$work/previous" "$site"
expect_failure uninstall.sh
cmp "$work/previous" "$site"
mv "$work/reload-error" "$work/recovered"
bash uninstall.sh >>"$work/out" 2>&1
[[ ! -e $site && -f .env && -s data/downloads/.file.aria2 ]]
[[ -z $(find data/webui -mindepth 1) ]]
[[ $(cat "$work/caddy/Caddyfile") == 'import sites/*.caddy' ]]

# 新克隆直接安装。也可用事先填写的域名、单引号哈希和已有凭据无人值守安装。
mv "$old" "$work/archived"
mv data "$work/saved"
mv .env "$work/saved.env"
# 模拟没有宿主机 rclone 的旧用户。命令白名单中保留容器替身。
mkdir "$work/no-rclone"
for cmd in bash dirname flock install chmod grep mktemp sed openssl rm mv mkdir id cat docker; do
  ln -s "$(command -v "$cmd")" "$work/no-rclone/$cmd"
done
printf '[legacy]\n' >"$HOME/.rclone.conf"
setsid --wait env PATH="$work/no-rclone" bash install.sh --prepare >>"$work/out" 2>&1
cmp "$HOME/.rclone.conf" data/config/rclone.conf
grep -qx 'drive-name=legacy' data/config/script.conf
mv data "$work/legacy-host"
mv .env "$work/legacy-host.env"
printf '[only]\n' >"$work/host.conf"
setsid --wait bash install.sh --prepare >>"$work/out" 2>&1
grep -qx 'drive-name=only' data/config/script.conf
grep -qx 'only:RemoteDownloads' "$work/calls"
mv data "$work/only"
mv .env "$work/only.env"
printf '[o]\n' >"$work/host.conf"
python3 "$tests/terminal.py" install install.sh
assert_assets
cp .env "$work/installed.env"
setsid --wait bash install.sh >>"$work/out" 2>&1
cmp .env "$work/installed.env"
assert_assets
sed -i 's/^WEBUI_PASSWORD_HASH=.*/WEBUI_PASSWORD_HASH=invalid/' .env
expect_failure upgrade.sh --site-only
cp "$work/installed.env" .env
echo 'WEBUI_PASSWORD_HASH=' >>.env
expect_failure upgrade.sh --site-only
cp "$work/installed.env" .env
sed -i 's/^ARIA2_RPC_SECRET=.*/ARIA2_RPC_SECRET=changed/' .env
expect_failure upgrade.sh --site-only
expect_failure upgrade.sh
assert_assets

# 明确下线后才轮换 RPC 凭据。即使包含 JSON 特殊字符也必须逐字编码。
bash uninstall.sh >>"$work/out" 2>&1
sed -i '/^ARIA2_RPC_SECRET=/d' .env
{
  printf "ARIA2_RPC_SECRET='test\"<"
  openssl rand -hex 32 | tr -d '\n'
  printf ">'\n"
} >>.env
setsid --wait bash upgrade.sh >>"$work/out" 2>&1
assert_assets
sed -n "s/^ARIA2_RPC_SECRET='\\(.*\\)'$/\\1/p" .env | cmp - "$work/runtime"

# 项目配置存在但没有 remote 时不能回退到宿主机。配置菜单也要用控制终端。
bash uninstall.sh >>"$work/out" 2>&1
mv data "$work/rotated"
mv .env "$work/rotated.env"
mkdir -p data/config
echo '# keep' >data/config/rclone.conf
expect_failure install.sh --prepare
python3 "$tests/terminal.py" config -c 'printf "ignored\n" | bash install.sh'
grep -qx '# keep' data/config/rclone.conf
grep -qx 'drive-name=cloud' data/config/script.conf
grep -qx 'cloud:RemoteDownloads' "$work/calls"
[[ $(grep -cx config "$work/calls") == 1 ]]
assert_assets
if grep -Fqf "$work/oauth" "$work/out" "$work/calls" "$site" .env data/config/script.conf; then exit 1; fi
echo "离线部署测试通过。"
