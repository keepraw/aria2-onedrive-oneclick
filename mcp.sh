#!/bin/bash
# 由管理脚本加载，或单独执行 install、reinstall、uninstall、run。
mcp_directory() {
  [[ ! -L .mcp ]] || fail "请核对 .mcp，不能使用软链接。"
  if [[ -e .mcp ]]; then
    [[ -d .mcp && -O .mcp && $(stat -c %a .mcp) == 711 && -f .mcp/.managed ]] ||
      fail "无法确认 .mcp 归属，不覆盖。"
  fi
}

remove_mcp() {
  mcp_directory
  if [[ -d .mcp ]]; then
    rm -r --interactive=never -- .mcp
    echo "已移除项目的 MCP 和私有 Node。请在 Magpie 中断开并移除 aria2。"
  fi
}

save_mcp_user() (
  local tmp
  tmp=$(mktemp .env.tmp.XXXXXXXX)
  trap 'rm -f -- "$tmp"' EXIT
  sed '/^MCP_USER=/d' .env >"$tmp"
  printf '\nMCP_USER=%s\n' "$1" >>"$tmp"
  mv -T "$tmp" .env
)

# 不在 root 下执行上游脚本或用户目录中的程序。版本标记和发布链接只能由 root 写入。
sync_mcp() (
  local action=${1:-sync} configured run_user run_home stamp old='' stage='' link=''
  configured=$(setting MCP_USER)
  run_user=${2:-$configured}
  if [[ $action == sync && $run_user == - ]]; then remove_mcp; return; fi
  if [[ -z $run_user || $run_user == - ]]; then run_user=$(setting RUN_USER); fi
  if [[ -z $run_user ]]; then
    if [[ $action == sync && ! -e .mcp/current && ! -L .mcp/current ]]; then
      echo "旧实例未指定 MCP 账号，保留原部署。启用请用 root 执行 bash mcp.sh install 普通账号。"
      return
    fi
    fail "请指定 Magpie 账号：bash mcp.sh install 普通账号。"
  fi
  validate_account
  mcp_directory
  if [[ ! -d .mcp ]]; then
    mkdir -m 711 .mcp
    touch .mcp/.managed
  fi
  if [[ -L .mcp/current ]]; then
    old=$(readlink .mcp/current)
    [[ $old =~ ^release\.[a-zA-Z0-9]{8}$ && -d .mcp/$old && ! -L .mcp/$old && -O .mcp/$old ]] ||
      fail "请核对 .mcp/current 发布链接。"
  elif [[ -e .mcp/current ]]; then
    fail "发布路径被占用，请核对 .mcp/current。"
  fi
  as_service /bin/bash -c '[[ -x mcp.sh && -r mcp.sh && -r lib.sh && -r mcp-build.sh && -r mcp-env.mjs ]]' ||
    fail "请检查 $run_user 对项目路径的访问权限和 mcp.sh 的执行位。"
  stamp=$(sha256sum mcp-build.sh)
  stamp="$run_user $(id -u "$run_user") $(dpkg --print-architecture) $stamp"
  if [[ $action != reinstall && -n $old && -s .mcp/current/magpie.json && -f .mcp/current/version && $(<.mcp/current/version) == "$stamp" ]] &&
     printf '%s\n' "$secret" | cmp -s - .mcp/current/rpc.secret &&
     as_service /bin/bash -c 'cd .mcp/current && [[ -r rpc.secret && -x app/node-bin && -s app/dist/index.js &&
       -r app/node_modules/@modelcontextprotocol/sdk/package.json && -r app/node_modules/zod/package.json ]]'; then
    echo "沿用已安装的 aria2-mcp。"
  else
    stage=$(mktemp -d .mcp/release.XXXXXXXX)
    # 不删除已经发布的目录，包括信号刚好发生在切换链接之后的情形。
    cleanup_mcp() {
      if [[ -n $link ]]; then rm -f -- "$link"; fi
      if [[ ! .mcp/current -ef $stage ]]; then rm -r --interactive=never -- "$stage"; fi
    }
    trap cleanup_mcp EXIT
    setfacl -m "u:$run_user:--x" "$stage"
    mkdir "$stage/app"
    chown "$run_user:" "$stage/app"
    runuser -u "$run_user" -- env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$base/$stage/app/home" \
      /bin/bash -c 'cd -P -- "$1" && exec /bin/bash "$2"' _ "$base/$stage/app" "$base/mcp-build.sh" </dev/null
    printf '%s\n' "$stamp" >"$stage/version"
    printf '%s\n' "$secret" >"$stage/rpc.secret"
    setfacl -m "u:$run_user:r--" "$stage/rpc.secret"
    jq -n --arg command "$base/mcp.sh" \
      '{mcpServers:{aria2:{type:"stdio",command:$command,args:["run"],env:{}}}}' >"$stage/magpie.json"
    chmod 644 "$stage/magpie.json"
    as_service /bin/bash -c 'cd "$1" && [[ -r rpc.secret && -r magpie.json && -x app/node-bin && -r app/dist/index.js ]]' _ "$stage" ||
      fail "MCP 账号无法读取发布文件，请核对 ACL 及挂载选项。"
    link=.mcp/next.${stage##*.}
    ln -s "${stage##*/}" "$link"
    mv -Tf "$link" .mcp/current
    trap - EXIT
    if [[ -n $old ]]; then rm -r --interactive=never -- ".mcp/$old"; fi
  fi
  if [[ $action != sync && $configured != "$run_user" ]]; then save_mcp_user "$run_user"; fi
  echo "Magpie 运行账号为 $run_user。请在资源库中粘贴以下 JSON，更新后重新连接。"
  cat .mcp/current/magpie.json
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set +x +a
  set -euo pipefail
  export PATH=/usr/sbin:/usr/bin:/sbin:/bin
  unset CDPATH
  cd -P -- "$(dirname -- "$0")"
  source ./lib.sh
  if [[ $# == 1 && $1 == run ]]; then
    (( EUID != 0 )) || fail "请用已授权的普通账号运行 MCP。"
    entry=$PWD/mcp-env.mjs
    cd -P -- .mcp/current || fail "MCP 未安装或此账号未获授权。"
    [[ -x app/node-bin && -r app/dist/index.js && -r $entry ]] || fail "MCP 文件不完整，请执行 bash mcp.sh reinstall。"
    exec /usr/bin/env -i PATH=/usr/bin:/bin LANG=C.UTF-8 "$PWD/app/node-bin" \
      --import="file://$entry" "$PWD/app/dist/index.js"
  fi
  (( EUID == 0 )) || fail "管理 MCP 请在 root 终端进入 $base，执行 bash mcp.sh install 普通账号。"
  require_project
  lock_project
  check_data_paths
  read_settings
  case ${1:-} in
    install|reinstall)
      [[ $# -le 2 ]] || fail "用法：bash mcp.sh install [普通账号]"
      check_managed
      read_account
      check_storage
      [[ -f $unit ]] || fail "请先完成下载服务部署。"
      ensure_dependencies mcp
      systemctl is-active --quiet "$project.service" && rpc aria2.getVersion >/dev/null ||
        fail "无法用当前 .env 连接下载服务，请先完成安装或升级。"
      sync_mcp "$@" ;;
    uninstall)
      [[ $# == 1 ]] || fail "用法：bash mcp.sh uninstall"
      mcp_directory
      save_mcp_user -
      remove_mcp ;;
    *) fail "用法：bash mcp.sh {install [普通账号]|reinstall [普通账号]|uninstall|run}" ;;
  esac
fi
