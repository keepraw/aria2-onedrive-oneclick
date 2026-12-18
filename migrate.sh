#!/usr/bin/env bash
# 一次性离线复制。停机、冷备份和撤下旧站点的步骤见 DEPLOY.md。
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh

[[ $# -le 1 ]] || fail "请运行 bash migrate.sh [keepraw-download-docker | aria2-onedrive | aria2-onedrive-oneclick]。"
require_project
lock_project
[[ ! -e .env && ! -L .env && ! -e data && ! -L data ]] ||
  fail "目标 .env 或 data 已存在，拒绝覆盖或合并。"

# 上次迁移留下的旧目录可能仍在。不能按时间、目录顺序猜测哪份数据在用。
source_dir=''
for name in "${old_projects[@]}"; do
  if [[ $# == 0 || $1 == "$name" ]] && [[ -e $parent/$name || -L $parent/$name ]]; then
    [[ -z $source_dir ]] || fail "发现两个旧目录。请核实数据来源并指定 bash migrate.sh 旧目录名。"
    source_dir=$parent/$name
  fi
done
[[ -d $source_dir && ! -L $source_dir ]] ||
  fail "请检查迁移来源，请使用 DEPLOY.md 中的真实目录。"
exec 8<"$source_dir"
flock -n 8 || fail "旧目录已有管理脚本正在运行。"
check_target migrate

src=$source_dir
if [[ $source_dir != "$parent/aria2-onedrive" ]]; then src=$source_dir/data; fi
for path in "$src" "$src/config" "$src/downloads"; do
  [[ -d $path && ! -L $path ]] || fail "请检查旧目录 $path，不能使用软链接。"
done
for path in "$source_dir/.env" "$src/config/rclone.conf" "$src/config/script.conf"; do
  [[ -f $path && -s $path && ! -L $path ]] || fail "请检查 $path，必须为非空普通文件。"
done
for path in "$src"/config/{rclone.env,aria2.conf,aria2.session}; do
  [[ ! -L $path ]] || fail "请检查 $path，不能使用软链接。"
done

# root 只从管理员准备的停机副本恢复，不能直接信任其他用户的可写配置。
if (( EUID == 0 )); then
  paths=("$source_dir" "$source_dir/.env" "$src" "$src/config" "$src"/config/{rclone.conf,script.conf})
  if [[ -e $src/config/aria2.session ]]; then paths+=("$src/config/aria2.session"); fi
  unsafe=$(find "${paths[@]}" -maxdepth 0 \( ! -uid 0 -o -perm /022 \) -print -quit)
  [[ -z $unsafe ]] || fail "请按 DEPLOY.md 准备由 root 持有且其他账号不可写的备份副本。"
fi

stage=$(mktemp -d .migration.XXXXXXXX)
trap 'rm -r -- "$stage"' EXIT
install -m 600 "$source_dir/.env" "$stage/.env"
mkdir "$stage/data"
# 不导入旧镜像中的程序、入口、RPC 配置或任意可执行钩子。
special=$(find "$src/downloads" ! -type f ! -type d -print -quit)
if [[ -n $special ]]; then
  fail "下载目录含链接或特殊文件，拒绝迁移。"
fi
mkdir "$stage/data/config"
install -m 600 "$src/config/"{rclone.conf,script.conf} "$stage/data/config/"
sed -i '\|^upload-log=/config/upload\.log$|d' "$stage/data/config/script.conf"
if grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.bt.yaml' "$stage/.env"; then
  sed -i 's/^COMPOSE_FILE=.*/BT_ENABLED=true/' "$stage/.env"
fi
if [[ -f $src/config/aria2.session ]]; then
  # 只重写容器内的下载路径，不碰 URL 中的 /downloads。
  sed -E "s|^([[:blank:]]*(dir=)?)/downloads(/.*)?$|\\1$base/data/downloads\\3|" \
    "$src/config/aria2.session" >"$stage/data/config/aria2.session"
  if grep -Eq '^[[:blank:]]+(on-[a-z-]+=|out=/)|^(/config/|[[:blank:]]+dir=/config)' "$stage/data/config/aria2.session"; then
    fail "旧会话引用钩子或特殊路径，请先核对旧版任务。"
  fi
fi
# 保留下载时间和内容，不继承旧文件的属主、特殊权限或扩展属性。
cp -R --preserve=timestamps --no-preserve=mode -- "$src/downloads" "$stage/data/"
chmod 700 "$stage/data/downloads"

# 大文件复制期间可能有人重启旧项目或写入目标。拒绝覆盖，包括空目录。
check_target migrate
mv -nT "$stage/data" data
[[ ! -e $stage/data ]] || fail "目标 data 已出现，未覆盖。"
if ! mv -nT "$stage/.env" .env || [[ -e $stage/.env ]]; then
  mv -T data "$stage/data" || fail "无法撤回 data/。旧目录完整，请先检查新目录再重试。"
  fail "无法写入 .env，已撤回数据副本，请检查目标后重试。"
fi
echo "已从 $source_dir 复制数据，尚未启动。请按 DEPLOY.md 核对 .env 和 data/config/script.conf，再按切换运行账号步骤执行 migrate-user.sh，最后运行 bash upgrade.sh。"
