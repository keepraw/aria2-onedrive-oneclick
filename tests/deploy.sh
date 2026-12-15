#!/usr/bin/env bash
# 使用真实 Compose 和 Caddy 解析配置。容器、远端和 systemd 操作全部模拟。
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
for file in *.sh tests/*.sh; do bash -n "$file"; done

work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
export work HOME=$work DOCKER_CONFIG=$work/docker DOCKER_HOST=unix://$work/no-daemon
export XDG_CONFIG_HOME=$work/xdg/config XDG_DATA_HOME=$work/xdg/data
unset COMPOSE_FILE COMPOSE_PROJECT_NAME ARIA2_RPC_SECRET DOCKER_CONTEXT
mkdir -p "$work"/{project,bin,docker,caddy/sites}
cp -- *.sh compose*.yaml .env.example "$work/project/"
cd "$work/project"
echo 'import sites/*.caddy' >"$work/caddy/Caddyfile"
site=$work/caddy/sites/aria2-onedrive-oneclick.caddy

# 只替换临时副本的宿主机路径和 root 检查。
cat >>lib.sh <<'EOF'
base=$work/project
legacy=$work/old
caddy_dir=$work/caddy
require_project() { [[ $PWD == "$base" ]]; }
EOF
real_docker=$(command -v docker)
export real_docker
cat >"$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$1 $2" in
  'compose config') exec "$real_docker" "$@" ;;
  'compose pull'|'compose up'|'compose down') echo "$*" >>"$work/calls" ;;
  'ps -aq') if [[ -e $work/running ]]; then echo old; fi ;;
  'run --rm')
    [[ $* == *"rclone/rclone@sha256:"* ]]
    case " $* " in
      *' listremotes '*) sed -n 's/^\[\(.*\)\]$/\1:/p' data/config/rclone.conf ;;
      *' lsd -- o: '*|*' mkdir -- o:RemoteDownloads '*) echo "${!#}" >>"$work/calls" ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
EOF
cat >"$work/bin/rclone" <<'EOF'
#!/usr/bin/env bash
[[ $* == 'config file' ]] && echo "$work/host.conf"
EOF
cat >"$work/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
[[ $* == 'reload caddy' ]] || exit 1
echo reload >>"$work/calls"
[[ ! -e $work/reload-error ]]
EOF
chmod +x "$work"/bin/*
export PATH=$work/bin:$PATH

expect_failure() {
  if bash "$@" >>"$work/out" 2>&1; then echo "意外成功 $*" >&2; exit 1; fi
}

# 首次安装复用宿主机凭据，生成密钥。默认和显式 BT 映射均由 Compose 实际合并。
printf '[disk]\n[o]\n' >"$work/host.conf"
cp .env.example .env
expect_failure upgrade.sh
bash install.sh --prepare >>"$work/out"
cmp "$work/host.conf" data/config/rclone.conf
grep -qx 'drive-name=o' data/config/script.conf
grep -qx 'o:RemoteDownloads' "$work/calls"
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
[[ ! -e $site ]]
grep -qx 'compose up -d' "$work/calls"
cmp "$work/first.env" .env
mv "$work/caddy/sites/other.caddy" "$work/invalid"

# 停机迁移必须保留旧树、隐藏文件和自定义目标，拒绝覆盖。
mv data "$work/old"
mv .env "$work/old/.env"
old=$work/old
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
bash upgrade.sh >>"$work/out" 2>&1
cmp "$old/.env" .env
for path in config/{rclone.conf,rclone.env,aria2.session} downloads/.file.aria2; do
  cmp "$old/$path" "data/$path"
done
grep -qx 'upload-log=/config/upload.log' "$old/config/script.conf"
head -n 2 "$old/config/script.conf" | cmp - data/config/script.conf
[[ ! -e evaluated && $(head -n 1 "$site") == 'dl.example.com {' ]]
if grep -Fqf <(sed -n 's/^ARIA2_RPC_SECRET=//p' .env) "$work/out"; then exit 1; fi

# 验证实际路由。站点更新失败不应留下坏文件或破坏其他站点。
caddy adapt --config "$work/caddy/Caddyfile" 2>/dev/null | jq -e '
  [.. | objects | select(.group?) | [.match[0].path[0], (.. | .dial? // empty)]] ==
  [["/jsonrpc","127.0.0.1:8141"],[null,"127.0.0.1:8140"]]' >/dev/null
cp "$site" "$work/previous"
sed -i 's/^DOMAIN=.*/DOMAIN=bad.example.com {/' .env
expect_failure upgrade.sh --site-only
sed -i 's/^DOMAIN=.*/DOMAIN=new.example.com/' .env
mv "$work/invalid" "$work/caddy/sites/other.caddy"
expect_failure upgrade.sh --site-only
cmp "$work/previous" "$site"
[[ $(grep -cx reload "$work/calls") == 1 ]]
mv "$work/caddy/sites/other.caddy" "$work/invalid"
touch "$work/reload-error"
expect_failure upgrade.sh --site-only
cmp "$work/previous" "$site"
expect_failure uninstall.sh
cmp "$work/previous" "$site"
mv "$work/reload-error" "$work/recovered"
bash uninstall.sh >>"$work/out" 2>&1
[[ ! -e $site && -f .env && -s data/downloads/.file.aria2 ]]
[[ $(cat "$work/caddy/Caddyfile") == 'import sites/*.caddy' ]]
echo "离线部署测试通过。"
