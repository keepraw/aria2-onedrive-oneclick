#!/usr/bin/env bash
# 旧原生 root 实例停机后切换到已有账号。原数据和旧授权只留给 root 回退。
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh
[[ $# == 1 || $# == 2 ]] || fail "请运行 bash migrate-user.sh 普通账号 [远端名]。"
(( EUID == 0 )) || fail "请用 root 在 $base 运行 bash migrate-user.sh 普通账号 [远端名]。"
require_project
lock_project
check_data_paths
check_target migrate
read_settings
read_account legacy
[[ $run_user == root && -s $config/rclone.conf && ! -e $config/aria2.conf ]] ||
  fail "仅支持已下线、使用项目授权的旧版 root 原生实例。"
check_storage
ensure_dependencies
exec 8<"$config"
flock -n 8 || fail "下载服务仍在运行，请先停机备份并下线。"
read_remote
run_user=$1
validate_account
if [[ $# == 2 ]]; then remote=$2; fi
remote_as_user verify user "$remote"

# 仅在 root 私有目录内复制，保留未完成的 .aria2 文件，不转交旧配置或钩子。
special=$(find data/downloads ! -type f ! -type d -print -quit)
[[ -z $special ]] || fail "下载目录含链接或特殊文件，拒绝迁移。"
backup=$(mktemp -d .migration.XXXXXXXX)
stage=$backup/new
mkdir -p "$stage/data/config"
rollback() {
  if [[ -d $backup/data ]]; then
    if [[ -d data ]]; then mv -T data "$stage/data"; fi
    mv -T "$backup/data" data
  fi
  if [[ -f $backup/.env ]]; then mv -T "$backup/.env" .env; fi
  rm -r -- "$stage"
  rmdir "$backup"
}
trap rollback EXIT
sed -E '/^(RUN_USER|RCLONE_MODE)=/d' .env >"$stage/.env"
printf '\nRUN_USER=%s\nRCLONE_MODE=user\n' "$run_user" >>"$stage/.env"
printf 'drive-name=%s\ndrive-dir=%s\n' "$remote" "$drive_dir" >"$stage/$config/script.conf"
if [[ -f $config/aria2.session ]]; then install -m 600 "$config/aria2.session" "$stage/$config/"; fi
if [[ -f data/AriaNg.zip ]]; then install -m 600 data/AriaNg.zip "$stage/data/"; fi
cp -R --preserve=timestamps --no-preserve=mode -- data/downloads "$stage/data/"
chmod 700 "$stage/data/downloads"
chown -R "$run_user:" "$stage/$config" "$stage/data/downloads"
check_target migrate
mv -T .env "$backup/.env"
mv -T data "$backup/data"
mv -T "$stage/data" data
mv -T "$stage/.env" .env
trap - EXIT
rmdir "$stage"
echo "原 .env 和 data 已保留在 $base/$backup。请核对目标并运行 bash upgrade.sh 启动。"
