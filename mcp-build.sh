#!/bin/bash
# 仅由 mcp.sh 在空的、属于 MCP 账号的暂存目录中调用。
set -Eeuo pipefail
umask 077
(( EUID != 0 )) && [[ -O . && $PWD == /opt/keepraw-download/.mcp/release.????????/app && $HOME == "$PWD/home" ]] ||
  { echo "请从 mcp.sh 安装 MCP。" >&2; exit 1; }

revision=7f8599303a57e2cb10b79cc269e1da831c983ebc
# https://nodejs.org/en/blog/release/v24.24.0
version=24.24.0
case $(dpkg --print-architecture) in
  amd64) arch=x64; digest=dde10a3a9dc4b3a942ecd0aef322dd9ed3ad869eebe7988cfba8101efd6ea937 ;;
  arm64) arch=arm64; digest=b6f6681e3560e4d61ffbcd6686e25640624276f4b6b28015647bbeee0fb9a5a8 ;;
  *) echo "MCP 仅支持 amd64 和 arm64。" >&2; exit 1 ;;
esac
phase=Node
trap 'echo "MCP 部署失败（$phase），请查看上方错误。" >&2' ERR
mkdir "$HOME" node
echo "下载并校验私有 Node.js $version ($arch)…"
curl -q --proto '=https' -fsSL --retry 3 --connect-timeout 15 --max-time 600 \
  "https://nodejs.org/dist/v$version/node-v$version-linux-$arch.tar.gz" -o node.tar.gz
printf '%s  node.tar.gz\n' "$digest" | sha256sum -c -
tar -xzf node.tar.gz --strip-components=1 -C node
rm node.tar.gz
export PATH="$PWD/node/bin:/usr/bin:/bin"

phase=GitHub
echo "获取 aria2-mcp $revision…"
export GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1
git init -q snapshot
git -C snapshot fetch --no-tags --depth=1 https://github.com/iavjkae/aria2-mcp.git "$revision"
[[ $(git -C snapshot rev-parse FETCH_HEAD) == "$revision" ]]
git -C snapshot archive "$revision" -- src package.json package-lock.json tsconfig.json LICENSE | tar -xf -
rm -r -- snapshot

# 不执行 prepare 及依赖包生命周期脚本。显式使用上游 build 对应的锁定版 tsc。
phase='npm ci'
echo "按上游锁文件安装构建依赖…"
npm_ci() {
  "$PWD/node/bin/node" "$PWD/node/lib/node_modules/npm/bin/npm-cli.js" ci \
    --ignore-scripts --engine-strict --no-audit --no-fund --no-progress "$@"
}
npm_ci --include=dev
phase=TypeScript
echo "编译 aria2-mcp…"
"$PWD/node/bin/node" node_modules/typescript/bin/tsc -p tsconfig.json
phase='npm ci --omit=dev'
npm_ci --omit=dev
phase=发布文件
[[ -s dist/index.js && -s node_modules/@modelcontextprotocol/sdk/package.json && -s node_modules/zod/package.json ]]
mv node/bin/node ./node-bin
mv node/LICENSE ./NODE-LICENSE
rm -r -- node home src
