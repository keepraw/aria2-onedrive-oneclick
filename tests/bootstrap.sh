#!/usr/bin/env bash
# 用独立命令白名单模拟全新主机。验证脚本本身及 git、安装入口均无提权。
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
sandbox=$(mktemp -d)
trap 'rm -r -- "$sandbox"' EXIT
export sandbox SHELL=/bin/bash
bin=$sandbox/bin
base=$sandbox/opt/keepraw-download
install_command='(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)'
for doc in README.md DEPLOY.md; do
  grep -Fxq "$install_command" "$doc"
done
mkdir -p "$sandbox"/{opt,etc,bin,systemd}
for cmd in bash cat cp flock grep id install mkdir mktemp rm sed sha256sum tr; do
  ln -s "$(command -v "$cmd")" "$bin/$cmd"
done
cat >"$sandbox/etc/os-release" <<'EOF'
ID=debian
VERSION_ID=13
VERSION_CODENAME=trixie
EOF
# shellcheck disable=SC2016
sed -e "s|^parent=.*|parent=$sandbox/opt|" -e "s|^etc=.*|etc=$sandbox/etc|" \
  -e "s|/run/systemd/system|$sandbox/systemd|" -e 's/ EUID != 0/ mock_uid != 0/' \
  bootstrap.sh >"$sandbox/bootstrap.sh"
export mock_uid=1000
cat >"$bin/mock" <<'EOF'
#!/bin/bash
set -eu
case ${0##*/} in
  dpkg) [[ $* == --print-architecture ]]; echo "${arch:-amd64}" ;;
  curl)
    [[ $* == '-fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh' ]]
    if [[ -f $sandbox/download-error ]]; then exit 22; fi
    cat "$sandbox/bootstrap.sh" ;;
  sudo)
    case $1 in
      ss|apt-get|mkdir|cp|install|caddy|systemctl) export admin=1; exec "$@" ;;
      chown) [[ $3 == -- && $4 == "$sandbox/opt/keepraw-download" ]] ;;
      -u) [[ $* == "-u caddy test -x $sandbox/opt" ]] ;;
      *) exit 1 ;;
    esac ;;
  apt-get)
    [[ ! -t 0 && $admin == 1 ]]
    echo "$*" >>"$sandbox/calls"
    case $* in
      update) ;;
      'install -y --no-remove --no-upgrade iproute2') cp "$0" "$sandbox/bin/ss" ;;
      'install -y --no-remove --no-upgrade ca-certificates git jq openssl unzip rclone aria2 acl')
        for cmd in git jq openssl unzip rclone aria2c setfacl; do cp "$0" "$sandbox/bin/$cmd"; done ;;
      'install -y --no-remove --no-upgrade caddy')
        mkdir "$sandbox/etc/caddy"
        cp "$0" "$sandbox/bin/caddy"
        echo ':80 { root * /usr/share/caddy file_server }' >"$sandbox/etc/caddy/Caddyfile" ;;
      *) exit 1 ;;
    esac ;;
  git)
    [[ $* == "clone --branch main --single-branch https://github.com/keepraw/keepraw-download.git "*"/project" ]]
    [[ $GIT_TERMINAL_PROMPT == 0 && ! -t 0 && -z ${admin:-} ]]
    echo clone >>"$sandbox/calls"
    if [[ -f $sandbox/bad-clone ]]; then exit 37; fi
    if [[ -f $sandbox/late-caddy ]]; then
      mkdir "$sandbox/etc/caddy"
      echo 'late.example.com {}' >"$sandbox/etc/caddy/Caddyfile"
    fi
    mkdir -p "${!#}/.git"
    cp "$sandbox/installer" "${!#}/install.sh" ;;
  ss)
    if [[ $* == *8140* ]]; then
      if [[ -f $sandbox/busy ]]; then echo 'LISTEN 0 100 127.0.0.1:8141'; fi
    elif [[ -f $sandbox/foreign ]]; then
      echo 'LISTEN 0 512 *:443 *:* users:(("nginx",pid=45,fd=3))'
    elif [[ -f $sandbox/etc/caddy/Caddyfile ]]; then
      echo 'LISTEN 0 512 *:443 *:* users:(("caddy",pid=42,fd=3))'
    fi ;;
  caddy)
    if [[ $* == version ]]; then echo v2.8.4
    else [[ $* == "validate --config $sandbox/etc/caddy/Caddyfile" ]]; fi ;;
  systemctl)
    case $* in
      'show -p MainPID --value caddy') echo 42 ;;
      'is-active --quiet caddy') ;;
      'enable --now caddy'|'reload caddy') [[ $admin == 1 ]] ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$bin/mock"
