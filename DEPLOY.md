# 部署

本项目遵循 [keepraw/ops 部署规范](https://github.com/keepraw/ops/blob/main/DEPLOY-STANDARD.md)。

## 基本信息

| 项目 | 配置 |
| --- | --- |
| 域名 | `.env` 中的 `DOMAIN`，例如 `dl.example.com` |
| 服务器 | 域名指向的 Debian 或 Ubuntu 主机，amd64 或 arm64 |
| 目录 | `/opt/aria2-onedrive-oneclick` |
| 本机端口 | `127.0.0.1:8140` 到 AriaNg 6880，`127.0.0.1:8141` 到 Aria2 RPC 6800，8142–8149 预留 |
| 公网端口 | 宿主机 Caddy 独占 80、443。可选的非 HTTP 例外为 BitTorrent TCP 和 UDP 6888，默认关闭 |
| 数据 | `data/config/` 存放 Aria2 配置、会话、上传脚本和 rclone 凭据，`data/downloads/` 存放下载和进度文件。无具名卷 |
| 密钥 | `.env` 中的 `ARIA2_RPC_SECRET`、`data/config/rclone.conf` 中的 OAuth 凭据 |
| 依赖的外部服务 | DNS、OneDrive、镜像仓库和上游初始化脚本下载源 |

宿主机 `/etc/caddy/Caddyfile` 只保留 `import sites/*.caddy`。项目只生成 `/etc/caddy/sites/aria2-onedrive-oneclick.caddy`。Caddy 负责证书和 WebSocket 升级，精确匹配 `/jsonrpc` 走 8141，其余请求走 8140，回环连接用 HTTP。端口冲突时先排查占用，脚本不会改用其他端口。

## 首次部署

已有 `/opt/aria2-onedrive` 的用户直接看下方“从旧目录迁移”。新安装从仓库克隆开始，旧版管道安装命令和单独下载的脚本已停用。以下命令在 root 的私密终端执行。

1. 在新服务器运行 keepraw/ops 的 [`host/bootstrap.sh`](https://github.com/keepraw/ops/blob/main/host/bootstrap.sh)，确认 Docker、Compose 插件、宿主机 Caddy 可用，并备好 Git 和 OpenSSL。已有其他网站时先安排好 80、443 的共用入口，项目脚本不会迁移其他网站。
2. 放通 TCP 80 和 443。将域名的 A 记录指向主机，仅在 IPv6 可达时添加 AAAA。先用纯 DNS 解析，待 HTTPS 正常后可选用 Cloudflare 代理和 Full (strict)。本项目不再提供 Cloudflare Tunnel。
3. 在新目录创建 `.env`，填写一行 `DOMAIN=dl.example.com`，替换为自己的完整域名，不加引号、协议、端口或路径。首次可留空 RPC 密钥，由脚本随机生成。

```bash
git clone https://github.com/keepraw/aria2-onedrive-oneclick.git /opt/aria2-onedrive-oneclick
cd /opt/aria2-onedrive-oneclick
install -m 600 .env.example .env
editor .env
bash install.sh
```

安装会优先复用项目内或 root 的 rclone 配置，默认选择 `o`，其次是唯一的 remote，否则提示选择。可事先将专用配置放在 `data/config/rclone.conf`，权限设为 600。没有配置时，在交互菜单中创建 OneDrive remote。无浏览器的主机按提示在有浏览器的电脑上运行 `rclone authorize`，将结果粘回授权提示，保存并退出菜单。不要记录或转发令牌。

脚本验证远端访问，默认创建 `RemoteDownloads`，再启动两个服务并更新站点。辅助 rclone 容器只用于配置和检查。实际上传由 Aria2 Pro 的 `SPECIAL_MODE=rclone` [完成钩子](https://github.com/P3TERX/aria2.conf/blob/master/upload.sh)执行。

三个镜像均固定到多架构摘要。Aria2 Pro 同时标注了[对应的版本 202209060423](https://hub.docker.com/layers/p3terx/aria2-pro/202209060423/images/sha256-41eb2a91901b7b612f7eb87a617ad05aa02e3f7ed0b7e9531e805818608f99ca)。[上游镜像初始化](https://github.com/P3TERX/Aria2-Pro-Docker/blob/master/rootfs/etc/cont-init.d/18-mode)仍需联网安装 rclone 和获取缺少的脚本。

### 验收和端口

```bash
docker compose ps
curl -fsS http://127.0.0.1:8140/ -o /dev/null
curl -fsS https://dl.example.com/ -o /dev/null
docker compose logs --tail=50 aria2
```

将示例域名换成实际域名。用 HTTPS 打开 AriaNg，选择 WebSocket 并启用 SSL，主机填域名，端口 `443`，路径 `/jsonrpc`，在私密终端从 `.env` 取出 `ARIA2_RPC_SECRET` 填入密钥栏。确认显示已连接，再下载一个小测试文件，核对 OneDrive 的目标目录和本地文件移除情况。不要把密钥放进 URL、命令行或工单。

如需 BT 公网入站，只在 `.env` 中取消 `COMPOSE_FILE=compose.yaml:compose.bt.yaml` 的注释，执行 `docker compose up -d` 并核对防火墙。该文件仅给原有 Aria2 服务增加 TCP 和 UDP 6888。关闭时注释该行，重新执行同一命令并撤销防火墙放行。网页和 RPC 不需要这些端口。

## 升级

先记录当前 `git rev-parse HEAD` 并按“备份”保存数据。日常升级在新目录运行以下命令。

```bash
cd /opt/aria2-onedrive-oneclick
git pull --ff-only
bash upgrade.sh
```

脚本检查 Compose 配置和 `script.conf` 选定的 remote，拉取固定镜像并启动服务。保留 `.env`、凭据、下载和上传设置。只改域名时修改 `.env` 后执行 `bash upgrade.sh --site-only`。站点每次变动都先执行 `caddy validate --config /etc/caddy/Caddyfile`，通过后再执行 `systemctl reload caddy`。失败会恢复原站点文件。若重载失败还会验证并尝试重载原配置。容器和 `.env` 不随站点自动回退。需要回退版本时先停新服务，切回记录的提交，必要时从备份恢复配置和数据，再启动并验收。

### 从旧目录迁移（仅一次）

1. 安排停机窗口，暂停任务并等待上传结束。记录原 DNS、TTL、Tunnel 路由和旧版本，预留旧数据副本和备份的空间。提前降低 TTL。确认 80、443 能交给宿主机 Caddy，若仍由其他入口占用，先协调迁移。保留旧目录及旧连接凭据供回退。
2. 克隆新仓库，**不要创建新 `.env` 或 `data/`**。在旧目录停止整个旧项目，包括可能启用的 Tunnel，然后做冷备份。若旧项目使用自定义挂载或软链接，先核实真实路径，把实际数据也纳入备份。若旧 Caddy 容器占用 80、443，等其停止后再完成 ops 初始化。

```bash
git clone https://github.com/keepraw/aria2-onedrive-oneclick.git /opt/aria2-onedrive-oneclick
(
  set -e
  cd /opt/aria2-onedrive
  docker compose --profile tunnel down
  umask 077
  archive=/root/aria2-legacy-$(date +%Y%m%d-%H%M%S).tar
  tar --sparse -cpf "$archive" .env config downloads
  tar -df "$archive"
)
```

确认备份校验成功并将归档另存到受保护的异机存储后，再复制数据。

```bash
cd /opt/aria2-onedrive-oneclick
bash migrate.sh
```

3. `migrate.sh` 只复制 `.env`、`config/` 和 `downloads/`，后两者进入 `data/`。旧项目还有容器或目标已存在时拒绝迁移。脚本仅在副本中取消旧安装器的 `upload-log=/config/upload.log`，保留 `drive-name`、`drive-dir`、`rclone.env`、会话和下载进度。脚本不跟随顶层软链接，自定义挂载请在停机期间将实际内容复制到对应目录，核对容器路径 `/config` 和 `/downloads`。检查新 `.env` 中的 `DOMAIN`，缺失时补齐，保留原 RPC 密钥。核对 `data/config/script.conf` 每项独占一行。迁移后默认不开放 6888。
4. 在新目录执行 `docker compose config --quiet` 和 `docker compose pull`。原来用 Tunnel 时，撤下指向 Tunnel 的 CNAME，改为直达主机的 A 和可用的 AAAA。若记录由 Tunnel 管理，先解除该主机名的绑定，保留连接器和凭据供回退。确认公网解析生效后执行 `bash upgrade.sh`，按“验收和端口”检查 HTTPS、WSS 和上传。首次签发证书期间保持纯 DNS 解析。
5. 验收后再恢复任务。回退窗口结束后移除旧路由，撤销本项目专用的 Tunnel 令牌，从新 `.env` 删除已无用的 `CLOUDFLARE_TUNNEL_TOKEN`。确认备份可恢复后再处理旧目录，避免影响共用的 Tunnel 或其他站点。

若切换失败，先在新目录执行 `bash uninstall.sh`，确认新容器已停止，保留新目录排查。核对切换后新增的下载和已上传文件，避免重复处理。原 Tunnel 用户仅在旧目录用原版本执行 `docker compose --profile tunnel up -d`，确认连接器就绪后恢复原路由、CNAME 和代理设置。若原入口需要独占 80、443，须先解决端口归属，不能抢占共用的宿主机 Caddy。新旧下载服务不可同时运行。

## 备份

每天及升级前暂停任务，等待上传结束。以下命令在项目目录中停机打包并对照原文件验证。任一步失败应先排查，确认数据完好再启动。

```bash
(
  set -e
  cd /opt/aria2-onedrive-oneclick
  umask 077
  install -d -m 700 /var/backups/aria2-onedrive-oneclick
  archive=/var/backups/aria2-onedrive-oneclick/$(date +%Y%m%d-%H%M%S).tar
  docker compose stop
  tar --sparse -cpf "$archive" .env data
  tar -df "$archive"
  docker compose start
)
```

将归档加密后另存至受限的异机存储并记录对应的 Git 提交。定期在空目录试解包，核对 `.env`、rclone 配置、Aria2 会话及下载文件，使用 `docker compose config --quiet` 检查恢复的配置。不要同时启动恢复副本。站点文件由脚本重新生成，不进备份。已移到 OneDrive 的内容须在远端另行保护。

## 恢复

1. 在新服务器上运行 keepraw/ops 的 [`host/bootstrap.sh`](https://github.com/keepraw/ops/blob/main/host/bootstrap.sh)。
2. 按“首次部署”克隆项目到 `/opt/aria2-onedrive-oneclick`，进入目录并切到备份对应的提交。
3. 将解密后的归档放到 `/root/restore.tar`，在项目目录执行 `tar -xpf /root/restore.tar` 恢复 `.env` 和 `data/`。
4. 执行 `docker compose up -d` 启动服务。
5. 执行 `bash upgrade.sh --site-only` 重新生成站点配置，验证并重新加载 Caddy。
6. 将域名的 DNS 记录指向新服务器。

## 下线

```bash
cd /opt/aria2-onedrive-oneclick
bash uninstall.sh
```

脚本移除本站并验证、重载 Caddy，再执行 `docker compose down`。保留 `.env` 和 `data/`，不再提供 `--purge`。永久下线时删除对应的 DNS 记录，撤销可选的 BT 端口放行，更新 keepraw/ops 的[端口登记表](https://github.com/keepraw/ops/blob/main/registry.md#端口登记)。确认备份和远端文件完整后再单独处置本地数据与凭据。
