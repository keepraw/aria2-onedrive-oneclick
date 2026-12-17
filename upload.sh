#!/usr/bin/env bash
# aria2 传入 GID、文件数和首个文件。不能根据首个文件推断整个目录都已完成。
set -euo pipefail
cd -P -- "$(dirname -- "$0")"
source ./lib.sh
require_user
[[ ( $# == 1 || $# == 3 ) && $1 =~ ^[a-fA-F0-9]{16}$ ]] || fail "请传入任务 GID。"
gid=$1
check_data_paths
read_settings
read_remote
list_remotes
check_remote
root=$PWD/data/downloads
[[ -d $root ]] || fail "缺少下载目录。"
status=$(rpc aria2.tellStatus "$gid") || fail "无法读取任务状态，未移动文件。"
# 磁力链接的元数据、种子和 Metalink 可能继续派生下载任务。
if jq -e '.result.followedBy | length > 0' >/dev/null <<<"$status"; then exit 0; fi
files=$(jq -er '
  .result | select(.status == "complete") |
  [.files[] | select(.selected == "true")] |
  select(length > 0 and all(.[];
    .length == .completedLength and (.path | type == "string" and length > 0 and (test("[[:cntrl:]]") | not)))) |
  .[] | .length + "\t" + .path' <<<"$status") || fail "任务未完成或文件清单异常，未移动文件。"

# 只移动 RPC 列出的文件。拒绝越界、链接、未完成文件和其他任务的控制文件。
exec 7<"$root"
flock 7
paths=()
while IFS=$'\t' read -r bytes path; do
  [[ $path == "$root/"* && -f $path && ! -e $path.aria2 && $path != *.aria2 &&
     $(realpath -e -- "$path") == "$path" && $(stat -c %h:%s -- "$path") == "1:$bytes" ]] ||
    fail "任务 $gid 存在不安全或未完成的文件，未移动。"
  paths+=("${path#"$root/"}")
done <<<"$files"
if ! printf '%s\n' "${paths[@]}" |
  project_rclone move --files-from-raw - --immutable --checksum --transfers 2 --retries 3 --retries-sleep 10s \
    -- "$root" "$remote:$drive_dir" >/dev/null 2>&1; then
  fail "任务 $gid 上传失败。未成功的文件仍在 data/downloads/，请核对远端和本地文件。"
fi
echo "任务 $gid 上传完成。"