for cmd in apt-get dpkg systemctl ss curl sudo; do ln -s mock "$bin/$cmd"; done
cat >"$sandbox/installer" <<'EOF'
set -eu
[[ $# == 0 && -t 0 && -d .git && $PWD == "$sandbox/opt/keepraw-download" && -z ${admin:-} ]]
echo install >>"$sandbox/calls"
if [[ -f $sandbox/interrupt ]]; then echo keep >.env; exit 29; fi
EOF
# PATH is deliberately expanded by the child shell.
# shellcheck disable=SC2016
pipeline='export PATH="$sandbox/bin"; '"$install_command"
run_test() {
  local status=0
  : >"$sandbox/calls"
  script -qec "$pipeline" /dev/null </dev/null >"$sandbox/output" || status=$?
  if [[ $status != "$1" ]] || { [[ -n ${2:-} ]] && ! grep -Fq -- "$2" "$sandbox/output"; }; then
    cat "$sandbox/output" >&2
    echo "管道返回 $status，预期 $1 ${2:-}" >&2
    exit 1
  fi
  if [[ ${3:-} == unchanged ]]; then [[ ! -s $sandbox/calls ]]; fi
  if compgen -G "$sandbox/opt/.keepraw-download-install.*" >/dev/null; then exit 1; fi
}

# 拒绝无终端、旧版、已有数据、主机不兼容及被占用的端口，均不调用 apt 或 git。
touch "$sandbox/download-error"
run_test 22 '' unchanged
rm "$sandbox/download-error"
if setsid --wait bash -c "$pipeline" >"$sandbox/output" 2>&1; then exit 1; fi
grep -q 'TTY' "$sandbox/output"
mock_uid=0 run_test 1 dev unchanged
arch=i386 run_test 1 amd64 unchanged
sed -i 's/13/10/' "$sandbox/etc/os-release"
run_test 1 Debian unchanged
sed -i 's/10/13/' "$sandbox/etc/os-release"
mkdir -p "$sandbox/etc/caddy/sites"
for name in aria2-onedrive aria2-onedrive-oneclick keepraw-download-docker; do
  mkdir "$sandbox/opt/$name"
  run_test 1 migrate.sh unchanged
  rmdir "$sandbox/opt/$name"
  ln -s "$sandbox/missing" "$sandbox/etc/caddy/sites/$name.caddy"
  run_test 1 migrate.sh unchanged
  rm "$sandbox/etc/caddy/sites/$name.caddy"
done
ln -s "$sandbox/missing" "$base"
run_test 1 upgrade.sh unchanged
rm "$base"
touch "$sandbox/etc/caddy/sites/keepraw-download.caddy"
run_test 1 '已存在' unchanged
rm "$sandbox/etc/caddy/sites/keepraw-download.caddy"
echo 'custom.example.com {}' >"$sandbox/etc/caddy/Caddyfile"
run_test 1 '不会改写' unchanged
grep -Fxq 'custom.example.com {}' "$sandbox/etc/caddy/Caddyfile"
mv "$sandbox/etc/caddy" "$sandbox/other"
touch "$sandbox/busy"
run_test 1 8141 unchanged
mv "$sandbox/busy" "$sandbox/foreign"
run_test 1 443 unchanged
rm "$sandbox/foreign"
rm "$bin/ss"
touch "$sandbox/bad-clone"
run_test 37
grep -Fxq 'install -y --no-remove --no-upgrade iproute2' "$sandbox/calls"
grep -Fxq 'install -y --no-remove --no-upgrade ca-certificates git jq openssl unzip rclone aria2 acl' "$sandbox/calls"
[[ ! -e $base && ! -e $sandbox/etc/caddy ]]
mv "$sandbox/bad-clone" "$sandbox/late-caddy"
run_test 1 Caddy
grep -Fxq 'late.example.com {}' "$sandbox/etc/caddy/Caddyfile"
mv "$sandbox/etc/caddy" "$sandbox/late"
rm "$sandbox/late-caddy"
arch=arm64 run_test 0
printf 'clone\nupdate\ninstall -y --no-remove --no-upgrade caddy\ninstall\n' | cmp - "$sandbox/calls"
run_test 1 upgrade.sh unchanged
mv "$base" "$sandbox/first"
printf 'ID=ubuntu\nVERSION_ID=24.04\nVERSION_CODENAME=noble\n' >"$sandbox/etc/os-release"
echo 'other.example.com {}' >"$sandbox/etc/caddy/sites/other.caddy"
touch "$sandbox/foreign"
run_test 1 443 unchanged
mv "$sandbox/foreign" "$sandbox/interrupt"
run_test 29
printf 'clone\ninstall\n' | cmp - "$sandbox/calls"
run_test 1 upgrade.sh unchanged
grep -Fxq keep "$base/.env"
grep -Fxq 'other.example.com {}' "$sandbox/etc/caddy/sites/other.caddy"
grep -Fxq 'import sites/*.caddy' "$sandbox/etc/caddy/Caddyfile"
echo "一键安装入口测试通过。"
