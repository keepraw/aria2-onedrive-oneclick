#!/usr/bin/env bash
# 在临时目录中真实解析 Caddy 和 systemd 配置，模拟提权、服务管理和云端。
set -euo pipefail
umask 022
cd -- "$(dirname -- "$0")/.."
for file in *.sh tests/*.sh; do bash -n "$file"; done
tests=$PWD/tests
bash "$tests/bootstrap.sh"
systemd-analyze verify "$PWD/keepraw-download.service"
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
export work HOME=$work
export XDG_CONFIG_HOME=$work/xdg/config XDG_DATA_HOME=$work/xdg/data
unset ARIA2_RPC_SECRET RCLONE_CONFIG
mkdir -p "$work"/{opt/keepraw-download,bin,caddy/sites}
cp -- *.sh keepraw-download.service .env.example webui.js "$work/opt/keepraw-download/"
cd "$work/opt/keepraw-download"
old=$work/opt/aria2-onedrive
previous=$work/opt/aria2-onedrive-oneclick
echo 'import sites/*.caddy' >"$work/caddy/Caddyfile"
site=$work/caddy/sites/keepraw-download.caddy
unit=$work/keepraw-download.service
mkdir "$work/ui"
printf '%s\n' '<html ng-app="ariaNg"><body><script src="js/aria-ng-test.js"></script></body></html>' >"$work/ui/index.html"
python3 -m zipfile -c "$work/ui.zip" "$work/ui/index.html"
digest=$(sha256sum "$work/ui.zip")
sed -i -e "s|^parent=/opt$|parent=$work/opt|" -e "s|^caddy_dir=/etc/caddy$|caddy_dir=$work/caddy|" \
  -e "s|^caddy_user=caddy$|caddy_user=$(id -gn)|" -e "s|^unit=.*|unit=$unit|" \
  -e "s|checksum=[a-f0-9]*$|checksum=${digest%% *}|" lib.sh

cat >"$work/bin/sudo" <<'EOF'
#!/usr/bin/env bash
set -eu
case $1 in
  runuser) exec "$@" ;;
  cp|mv|cmp|rm|mktemp|test|install|head|awk)
    [[ $* == *"$work/"* && $* != *'/etc/'* ]]
    exec "$@" ;;
  caddy|systemctl) exec "$@" ;;
  *) exit 1 ;;
esac
EOF
cat >"$work/bin/runuser" <<'EOF'
#!/usr/bin/env bash
[[ $* == "-u $(id -gn) -- test -r $work/opt/keepraw-download/data/webui/"* && -r $6 ]]
EOF
cat >"$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
if [[ $3 == https://github.com/mayswind/AriaNg/releases/* ]]; then
  [[ $4 == -o ]]
  if [[ -e $work/bad-hash ]]; then echo invalid >"$5"; else cp "$work/ui.zip" "$5"; fi
else
  [[ ${!#} == http://127.0.0.1:8141/jsonrpc ]]
  jq -e --rawfile expected "$work/runtime" '.params[0] == "token:"+($expected | rtrimstr("\n")) and .method=="aria2.getVersion"' >/dev/null
  echo '{"id":"keepraw","result":{"version":"test"}}'
fi
EOF
cat >"$work/bin/ss" <<'EOF'
#!/usr/bin/env bash
[[ $* == '-H -ltn sport = :814'* ]] || exit 1
if [[ -e $work/listener && $* == *8141 || -e $work/published && $* == *8140 ]]; then echo LISTEN; fi
EOF
cat >"$work/bin/rclone" <<'EOF'
#!/usr/bin/env bash
set -eu
if [[ $* == 'config file' ]]; then
  [[ ! -e $work/no-host ]] || exit 1
  echo "$work/host.conf"
  exit
fi
[[ $1 == --config && $2 == "$PWD/data/config/rclone.conf" ]]
shift 2
case $1 in
  listremotes)
    cat "$work/oauth" >&2
    sed -n 's/^\[\(.*\)\]$/\1:/p' data/config/rclone.conf ;;
  config)
    [[ -t 0 && -t 1 && -t 2 ]]
    read -r -p '模拟 rclone config：' name
    [[ $name == cloud ]]
    printf '[%s]\ntoken = %s\n' "$name" "$(cat "$work/oauth")" >>data/config/rclone.conf
    echo config >>"$work/calls" ;;
  lsd|mkdir)
    cat "$work/oauth" >&2
    [[ ! -e $work/auth-error ]]
    echo "${!#}" >>"$work/calls" ;;
  *) exit 1 ;;
esac
EOF
cat >"$work/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
set -eu
case $* in
  'reload caddy')
    echo reload >>"$work/calls"
    [[ ! -e $work/reload-error ]] ;;
  'show -p FragmentPath --value keepraw-download.service')
    if [[ -e $work/conflict ]]; then echo /usr/lib/systemd/system/keepraw-download.service; fi ;;
  'is-active --quiet keepraw-download.service') [[ -e $work/active ]] ;;
  'disable --now keepraw-download.service') rm -f "$work/active" ;;
  'restart keepraw-download.service')
    [[ ! -e $work/start-error ]]
    touch "$work/active"
    sed -n "s/^ARIA2_RPC_SECRET=//p" .env | sed "s/^'//;s/'$//" >"$work/runtime" ;;
  'daemon-reload'|'enable keepraw-download.service') ;;
  *) exit 1 ;;
esac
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

grep -Eq '^ARIA2_RPC_SECRET=[0-9a-f]{64}$' .env
[[ $(stat -c %a .env) == 600 ]]
grep -Fxq BT_ENABLED=false .env
grep -Fxq 'SocketBindDeny=ipv4:tcp:6888' keepraw-download.service
grep -Fxq 'SocketBindDeny=ipv4:udp:6888' keepraw-download.service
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
[[ ! -e $site && ! -e data/webui && ! -e $work/runtime ]]
grep -q '无法确认域名空闲' "$work/out"
cmp "$work/first.env" .env
mv "$work/caddy/sites/other.caddy" "$work/invalid"

# 停机迁移必须保留旧树、隐藏文件和自定义目标，拒绝覆盖。
mv data "$old"
mv .env "$old/.env"
sed -i '/^WEBUI_PASSWORD_HASH=/d' "$old/.env"
# Keep this value literal to verify the script does not source .env.
# shellcheck disable=SC2016
echo 'EXTRA=$(touch evaluated)' >>"$old/.env"
printf 'drive-name=disk\ndrive-dir=/My Files\nupload-log=/config/upload.log\n' >"$old/config/script.conf"
echo 'RCLONE_TRANSFERS=1' >"$old/config/rclone.env"
echo session >"$old/config/aria2.session"
echo partial >"$old/downloads/.file.aria2"
chmod 4755 "$old/downloads/.file.aria2"
for blocker in conflict listener published; do
  touch "$work/$blocker"
  expect_failure migrate.sh
  [[ ! -e data && ! -e .env ]]
  rm "$work/$blocker"
done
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
for blocker in bad-hash start-error; do
  touch "$work/$blocker"
  python3 "$tests/terminal.py" failure upgrade.sh
  [[ ! -e $site && ! -e $unit && ! -e $work/active ]]
  rm "$work/$blocker"
done
python3 "$tests/terminal.py" upgrade upgrade.sh
diff -q <(grep -vE '^(DOMAIN|WEBUI_PASSWORD_HASH)=' .env) <(grep -v '^DOMAIN=' "$old/.env")
for path in config/{rclone.conf,aria2.session} downloads/.file.aria2; do
  cmp "$old/$path" "data/$path"
done
[[ ! -u data/downloads/.file.aria2 && -u $old/downloads/.file.aria2 ]]
grep -qx 'upload-log=/config/upload.log' "$old/config/script.conf"
head -n 2 "$old/config/script.conf" | cmp - data/config/script.conf
[[ ! -e evaluated && $(head -n 1 "$site") == '# Managed by keepraw-download (native)' ]]
grep -Fxq 'dl.example.com {' "$site"
if grep -Fqf <(sed -n 's/^ARIA2_RPC_SECRET=//p' .env) "$work/out"; then exit 1; fi

# 使用 Caddy 实际的执行顺序检查全站认证、来源检查、启动文件和两个上游。
caddy adapt --config "$work/caddy/Caddyfile" 2>/dev/null | jq -e '
  [.. | objects | select(.match?[0].host? == ["dl.example.com"]) | .. | .handler? // empty] as $handlers |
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

grep -Fxq "User=$(id -un)" "$unit"
grep -q '^SocketBindDeny=' "$unit"
grep -q 'bind 127.0.0.1' "$site"
[[ ! -e data/config/rclone.env ]]
# 模拟已合并版本的部署。旧站点引用旧目录，WebUI 已有密码，BT 已启用。
previous_site=$work/caddy/sites/aria2-onedrive-oneclick.caddy
disabled=$previous_site.disabled-keepraw-download
mv "$site" "$work/template"
rm "$unit" "$work/active"
sed -i "/^BT_ENABLED=/d" .env
mkdir "$previous"
mv .env data "$previous/"
sed "1d;s|$PWD/data/|$previous/data/|g" "$work/template" >"$previous_site"
sed -i 's|^TZ=.*|TZ=Asia/Tokyo|' "$previous/.env"
sed -i '/^TZ=/a COMPOSE_FILE=compose.yaml:compose.bt.yaml' "$previous/.env"
echo keep >"$previous/data/.settings"
echo keep >"$previous/data/config/aria2.conf"
printf 'https://example.com/downloads/foo\n dir=/downloads/sub folder\n' >"$previous/data/config/aria2.session"
cp "$previous_site" "$work/rollback.caddy"
tar -C "$previous" -cpf "$work/rollback.tar" .env data
cp "$work/calls" "$work/before"
mv "$old" "$work/archived"
expect_failure install.sh --prepare
expect_failure migrate.sh
cmp "$work/rollback.caddy" "$previous_site"
[[ ! -e data && ! -e .env && ! -e $site ]]
mv "$previous_site" "$disabled"
mv "$work/archived" "$old"
expect_failure migrate.sh
grep -q '发现两个旧目录' "$work/out"
expect_failure migrate.sh other
ln -s "$work/missing" .env
expect_failure migrate.sh aria2-onedrive-oneclick
[[ -L .env && ! -e data ]]
rm .env
mkdir data
expect_failure migrate.sh aria2-onedrive-oneclick
rmdir data
echo 'other.example.com {}' >"$site"
expect_failure migrate.sh aria2-onedrive-oneclick
grep -qx 'other.example.com {}' "$site"
rm "$site"
mv "$previous/data" "$work/linked"
ln -s "$work/linked" "$previous/data"
expect_failure migrate.sh aria2-onedrive-oneclick
rm "$previous/data"
mv "$work/linked" "$previous/data"
bash migrate.sh aria2-onedrive-oneclick >>"$work/out"
grep -Fxq BT_ENABLED=true .env
grep -Fxq TZ=Asia/Tokyo .env
grep -Fxq 'https://example.com/downloads/foo' data/config/aria2.session
grep -Fxq " dir=$PWD/data/downloads/sub folder" data/config/aria2.session
[[ ! -e data/config/aria2.conf && ! -e data/webui && ! -e $site && ! -e evaluated ]]
cp .env "$work/migrated.env"
expect_failure migrate.sh aria2-onedrive-oneclick
expect_failure install.sh
for blocker in conflict published listener; do
  touch "$work/$blocker"
  expect_failure upgrade.sh
  rm "$work/$blocker"
done
echo BT_ENABLED=wrong >>.env
expect_failure upgrade.sh
cp "$work/migrated.env" .env
cp "$disabled" "$previous_site"
expect_failure upgrade.sh
expect_failure upgrade.sh --site-only
mv "$previous_site" "$work/caddy/sites/renamed.caddy"
expect_failure upgrade.sh
mv "$work/caddy/sites/renamed.caddy" "$site"
expect_failure upgrade.sh
expect_failure uninstall.sh
cmp "$work/rollback.caddy" "$site"
rm "$site"
cmp "$work/before" "$work/calls"

# 新站点首次重载失败时应能单独恢复旧站点和原启动文件，再下线重试。
touch "$work/reload-error"
expect_failure upgrade.sh
rm "$work/reload-error"
[[ ! -e $site && ! -e $previous_site && -z $(find data/webui -mindepth 1) ]]
cmp "$work/migrated.env" .env
bash uninstall.sh >>"$work/out" 2>&1
mv "$disabled" "$previous_site"
cmp "$work/rollback.caddy" "$previous_site"
caddy validate --config "$work/caddy/Caddyfile" >>"$work/out" 2>&1
systemctl reload caddy
tar -C "$previous" -df "$work/rollback.tar"
mv "$previous_site" "$disabled"
setsid --wait bash upgrade.sh >>"$work/out" 2>&1
assert_assets
cmp "$work/migrated.env" .env
diff -qr "$previous/data/downloads" data/downloads
tar -C "$previous" -df "$work/rollback.tar"
if grep -q '^SocketBindDeny=' "$unit"; then exit 1; fi
sed -n 's/^ARIA2_RPC_SECRET=//p' "$previous/.env" | cmp - "$work/runtime"
sed -n "s/^WEBUI_PASSWORD_HASH='\\(.*\\)'$/\\1/p" "$previous/.env" >"$work/hash"
[[ -s $work/hash && ! -e $previous_site ]]
grep -Fqf "$work/hash" "$site"
if grep -Fqf "$work/hash" "$work/out" "$work/calls" || grep -Fq "$previous/" "$site"; then exit 1; fi
echo '# not ours' >"$unit"
expect_failure upgrade.sh
expect_failure uninstall.sh
cp keepraw-download.service "$unit"
sed -i "s/^User=.*/User=$(id -un)/" "$unit"
cp .env "$work/existing.env"
setsid --wait bash upgrade.sh >>"$work/out" 2>&1
cmp .env "$work/existing.env"
assert_assets

