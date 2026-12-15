#!/usr/bin/env bash
# 临时文件系统和命令白名单。网络、apt、ops、Docker、Caddy 及安装脚本均用替身。
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
sandbox=$(mktemp -d)
trap 'rm -r -- "$sandbox"' EXIT
export sandbox SHELL=/bin/bash
unset DOCKER_HOST DOCKER_CONTEXT
bin=$sandbox/bin
base=$sandbox/opt/keepraw-download
install_command='(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)'
for doc in README.md DEPLOY.md; do
  grep -Fxq "$install_command" "$doc"
done
mkdir -p "$sandbox"/{opt,etc,bin,available,systemd}
for cmd in bash cat cp flock grep mkdir mktemp mv rm sed sha256sum; do
  ln -s "$(command -v "$cmd")" "$bin/$cmd"
done
cat >"$sandbox/etc/os-release" <<'EOF'
ID=debian
VERSION_ID=13
VERSION_CODENAME=trixie
EOF
cat >"$sandbox/mock-ops" <<'EOF'
set -eu
[[ ! -t 0 && ! -e $sandbox/etc/caddy ]]
grep -q 'Remove "false"' "$APT_CONFIG"
echo ops >>"$sandbox/calls"
cp "$sandbox/available/"{docker,caddy} "$sandbox/bin/"
mkdir -p "$sandbox/etc/caddy/sites"
echo 'import sites/*.caddy' >"$sandbox/etc/caddy/Caddyfile"
EOF
digest=$(sha256sum "$sandbox/mock-ops")
# Replace the literal variable in the copy only.
# shellcheck disable=SC2016
sed -e "s|^parent=.*|parent=$sandbox/opt|" -e "s|^etc=.*|etc=$sandbox/etc|" \
  -e "s|/run/systemd/system|$sandbox/systemd|" -e "s|/usr/share/keyrings|$sandbox/keyrings|" \
  -e "s|/var/lib/docker|$sandbox/docker-data|" \
  -e "s|^ops_sha256=.*|ops_sha256=${digest%% *}|" -e 's/\$EUID == 0/\$mock_uid == 0/' \
  bootstrap.sh >"$sandbox/bootstrap.sh"
export mock_uid=0
cat >"$bin/mock" <<'EOF'
#!/bin/bash
set -eu
case ${0##*/} in
  dpkg) [[ $* == --print-architecture ]]; echo "${arch:-amd64}" ;;
  curl)
    if [[ $* == '-fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh' ]]; then
      if [[ -f $sandbox/before-rename ]]; then exit 22; fi
      cat "$sandbox/bootstrap.sh"
    else
      [[ $* == "-fsSL https://raw.githubusercontent.com/keepraw/ops/"*"/host/bootstrap.sh -o $sandbox/opt/.keepraw-download-install."*"/ops.sh" ]]
      [[ $2 =~ /ops/[0-9a-f]{40}/host/ ]]
      echo download >>"$sandbox/calls"
      if [[ -f $sandbox/download-error ]]; then exit 22; fi
      cp "$sandbox/mock-ops" "$4"
      if [[ -f $sandbox/bad-hash ]]; then echo '# changed' >>"$4"; fi
      if [[ -f $sandbox/late-caddy ]]; then
        mkdir "$sandbox/etc/caddy"
        echo 'late.example.com {}' >"$sandbox/etc/caddy/Caddyfile"
      fi
    fi ;;
  apt-get)
    [[ ! -t 0 ]]
    echo "$*" >>"$sandbox/calls"
    case $* in
      update) ;;
      'install -y --no-remove --no-upgrade iproute2') cp "$0" "$sandbox/bin/ss" ;;
      'install -y --no-remove --no-upgrade ca-certificates git jq openssl')
        cp "$sandbox/available/"{git,jq,openssl} "$sandbox/bin/" ;;
      *) exit 1 ;;
    esac ;;
  git)
    [[ $* == "clone --branch main --single-branch https://github.com/keepraw/keepraw-download.git $sandbox/opt/.keepraw-download-install."*"/project" ]]
    [[ $GIT_TERMINAL_PROMPT == 0 && ! -t 0 ]]
    echo clone >>"$sandbox/calls"
    if [[ -f $sandbox/bad-clone ]]; then exit 37; fi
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
  caddy) [[ $* == version ]]; echo v2.8.4 ;;
  systemctl)
    case $* in
      'show -p MainPID --value caddy') echo 42 ;;
      'is-active --quiet caddy') ;;
      *) exit 1 ;;
    esac ;;
  docker)
    case $* in
      'context inspect '*) echo unix:///var/run/docker.sock ;;
      'compose version --short') echo 2.32.1 ;;
      'ps -aq --filter label=com.docker.compose.project'*)
        if [[ -f $sandbox/container && $# == 4 && $4 == "$(cat "$sandbox/container")" ]]; then echo stopped; fi ;;
      'ps --format {{.Ports}}') if [[ -f $sandbox/published ]]; then echo '127.0.0.1:8140->6880/tcp'; fi ;;
      *) exit 1 ;;
    esac ;;
  runuser) [[ $* == "-u caddy -- test -x $sandbox/opt" ]] ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$bin/mock"
