#!/usr/bin/env bash
# 一次性离线复制。停机、冷备份和撤下旧站点的步骤见 DEPLOY.md。
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# -le 1 ]] || fail "请运行 bash migrate.sh [aria2-onedrive | aria2-onedrive-oneclick]。"
require_project
lock_project
[[ ! -e .env && ! -L .env && ! -e data && ! -L data ]] ||
  fail "目标 .env 或 data 已存在，拒绝覆盖或合并。"

# 上次迁移留下的旧目录可能仍在。不能按时间、目录顺序猜测哪份数据在用。
source_dir=''
for name in "${old_projects[@]}"; do
  if [[ $# == 0 || $1 == "$name" ]] && [[ -e $parent/$name || -L $parent/$name ]]; then
    [[ -z $source_dir ]] || fail "发现两个旧目录。请核实数据来源，指定 bash migrate.sh aria2-onedrive 或 bash migrate.sh aria2-onedrive-oneclick。"
    source_dir=$parent/$name
  fi
done
[[ -d $source_dir && ! -L $source_dir ]] ||
  fail "请检查迁移来源，只支持 $parent/aria2-onedrive 或 $parent/aria2-onedrive-oneclick 的真实目录。"
exec 8<"$source_dir"
flock -n 8 || fail "旧目录已有管理脚本正在运行。"
check_old_projects migrate
check_target new

src=$source_dir
if [[ $source_dir == "$parent/aria2-onedrive-oneclick" ]]; then src=$source_dir/data; fi
for path in "$src" "$src/config" "$src/downloads"; do
  [[ -d $path && ! -L $path ]] || fail "请检查旧目录 $path，不能使用软链接。"
done
for path in "$source_dir/.env" "$src/config/rclone.conf" "$src/config/script.conf"; do
  [[ -f $path && -s $path && ! -L $path ]] || fail "请检查 $path，必须为非空普通文件。"
done
for path in "$src"/config/{rclone.env,aria2.conf,aria2.session}; do
  [[ ! -L $path ]] || fail "请检查 $path，不能使用软链接。"
done

stage=$(mktemp -d .migration.XXXXXXXX)
trap 'rm -r -- "$stage"' EXIT
install -m 600 "$source_dir/.env" "$stage/.env"
mkdir "$stage/data"
if [[ $src == "$source_dir" ]]; then
  cp -a "$src/config" "$src/downloads" "$stage/data/"
  # 仅最早的安装器会额外写入这份日志。上游钩子已输出到标准输出。
  sed -i '\|^upload-log=/config/upload\.log$|d' "$stage/data/config/script.conf"
else
  # webui/ 含旧密钥副本，旧站点回退仍需原件。新站点由 upgrade.sh 生成。
  shopt -s dotglob
  for path in "$src"/*; do
    if [[ $path != "$src/webui" ]]; then cp -a -- "$path" "$stage/data/"; fi
  done
fi
chmod 700 "$stage"/data/{config,downloads}
chmod 600 "$stage"/data/config/{rclone.conf,script.conf}

# 大文件复制期间可能有人重启旧项目或写入目标。拒绝覆盖，包括空目录。
check_old_projects migrate
check_target new
mv -nT "$stage/data" data
[[ ! -e $stage/data ]] || fail "目标 data 已出现，未覆盖。"
if ! mv -nT "$stage/.env" .env || [[ -e $stage/.env ]]; then
  mv -T data "$stage/data" || fail "无法撤回 data/。旧目录完整，请先检查新目录再重试。"
  fail "无法写入 .env，已撤回数据副本，请检查目标后重试。"
fi
echo "已从 $source_dir 复制数据，尚未启动。请按 DEPLOY.md 核对 .env 和 data/config/script.conf，再运行 bash upgrade.sh。"
