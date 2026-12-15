# Aria2 OneDrive One-Click

## 这是什么

用 [AriaNg](https://github.com/mayswind/AriaNg) 管理 [Aria2 Pro](https://github.com/P3TERX/Aria2-Pro-Docker) 的 HTTP、HTTPS、FTP、种子和磁力链接下载。下载完成后，上游[上传脚本](https://github.com/P3TERX/aria2.conf/blob/master/upload.sh)调用 [rclone](https://rclone.org/) 把文件移到 OneDrive。传输成功的文件会从本地移除，失败的文件留在本地，脚本会重试。

公网安装时，`bash install.sh` 会询问域名并让你输入两次 WebUI 密码。打开安装完成时显示的 HTTPS 地址，在浏览器的登录框输入用户名 `admin` 和自己设置的密码。AriaNg 自动连接本站，无需填写 RPC 主机、端口或密钥。公网安装、旧版迁移和密码重置见 [DEPLOY.md](DEPLOY.md)。

## 本地运行

在装有 Docker、Compose 插件和 OpenSSL 的 Linux 主机上，进入新克隆的项目目录。请使用测试用的 OneDrive 账户，下面的准备步骤会验证远端并创建 `RemoteDownloads` 目录。

```bash
bash install.sh --prepare
docker compose up -d
```

`--prepare` 只准备本地测试，不设置公网域名、密码或 Caddy。直接打开 <http://127.0.0.1:8140> 时使用原版 AriaNg。仅此模式需手动选择 WebSocket，关闭 SSL，主机填 `127.0.0.1`，端口填 `8141`，路径填 `/jsonrpc`，在本机私下从 `.env` 读取 `ARIA2_RPC_SECRET` 填入密钥栏。请勿转发这两个端口。再次启动只需 `docker compose up -d`，停止用 `docker compose down`。

## 测试

在装有 Bash、OpenSSL、Docker Compose、Caddy、jq、Python 3 和 libcrypt 的 Debian 或 Ubuntu 主机上运行以下命令。

```bash
bash tests/deploy.sh
```

测试用伪终端检查密码输入和 bcrypt 哈希，在临时目录解析两种端口配置、验证 Caddy 认证和路由，并模拟安装、迁移、升级、改密、回退和下线。无需 root、Docker 守护进程或真实凭据。

另可用 Node.js 20 及以上版本和 [AriaNg 源码](https://github.com/mayswind/AriaNg/tree/1.3.15) 运行 `node tests/webui.mjs /path/to/AriaNg`。它加载上游设置和 RPC 服务，模拟浏览器存储与 WebSocket，检查首次连接、设置保留、密钥轮换和错误处理。真实 HTTPS 登录和 WSS 验收见部署文档。

## 配置

配置项见 [`.env.example`](.env.example)。安装时若缺少 `.env`，会自动创建。`DOMAIN` 和 `WEBUI_PASSWORD_HASH` 供宿主机 Caddy 使用，本地可留空。WebUI 密码只保存 bcrypt 哈希。首次准备会为留空的 `ARIA2_RPC_SECRET` 生成独立的随机密钥。日常升级保留两项凭据。`TZ` 默认为 `Asia/Shanghai`。默认关闭公网 BT 入站。

首次准备依次查找 `data/config/rclone.conf` 和当前用户的宿主机配置。复用宿主机配置会复制整个文件，包含其中所有 remote 的凭据。优先选 `o`，否则选唯一的 remote，有多个时交互选择。没有配置时按提示授权 OneDrive。已有的 `data/config/script.conf` 决定上传账户和目录。请保护 `.env`、`data/` 和备份，避免公开完整的 Compose 配置、浏览器网络记录或授权过程。

## 部署

见 [DEPLOY.md](DEPLOY.md)
