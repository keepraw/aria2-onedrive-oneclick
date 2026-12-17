# keepraw-download

## 这是什么

用浏览器、Magpie 或 OpenClaw 提交任务。服务器上的 aria2 下载文件，rclone 把已完成的文件移到 OneDrive 的 `/RemoteDownloads`。上传失败的文件留在本地。

**新装用 root 管理系统，下载、上传和 MCP 用已有普通账号运行。** 如果 Magpie 在 `dev` 下运行，安装时选 `dev` 即可。账号名由你决定，无需授予 sudo。已运行旧版的服务器请直接看[已有实例](#已有实例)。

### 系统要求

| 项目 | 要求和来源 |
| --- | --- |
| 主机 | Debian 12/13 或 Ubuntu 22.04/24.04/26.04 LTS，amd64 或 arm64，systemd、Bash、apt、runuser、可执行且支持 POSIX ACL 的 `/opt` |
| 网络 | 域名解析到本机，公网 TCP 80/443 可用。部署需访问软件源、GitHub、nodejs.org、registry.npmjs.org 和网盘 |
| 主机工具 | 引导需要 curl 和 CA 证书。安装器补齐 Git ≥ 2.34、jq ≥ 1.6、aria2 ≥ 1.35、rclone ≥ 1.53、OpenSSL、unzip、acl、iproute2、tar、gzip、libstdc++6、libatomic1 |
| 网页 | 宿主机 Caddy 2，首次可由 apt 安装。AriaNg 1.3.15 由脚本下载并校验 |
| MCP | [aria2-mcp 固定提交](https://github.com/iavjkae/aria2-mcp/tree/7f8599303a57e2cb10b79cc269e1da831c983ebc)，[私有 Node.js 24.24.0](https://nodejs.org/en/blog/release/v24.24.0)，锁定 TypeScript 5.9.3、MCP SDK 1.32.1、Zod 3.25.76 |

主机已有 Node 20、npm 9、nvm 或没有 Node 均可。安装时用私有 Node 随附的 npm 按上游锁文件安装和编译，保留本地 Node 和生产依赖。启动无需联网安装、调用 npx 或加载登录 Shell。Magpie 和 OpenClaw 客户端按需自行部署。

### 首次安装

1. 打开服务器的 root 交互终端。普通账号有 root 密码时，先单独执行 `su -`。
2. 确认有一个普通账号。全新系统只有 root 时，可先用 `adduser dev` 创建，名称可改。已有 Caddy 须符合[部署说明](DEPLOY.md#一键安装)。
3. 在 root 终端复制整段执行一次。精简系统会先补齐 curl 和 CA 证书。

```bash
(
  set -euo pipefail
  (( EUID == 0 )) || { echo "请先进入 root 终端"; exit 1; }
  if ! command -v curl >/dev/null || [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    apt-get update
    apt-get install -y --no-remove curl ca-certificates
  fi
  curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash
)
```

已有 curl 和 CA 证书的主机也可只执行下方简写，二选一。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

4. 输入普通账号、完整域名和 WebUI 密码（至少 9 个字符，最多 72 字节）。密码输错可原地重试。
5. 默认直接使用该账号的 `~/.config/rclone/rclone.conf`。一个远端会自动选中，多个时按提示选名称，没有时按 `n` 创建 OneDrive 远端并授权，保存后按 `q` 退出。服务能访问该配置中的全部凭据。需要隔离时请按[手动安装](DEPLOY.md#手动安装)选独立授权。
6. 等到安装器显示登录地址。用 `admin` 和刚设置的密码登录 HTTPS 网页，AriaNg 自动连接。把安装器输出的 JSON 粘贴到 Magpie。

### 在 Magpie 中接入

Magpie 后台须在**同一主机、同一网络命名空间**，以获授权的普通账号启动。网页可以在其他电脑上打开。安装器不会写入 Magpie 的资源库。

1. 打开 **资源库 → MCP 服务器**，启用 **MCP 路由**。已有 `aria2` 条目就编辑它，删除旧的 npx 命令、参数及环境变量。否则选 **添加服务器**。
2. 切到 **JSON**，粘贴下方完整内容。安装器也会根据实际项目路径生成 `/opt/keepraw-download/.mcp/current/magpie.json`。

```json
{
  "mcpServers": {
    "aria2": {
      "type": "stdio",
      "command": "/opt/keepraw-download/mcp.sh",
      "args": ["run"],
      "env": {}
    }
  }
}
```

3. 如果使用表单，按下表填写。保存后启用服务器，更新旧条目时点 **重新连接**。

| 字段 | 填写内容 |
| --- | --- |
| 名称 | `aria2` |
| 运行方式 | 命令（stdio） |
| 命令行 | `/opt/keepraw-download/mcp.sh run`。若分两栏，命令填绝对路径，参数只填 `run` |
| 环境变量、工作目录、URL | 留空 |
| 经过 MCP 路由 | 开启。保持运行可用默认值 |
| Agent | 只勾选可信客户端。此命令使用本机文件，建议关闭同步到其他电脑 |

4. 请 Agent「用 aria2 查询版本和当前下载任务」。上游提供 `aria2_get_version`、`aria2_list` 等工具，[Magpie 路由](https://github.com/yetone/magpie/blob/main/docs/subsystems/mcp-router.md)可能显示为 `aria2__aria2_get_version`。添加任务时保留默认下载目录，指定到其他目录的文件不会自动上传。

**RPC 密钥能控制全部下载任务。** Magpie 的通用路由入口可提供所有已启用服务器的工具，请限制入口和网关密钥的使用范围。不要把带敏感参数的下载链接、Cookie 或令牌贴进共享日志。

### 已有实例

**已用 root 部署、Magpie 使用 dev，只想解决 MCP 启动问题**，由 root 在备份后执行以下命令。把 `dev` 换成 Magpie 实际运行账号。只安装本地 MCP，无需重启下载服务或改动个人 Node。

```bash
cd /opt/keepraw-download && git pull --ff-only && bash mcp.sh install dev
```

再按上面的步骤替换 Magpie 的旧条目。旧 root 实例的 RPC 权限较高，只能授权给可信账号。建议按[切换运行账号](DEPLOY.md#切换运行账号)将下载服务迁移到普通账号。普通升级保留原账号与授权。

### 更新、重装和卸载

以下命令由 root 在 `/opt/keepraw-download` 中按需执行。更新前暂停任务并[备份](DEPLOY.md#备份)。更新后在 Magpie 重新连接。不要重复运行首次安装命令。

| 操作 | 命令与效果 |
| --- | --- |
| 更新全部 | `git pull --ff-only && bash upgrade.sh`，重启下载服务，按配置同步 MCP |
| 只更新 MCP | `git pull --ff-only && bash mcp.sh install`，相同版本且文件完整时复用 |
| 重装 MCP | `bash mcp.sh reinstall`，在新目录重新获取并编译，成功后替换 |
| 只卸载 MCP | 先从 Magpie 断开并删除条目，再执行 `bash mcp.sh uninstall`，后续升级保持停用。重新启用执行 `bash mcp.sh install dev` |
| 重置网页密码 | `bash upgrade.sh --reset-password` |
| 下线整个项目 | 先断开 MCP，再执行 `bash uninstall.sh`。移除站点、服务、私有 Node 及 MCP，保留仓库、`.env` 和 `data/` |
| 从保留的数据重新部署 | `bash upgrade.sh`，按保留的配置重新生成服务、站点及已启用的 MCP |

### OpenClaw 接入 MCP

已通过 Magpie 路由分配给 OpenClaw 时，无需重复配置。直接接入时，OpenClaw 须使用获授权的 MCP 账号。将以下条目合并到该账号的 `~/.openclaw/openclaw.json`，保留已有服务器。

```json
{
  "mcp": {
    "servers": {
      "aria2": {
        "command": "/opt/keepraw-download/mcp.sh",
        "args": ["run"]
      }
    }
  }
}
```

重启 OpenClaw Gateway 后，可用 `openclaw mcp doctor aria2 --probe` 查看工具列表。其他账号的可信客户端也可以通过已有的 RPC 接口接入，只提供所需密钥，不共享整个 `.env`。

### 常见问题

| 现象 | 处理 |
| --- | --- |
| 提示 root 或 sudo | 一键安装要在 root 终端运行。日常使用无需 sudo。确认使用了当前仓库的脚本 |
| `/opt/keepraw-download` 已存在 | 首次配置中断、尚未创建 `data/config/script.conf` 且无旧服务或会话时，在原目录执行 `bash install.sh`。已有远端配置、MCP 构建中断或原生服务已部署时执行 `bash upgrade.sh`。不要删除目录 |
| 找不到 npx，或 GitHub 返回 200 后退出 1 | 旧命令要临时安装和编译，HTTP 200 只说明源码请求成功。按「已有实例」安装并替换为本地命令，移除重复的旧条目 |
| Node 校验、GitHub、npm ci 或 TypeScript 阶段失败 | 记录安装器报告的失败阶段，检查出站 HTTPS、CA、磁盘和内存。不要跳过校验或升级全局 npm。解决后按安装状态续装或重装 MCP |
| `Permission denied`、文件缺失、终端能用但后台失败 | 核对 Magpie 后台账号、`/opt` 的执行权限和服务沙箱是否可见项目目录。确认未禁用本地命令。账号不同可用 `bash mcp.sh install 实际账号` 重新指定 |
| 8141 不可达或 RPC 认证失败 | 用 root 查看 `systemctl status keepraw-download` 和 `journalctl -u keepraw-download -n 50`。确认同机回环可达，密钥轮换后完成升级并重新连接。不要在 Magpie 填写网页密码或远程 URL |
| 没有工具 | 检查路由、服务器开关、Agent 勾选和工具开关。查看 Magpie 中的启动错误，下载服务就绪后重新连接 |
| 上传失败 | 检查运行账号的授权、目标目录和配额。按[运维说明](DEPLOY.md#验收与运维)处理本地保留文件 |

## 本地运行

请用普通账号进行本地测试，无需 `sudo` 或 OneDrive 账号。请在已安装 aria2、rclone、jq、OpenSSL、curl、Caddy 和 unzip 的 Linux 主机上，使用**新克隆的测试目录**。下方命令用本地目录模拟远端。

在第一个终端准备配置并启动 aria2。

```bash
mkdir -p data/config data/test-remote
printf '[test]\ntype = alias\nremote = %s/data/test-remote\n' "$PWD" >data/config/rclone.conf
bash install.sh --prepare
bash run.sh
```

在第二个终端进入同一目录，启动 AriaNg。

```bash
bash run.sh --webui
```

打开 <http://127.0.0.1:8140>，按下表配置本地连接。公网安装会自动完成这一步。

| AriaNg 设置 | 本地测试值 |
| --- | --- |
| 协议 | WebSocket，关闭 SSL |
| 主机和端口 | `127.0.0.1` 和 `8141` |
| 路径 | `/jsonrpc` |
| 密钥 | 项目 `.env` 中的 `ARIA2_RPC_SECRET` |

添加一个 HTTP 下载任务，完成后检查 `data/test-remote/RemoteDownloads/`。在两个终端中分别按 Ctrl+C 停止。再次启动只需运行两条 `run.sh` 命令。

本地模式没有网页登录和 systemd 沙箱，仅适合在可信主机上测试。不要对公网转发端口。

## 测试

[tests/](tests/) 供开发时使用，安装器不运行测试套件。

- `tests/native.py` 使用 Python 3、aria2、rclone 和 iproute2，需要普通账号及空闲的 8141 端口。
- `tests/webui.mjs` 需要 Node.js 20+ 和 [AriaNg 1.3.15 源码](https://github.com/mayswind/AriaNg/tree/1.3.15)。
- `tests/deploy.sh` 的旧模拟仍假设由安装者运行服务并复制 rclone 配置，不能用于判定新版部署是否成功。

## 配置

项目安装在 `/opt/keepraw-download`。aria2 RPC 固定为 `http://127.0.0.1:8141/jsonrpc`，`127.0.0.1:8140` 仅提供网页静态文件。两个端口均不得对公网开放。MCP 使用 stdio，无需另开端口。

| 相对路径 | 用途 |
| --- | --- |
| `.env` | root 管理的 [配置](.env.example)，包括 `RUN_USER`、`RCLONE_MODE`、`MCP_USER`、域名、密码哈希、自动生成的 `ARIA2_RPC_SECRET`、时区和 BT 开关 |
| `data/runtime.env` | 新版服务账号可读的运行参数，不含网页密码哈希 |
| `data/config/` | `script.conf` 选择远端和目标目录，`aria2.session` 保存队列，`native.conf` 自动生成。独立授权模式另有 `rclone.conf` |
| `data/downloads/`、`data/webui/` | 下载内容和 Caddy 的网页资源 |
| `mcp.sh`、`mcp-env.mjs` | 本地入口和启动配置，读取专用密钥，在 Node 进程内设置 `ARIA2_RPC_URL` 和 `ARIA2_RPC_SECRET` |
| `.mcp/current/` | 当前发布目录。含 `magpie.json`、受限的 `rpc.secret`、`app/node-bin`、`app/dist/index.js` 和 `app/node_modules/` |

不要分享 `.env`、`rpc.secret`、`data/` 或带授权信息的诊断输出。安装器打印的 Magpie JSON 不含密钥。

## 部署

见 [DEPLOY.md](DEPLOY.md)
