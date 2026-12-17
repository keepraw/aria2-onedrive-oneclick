# keepraw-download

## 这是什么

在浏览器里用 AriaNg 添加下载任务。服务器上的 aria2 下载完成后，rclone 会把文件移到 OneDrive 的 `/RemoteDownloads`，上传成功后移除本地文件。

**首次安装请用 root。** 下载和上传由 systemd 以 root 身份运行，开机自动启动。无需 Docker 或 `sudo`。Caddy 提供 HTTPS 和网页登录。

> 已安装请看[升级](DEPLOY.md#升级)。

### 首次安装

1. 准备一台使用 systemd 的 Debian 12/13 或 Ubuntu 22.04/24.04/26.04 LTS 服务器，支持 amd64 和 arm64。
2. 将域名解析到服务器，放通 TCP 80 和 443。`8140` 和 `8141` 仅供本机使用，不要对公网开放。
3. 打开服务器的 root 交互终端。若当前使用普通账号且有 root 密码，先单独执行 `su -`。确认 `id -u` 输出 `0` 且已安装 `curl`，再执行下方命令。

> 一键安装会复制 root 的整份 rclone 配置（如有），包含所有远端凭据。它不会自动使用其他账号的 OneDrive 授权。只想授权一个账号时，请用[手动安装](DEPLOY.md#手动安装)。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

按提示输入域名、设置网页密码（至少 9 个字符，最多 72 字节），选择已有远端或完成 OneDrive 授权。打开安装结束时显示的 HTTPS 地址，用 **`admin`** 和刚设置的密码登录。AriaNg 会自动连接，无需填写 RPC 密钥。

密码输错可直接重试。如果在输入域名或密码时退出，用 root 执行以下命令更新脚本并继续首次安装，无需删除目录。

```bash
cd /opt/keepraw-download && git pull --ff-only && bash install.sh
```

建议先下载一个小文件，确认它出现在 OneDrive 的目标目录。执行以下命令，确认新服务显示 `User=root` 和 `ActiveState=active`。

```bash
systemctl show keepraw-download.service -p User -p ActiveState
```

## OpenClaw 接入 MCP（可选）

同一台服务器上的 OpenClaw 可以通过第三方 [aria2-mcp](https://github.com/iavjkae/aria2-mcp) 添加下载、查询进度、暂停和恢复任务。OpenClaw 可用任意普通账号运行，无需 sudo，也无需新增端口。

1. 确认 OpenClaw 能运行 Node.js 20+ 和 `npx`。请管理员从 `/opt/keepraw-download/.env` 中只取出 `ARIA2_RPC_SECRET=值` 这一行，添加到 OpenClaw 运行账号的 `~/.openclaw/.env` 中。该密钥可管理全部下载任务，只交给可信客户端。
2. 将以下配置合并到该账号的 `~/.openclaw/openclaw.json`。已有 `mcp.servers` 时，只添加其中的 `aria2` 条目。

```json
{
  "mcp": {
    "servers": {
      "aria2": {
        "command": "npx",
        "args": ["-y", "github:iavjkae/aria2-mcp"],
        "env": {
          "ARIA2_RPC_URL": "http://127.0.0.1:8141/jsonrpc",
          "ARIA2_RPC_SECRET": "${ARIA2_RPC_SECRET}"
        }
      }
    }
  }
}
```

3. 重启 OpenClaw Gateway 后，用该账号执行 `openclaw mcp doctor aria2 --probe` 检查工具列表。再对 OpenClaw 说「用 aria2 查询当前下载任务」，确认能连上下载服务。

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

使用普通账号运行。除本地运行依赖外，还需 acl、iproute2、systemd-analyze、Python 3 和 libcrypt。

```bash
bash tests/deploy.sh
python3 tests/native.py
```

- 部署测试在临时目录中验证安装、迁移、登录、升级和失败回退，不会调用真实 `sudo` 或修改系统服务。
- 原生测试需要本机端口 `8141` 空闲，使用真实的 aria2c 和 rclone 验证下载、上传、文件路径检查及失败时保留本地文件。
- 网页启动测试需要 Node.js 20+ 和 [AriaNg 1.3.15 源码](https://github.com/mayswind/AriaNg/tree/1.3.15)。运行 `node tests/webui.mjs /path/to/AriaNg`。

## 配置

| 文件 | 用途 |
| --- | --- |
| [`.env`](.env.example) | 域名、网页密码哈希、RPC 密钥、时区和 BT 入站开关 |
| `data/config/rclone.conf` | 项目专用的远端凭据和授权令牌 |
| `data/config/script.conf` | `drive-name` 指定远端，`drive-dir` 指定目标目录 |

请妥善保管这些文件。更换远端、排查上传失败或启用 BT 入站，请看[验收与运维](DEPLOY.md#验收与运维)。

## 部署

见 [DEPLOY.md](DEPLOY.md)