# 密码更新失败（验证、重载和最后写入 .env）均回退到同一套站点和启动文件。
cp "$site" "$work/previous"
rm data/AriaNg.zip; touch "$work/bad-hash"
expect_failure upgrade.sh --site-only
rm "$work/bad-hash"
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
mv "$previous" "$work/archived-previous"
[[ ! -e $work/active && ! -e $unit ]]
mv data "$work/saved"
mv .env "$work/saved.env"
touch "$work/no-host"
printf '[legacy]\n' >"$HOME/.rclone.conf"
setsid --wait bash install.sh --prepare >>"$work/out" 2>&1
cmp "$HOME/.rclone.conf" data/config/rclone.conf
grep -qx 'drive-name=legacy' data/config/script.conf
mv data "$work/legacy-host"
mv .env "$work/legacy-host.env"
rm "$work/no-host"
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
expect_failure install.sh
cmp .env "$work/installed.env"
assert_assets
sed -i 's/^WEBUI_PASSWORD_HASH=.*/WEBUI_PASSWORD_HASH=invalid/' .env
expect_failure upgrade.sh --site-only
cp "$work/installed.env" .env
echo 'WEBUI_PASSWORD_HASH=' >>.env
expect_failure upgrade.sh --site-only
cp "$work/installed.env" .env
bash uninstall.sh >>"$work/out" 2>&1
setsid --wait bash install.sh >>"$work/out" 2>&1
cmp .env "$work/installed.env"
assert_assets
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
# 同名 Compose 部署迁移。来源目录保持不变。
bash uninstall.sh >>"$work/out" 2>&1
source_dir=$work/opt/keepraw-download-docker
mkdir "$source_dir"
mv data .env "$source_dir/"
ln -s "$work/oauth" "$source_dir/data/downloads/link"
expect_failure migrate.sh keepraw-download-docker
rm "$source_dir/data/downloads/link"
bash migrate.sh keepraw-download-docker >>"$work/out"
cmp "$source_dir/data/config/rclone.conf" data/config/rclone.conf
[[ ! -e $unit && ! -e $site ]]
# 只在临时副本模拟 root 身份。即便测试机装有 sudo，以下步骤也不得调用。
# shellcheck disable=SC2016
sed -i 's/\bEUID\b/0/g;s/$(id -un)/root/g' lib.sh
cat >"$work/bin/sudo" <<'EOF'
#!/bin/bash
touch "$work/sudo-called"
exit 1
EOF
bash upgrade.sh >>"$work/out" 2>&1
grep -Fxq User=root "$unit"
assert_assets
bash uninstall.sh >>"$work/out" 2>&1
[[ ! -e $work/sudo-called && ! -e $unit && ! -e $site ]]
echo "离线部署测试通过。"
