# Aria2 OneDrive One-Click

## 这是什么

用 [AriaNg](https://github.com/mayswind/AriaNg) 管理 [Aria2 Pro](https://github.com/P3TERX/Aria2-Pro-Docker) 的 HTTP、HTTPS、FTP、种子和磁力链接下载。下载完成后，上游[上传脚本](https://github.com/P3TERX/aria2.conf/blob/master/upload.sh)调用 [rclone](https://rclone.org/) 把文件移到 OneDrive。传输成功的文件会从本地移除，失败的文件留在本地，脚本会重试。

## 本地运行

在装有 Docker、Compose 插件和 OpenSSL 的 Linux 主机上，进入新克隆的项目目录。请使用测试用的 OneDrive 账户，下面的准备步骤会验证远端并创建 `RemoteDownloads` 目录。

```bash
install -m 600 .env.example .env
bash install.sh --prepare
docker compose up -d
```

打开 <http://127.0.0.1:8140>，在 AriaNg 里选择 WebSocket，关闭 SSL，主机填 `127.0.0.1`，端口填 `8141`，路径填 `/jsonrpc`。在本机私下查看 `.env`，将 `ARIA2_RPC_SECRET` 的值填入密钥栏。本地准备不会改动 Caddy。再次启动只需 `docker compose up -d`，停止用 `docker compose down`。

## 测试

在装有 Bash、OpenSSL、Docker Compose、Caddy 和 jq 的 Linux 主机上运行以下命令。

```bash
bash tests/deploy.sh
```

测试检查脚本语法，在临时目录解析两种端口配置、验证 Caddy 路由，并模拟安装、迁移、升级、站点回退和下线。无需 root、Docker 守护进程或真实凭据。

## 配置

配置项见 [`.env.example`](.env.example)。`DOMAIN` 供宿主机生成站点，本地可留空。首次准备会为留空的 `ARIA2_RPC_SECRET` 生成随机值。`TZ` 默认为 `Asia/Shanghai`。默认关闭公网 BT 入站。

首次准备依次查找 `data/config/rclone.conf` 和当前用户的宿主机配置。复用宿主机配置会复制整个文件，包含其中所有 remote 的凭据。优先选 `o`，否则选唯一的 remote，有多个时交互选择。没有配置时按提示授权 OneDrive。已有的 `data/config/script.conf` 决定上传账户和目录。请保护 `.env`、`data/config/` 和备份，避免公开完整的 Compose 配置或授权过程。

## 部署

见 [DEPLOY.md](DEPLOY.md)
