#!/usr/bin/env bash
# 一次性离线复制，不启动服务，也不修改旧目录。
set -euo pipefail
cd -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# == 0 ]] || fail "请运行 bash migrate.sh，不带参数。"
require_project
# Serialize migrations in this checkout. A retry still requires an empty target.
exec 9<.
flock -n 9 || fail "此目录已有迁移正在运行。"
[[ ! -e .env && ! -L .env && ! -e data && ! -L data ]] ||
  fail "目标 .env 或 data 已存在，拒绝覆盖或合并。"
for path in .env config/rclone.conf config/script.conf; do
  [[ -f $legacy/$path && -s $legacy/$path && ! -L $legacy/$path ]] ||
    fail "请检查旧目录中的 $path，必须为非空普通文件。"
done
for path in config downloads; do
  [[ -d $legacy/$path && ! -L $legacy/$path ]] || fail "请检查旧目录中的 $path。"
done
containers=$(docker ps -aq --filter "label=com.docker.compose.project.working_dir=$legacy")
[[ -z $containers ]] || fail "旧项目仍有容器，请先按 DEPLOY.md 停止旧项目并备份。"

stage=$(mktemp -d .migration.XXXXXXXX)
trap 'rm -r -- "$stage"' EXIT
install -m 600 "$legacy/.env" "$stage/.env"
mkdir "$stage/data"
cp -a "$legacy/config" "$legacy/downloads" "$stage/data/"
chmod 700 "$stage"/data/{config,downloads}
chmod 600 "$stage"/data/config/{rclone.conf,script.conf}
# 上游钩子本身已输出到标准输出，取消旧安装器额外写入的日志文件。
sed -i '\|^upload-log=/config/upload\.log$|d' "$stage/data/config/script.conf"

mv -T "$stage/data" data
if ! mv -T "$stage/.env" .env; then
  mv -T data "$stage/data" || fail "无法撤回 data/。旧目录完整，请先检查新目录再重试。"
  fail "无法写入 .env，已撤回数据副本，可以重试。"
fi
echo "已复制旧数据，尚未启动。请核对 .env 的 DOMAIN 和 data/config/script.conf，再运行 bash upgrade.sh。"
