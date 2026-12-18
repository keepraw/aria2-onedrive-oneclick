# keepraw-download

## 这是什么

用浏览器、Magpie 或 OpenClaw 提交任务。服务器上的 aria2 下载文件，rclone 把已完成的文件移到 OneDrive 的 `/RemoteDownloads`。上传失败的文件留在本地。

新装由 root 管理系统，普通账号运行下载、上传和 MCP。已有实例请先看[升级及回退](DEPLOY.md#升级)。[Magpie 接入](DEPLOY.md#在-magpie-中接入) · [常见问题](DEPLOY.md#常见问题)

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