for cmd in apt-get dpkg systemctl ss curl runuser; do ln -s mock "$bin/$cmd"; done
for cmd in git jq openssl caddy docker; do cp "$bin/mock" "$sandbox/available/$cmd"; done
cat >"$sandbox/installer" <<'EOF'
set -eu
[[ $# == 0 && -t 0 && -d .git && $PWD == "$sandbox/opt/keepraw-download" ]]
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
touch "$sandbox/before-rename"
run_test 22 '' unchanged
rm "$sandbox/before-rename"
if setsid --wait bash -c "$pipeline" >"$sandbox/output" 2>&1; then exit 1; fi
grep -q 'TTY' "$sandbox/output"
mock_uid=1 run_test 1 root unchanged
arch=i386 run_test 1 amd64 unchanged
sed -i 's/13/10/' "$sandbox/etc/os-release"
run_test 1 Debian unchanged
sed -i 's/10/13/' "$sandbox/etc/os-release"
mkdir -p "$sandbox/etc/caddy/sites"
for name in aria2-onedrive aria2-onedrive-oneclick; do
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
mkdir "$sandbox/docker-data"
run_test 1 Docker unchanged
rmdir "$sandbox/docker-data"
touch "$sandbox/busy"
run_test 1 8141 unchanged
mv "$sandbox/busy" "$sandbox/foreign"
run_test 1 443 unchanged
rm "$sandbox/foreign"

rm "$bin/ss"
touch "$sandbox/bad-clone"
run_test 37
grep -Fxq 'install -y --no-remove --no-upgrade iproute2' "$sandbox/calls"
[[ ! -e $base && ! -e $sandbox/etc/caddy ]]
mv "$sandbox/bad-clone" "$sandbox/download-error"
run_test 22
[[ ! -e $base && ! -e $sandbox/etc/caddy ]]
mv "$sandbox/download-error" "$sandbox/bad-hash"
run_test 1 '校验失败'
[[ ! -e $base && ! -e $sandbox/etc/caddy ]]
mv "$sandbox/bad-hash" "$sandbox/late-caddy"
run_test 1 Caddy
grep -Fxq 'late.example.com {}' "$sandbox/etc/caddy/Caddyfile"
printf 'clone\ndownload\n' | cmp - "$sandbox/calls"
mv "$sandbox/etc/caddy" "$sandbox/late"
rm "$sandbox/late-caddy"
arch=arm64 run_test 0
printf 'clone\ndownload\nops\ninstall\n' | cmp - "$sandbox/calls"
run_test 1 upgrade.sh unchanged

# ops 主机只复用。安装失败保留目录、退出码和其他站点，重试不能覆盖。
mv "$base" "$sandbox/first"
printf 'ID=ubuntu\nVERSION_ID=24.04\nVERSION_CODENAME=noble\n' >"$sandbox/etc/os-release"
echo 'other.example.com {}' >"$sandbox/etc/caddy/sites/other.caddy"
for name in aria2-onedrive aria2-onedrive-oneclick keepraw-download; do
  for label in "project=$name" "project.working_dir=$sandbox/opt/$name"; do
    echo "label=com.docker.compose.$label" >"$sandbox/container"
    run_test 1 "$name 相关容器" unchanged
  done
done
mv "$sandbox/container" "$sandbox/published"
run_test 1 Docker unchanged
mv "$sandbox/published" "$sandbox/foreign"
run_test 1 443 unchanged
mv "$sandbox/foreign" "$sandbox/interrupt"
run_test 29
printf 'clone\ninstall\n' | cmp - "$sandbox/calls"
run_test 1 upgrade.sh unchanged
grep -Fxq keep "$base/.env"
grep -Fxq 'other.example.com {}' "$sandbox/etc/caddy/sites/other.caddy"
grep -Fxq 'import sites/*.caddy' "$sandbox/etc/caddy/Caddyfile"
echo "一键安装入口测试通过。"
