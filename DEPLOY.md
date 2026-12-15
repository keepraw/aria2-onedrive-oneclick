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
| 数据 | `data/config/` 存放 Aria2 配置、会话、上传脚本和 rclone 凭据，`data/downloads/` 存放下载和进度文件，`data/webui/` 是重新生成的网页入口和含密钥的启动配置。无具名卷 |
| 密钥 | `.env` 中的 `ARIA2_RPC_SECRET` 和 `WEBUI_PASSWORD_HASH`，`data/webui/site.*/webui.json` 中的 RPC 密钥副本，`data/config/rclone.conf` 中的 OAuth 凭据 |
| 依赖的外部服务 | DNS、OneDrive、镜像仓库和上游初始化脚本下载源 |

宿主机 `/etc/caddy/Caddyfile` 只保留 `import sites/*.caddy`。项目只生成 `/etc/caddy/sites/aria2-onedrive-oneclick.caddy`。Caddy 管理证书，先对整个 HTTPS 站点执行 [HTTP Basic 认证](https://caddyserver.com/docs/caddyfile/directives/basic_auth)，包括静态资源、启动配置和 WebSocket 握手。它从本机受限目录提供入口、`/webui.js` 和 `/webui.json`，将 `/jsonrpc` 转发到 8141，其余资源转发到 8140。回环连接用 HTTP，不向容器转发浏览器的认证头和 Cookie。不要把回环端口映射到公网或在其他站点转发。端口冲突时先排查占用，脚本不会改用其他端口。

## 首次部署

已有 `/opt/aria2-onedrive` 的用户直接看下方“从旧目录迁移”。新安装从仓库克隆开始，旧版管道安装命令和单独下载的脚本已停用。以下命令在 root 的私密终端执行。

1. 在新服务器运行 keepraw/ops 的 [`host/bootstrap.sh`](https://github.com/keepraw/ops/blob/main/host/bootstrap.sh)，确认 Docker、Compose 插件和宿主机 Caddy 可用，安装 Git、OpenSSL 和 jq。Caddy 服务使用 `caddy` 用户和组，需要能穿过 `/opt` 和项目目录。已有其他网站时先安排好 80、443 的共用入口，项目脚本不会迁移其他网站。
2. 放通 TCP 80 和 443。将专用域名的 A 记录指向主机，仅在 IPv6 可达时添加 AAAA。使用纯 DNS 解析，浏览器直接与宿主机 Caddy 建立 TLS 连接。不要通过会解密 HTTPS 的第三方代理、CDN 或 Tunnel 传递登录凭据和 RPC 数据。
3. 克隆仓库并运行安装脚本。缺少 `.env` 时脚本会按示例创建，权限为 600。

```bash
git clone https://github.com/keepraw/aria2-onedrive-oneclick.git /opt/aria2-onedrive-oneclick
cd /opt/aria2-onedrive-oneclick
bash install.sh
```

按提示输入完整域名（例如 `dl.example.com`），不加协议、端口或路径。再输入两次独立的 WebUI 强密码（12–72 字节）。密码从终端读取，输入时不回显，脚本只保存 bcrypt 哈希。请自行保管密码。首次安装时留空的 `ARIA2_RPC_SECRET` 会用 OpenSSL 生成 32 字节随机值，不会显示在终端。

安装会优先复用项目内或 root 的 rclone 配置，默认选择 `o`，其次是唯一的 remote，否则提示选择。可事先将专用配置放在 `data/config/rclone.conf`，权限设为 600。没有配置时，在交互菜单中创建 OneDrive remote。无浏览器的主机按提示在有浏览器的电脑上运行 `rclone authorize`，将结果粘回授权提示，保存并退出菜单。不要记录或转发令牌。

如需无人值守安装，预先提供权限为 600 的 `.env` 和可自动选定 remote 的项目 rclone 配置。在可信终端用 `caddy hash-password --algorithm bcrypt` 交互生成哈希。将完整哈希用一对英文单引号包裹后写在 `WEBUI_PASSWORD_HASH=` 后，防止 Compose 展开其中的 `$`。同时填写 `DOMAIN`。不要填写明文密码或将密码放进命令参数。缺少必填信息且没有控制终端时，脚本会退出。

脚本验证远端访问，默认创建 `RemoteDownloads`，再启动两个服务并更新站点。辅助 rclone 容器只用于配置和检查。实际上传由 Aria2 Pro 的 `SPECIAL_MODE=rclone` [完成钩子](https://github.com/P3TERX/aria2.conf/blob/master/upload.sh)执行。

三个镜像均固定到多架构摘要。Aria2 Pro 同时标注了[对应的版本 202209060423](https://hub.docker.com/layers/p3terx/aria2-pro/202209060423/images/sha256-41eb2a91901b7b612f7eb87a617ad05aa02e3f7ed0b7e9531e805818608f99ca)。[上游镜像初始化](https://github.com/P3TERX/Aria2-Pro-Docker/blob/master/rootfs/etc/cont-init.d/18-mode)仍需联网安装 rclone 和获取缺少的脚本。

请使用可信的独立主机，限制本机账号和 Docker 权限。WebUI 启动配置通过管道生成，站点文件和启动文件仅允许 root 和 `caddy` 组读取。Aria2 Pro 仍通过容器环境读取密钥。它的[初始化脚本](https://github.com/P3TERX/Aria2-Pro-Docker/blob/master/rootfs/etc/cont-init.d/28-fix)和[下载钩子](https://github.com/P3TERX/aria2.conf/blob/master/core)可能在容器内将密钥短暂带入子进程参数。不要公开进程列表、容器环境或调试输出。

### 登录与验收

直接打开 `https://dl.example.com/`，把示例域名换成实际域名。在浏览器的登录框输入 **`admin`** 和安装时设置的密码。首次使用请允许本站存储。浏览器会复用这次登录，AriaNg 自动连接 `wss://dl.example.com:443/jsonrpc`。无需在 AriaNg 里填写连接参数，本站 RPC 密钥栏留空即可。

脚本从固定镜像复制 AriaNg 入口，在加载 [AriaNg 设置服务](https://github.com/mayswind/AriaNg/blob/1.3.15/src/scripts/services/ariaNgSettingService.js) 和 [RPC 服务](https://github.com/mayswind/AriaNg/blob/1.3.15/src/scripts/services/aria2RpcService.js) 前先获取同源启动配置。Caddy 要求启动请求带有专用请求头，拒绝跨站请求，禁止缓存。RPC 还要求 `Origin` 精确匹配 `https://域名`。启动脚本只为本站 WSS 连接在内存中提供密钥，不把它写入地址、浏览历史、浏览器存储或 AriaNg 调试日志。**任何能登录的人都能获取 RPC 密钥并控制下载**。只在可信设备使用，不要分享网页网络记录、启动配置或完整 Compose 输出。

原版 AriaNg 的本站默认端口 6800 和本站 443 的旧配置会自动切换到 WSS，保留界面偏好和其他服务器条目。已有自定义地址会保留，本站的安全策略限制连接到其他域名。如打开后仍指向自定义服务器，可先在全新浏览器配置或隐私窗口验证。需要重新初始化时清除该域名的站点数据后再登录，这会清除该域名的所有 AriaNg 设置。

```bash
docker compose ps
curl -fsS http://127.0.0.1:8140/ -o /dev/null
for path in / /webui.js /webui.json /jsonrpc; do
  curl -sS -o /dev/null -w '%{http_code}\n' "https://dl.example.com$path"
done
curl -fsS --user admin https://dl.example.com/ -o /dev/null
```

四个匿名请求均应返回 401。最后一条命令会单独提示输入 WebUI 密码，正确时应成功。用新浏览器会话登录，确认 AriaNg 显示已连接、刷新后仍连接，下载一个小测试文件，核对 OneDrive 的目标目录和本地文件移除情况。若 WSS 握手反复返回 401，关闭该站点的所有标签页，用新的浏览器会话从 HTTPS 根地址重新登录。不要将凭据添加到 URL。

如需 BT 公网入站，只在 `.env` 中取消 `COMPOSE_FILE=compose.yaml:compose.bt.yaml` 的注释，执行 `docker compose up -d` 并核对防火墙。该文件仅给原有 Aria2 服务增加 TCP 和 UDP 6888。关闭时注释该行，重新执行同一命令并撤销防火墙放行。网页和 RPC 不需要这些端口。

## 升级

先记录当前 `git rev-parse HEAD` 并按“备份”保存数据。日常升级在新目录运行以下命令。

```bash
cd /opt/aria2-onedrive-oneclick
git pull --ff-only
bash upgrade.sh
```

首次从无 WebUI 密码的版本升级，请在私密终端运行。脚本会提示设置密码，域名缺失时也会询问。日常升级复用原哈希和 RPC 密钥，保留 rclone 凭据、下载和上传设置。脚本检查 Compose 配置和 `script.conf` 选定的 remote，拉取固定镜像并启动服务。只改域名时修改 `.env` 的 `DOMAIN` 后执行 `bash upgrade.sh --site-only`，重新检查 DNS 和登录。

### 更改或忘记 WebUI 密码

在项目目录的 root 私密终端执行以下命令。两个容器需要正在运行。

```bash
bash upgrade.sh --reset-password
```

输入两次新密码。该操作无需旧密码，不重建容器，也不改变 RPC 密钥。浏览器可能保留旧的 Basic 凭据，请关闭原会话，在新会话中用 `admin` 和新密码登录。若怀疑凭据已泄露，还应轮换 RPC 密钥。

每次更新都会单独生成一套受限的 `data/webui/site.*` 文件。脚本核对容器的 RPC 密钥，先执行 `caddy validate --config /etc/caddy/Caddyfile`，通过后再执行 `systemctl reload caddy`。重载成功才将交互输入的域名和密码哈希写入 `.env`，随后清理旧启动文件。验证、重载或保存凭据失败会恢复旧站点文件，若已尝试重载还会验证并尝试重载原配置。首次部署失败会撤掉新站点。若回退重载也失败，需立即检查 Caddy 运行状态和实际登录结果。旧站点可能没有认证，修复前请限制公网访问。

站点回退不撤销手工编辑或容器变更。主动轮换 RPC 密钥时，先暂停任务、等待上传结束并备份，执行 `bash uninstall.sh` 撤下入口和容器，在私密环境将 `.env` 的 `ARIA2_RPC_SECRET` 换成新的 32 字节随机十六进制值，再执行 `bash upgrade.sh` 并刷新网页。不要用 `--site-only` 修改 RPC 密钥。若需回退版本，先停新服务，切回记录的提交，必要时从备份恢复配置和数据，再启动并验收。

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

3. `migrate.sh` 只复制 `.env`、`config/` 和 `downloads/`，后两者进入 `data/`。旧项目还有容器或目标已存在时拒绝迁移。脚本仅在副本中取消旧安装器的 `upload-log=/config/upload.log`，保留 `drive-name`、`drive-dir`、`rclone.env`、会话和下载进度。脚本不跟随顶层软链接，自定义挂载请在停机期间将实际内容复制到对应目录，核对容器路径 `/config` 和 `/downloads`。核对新 `.env` 中的 `DOMAIN` 和 `data/config/script.conf` 的逐行配置，保留原 RPC 密钥。迁移后默认不开放 6888。
4. 在新目录执行 `docker compose config --quiet` 和 `docker compose pull`。原来用 Tunnel 时，撤下指向 Tunnel 的 CNAME，改为直达主机的 A 和可用的 AAAA。若记录由 Tunnel 管理，先解除该主机名的绑定，保留连接器和凭据供回退。确认纯 DNS 解析生效后执行 `bash upgrade.sh`，按提示设置 WebUI 密码和缺失的域名，按“登录与验收”检查 HTTPS、WSS 和上传。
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
  tar --sparse --exclude=data/webui -cpf "$archive" .env data
  tar -df "$archive"
  docker compose start
)
```

将归档加密后另存至受限的异机存储并记录对应的 Git 提交。定期在空目录试解包，核对 `.env` 中的密码哈希与 RPC 密钥、rclone 配置、Aria2 会话及下载文件，使用 `docker compose config --quiet` 检查恢复的配置。不要同时启动恢复副本。Caddy 站点文件和 `data/webui/` 由脚本重新生成，不进备份。已移到 OneDrive 的内容须在远端另行保护。

## 恢复

1. 在新服务器上运行 keepraw/ops 的 [`host/bootstrap.sh`](https://github.com/keepraw/ops/blob/main/host/bootstrap.sh)，备好 Git、OpenSSL 和 jq。
2. 按“首次部署”克隆项目到 `/opt/aria2-onedrive-oneclick`，进入目录并切到备份对应的提交。
3. 将解密后的归档放到 `/root/restore.tar`，在项目目录执行 `tar -xpf /root/restore.tar` 恢复 `.env` 和 `data/`。
4. 执行 `docker compose up -d` 启动服务。
5. 执行 `bash upgrade.sh --site-only` 重新生成启动文件和站点配置，验证并重新加载 Caddy。
6. 将域名的 DNS 记录指向新服务器。

## 下线

```bash
cd /opt/aria2-onedrive-oneclick
bash uninstall.sh
```

脚本移除本站并验证、重载 Caddy，清理生成的启动文件，再执行 `docker compose down`。保留 `.env`、`data/config/` 和 `data/downloads/`，不再提供 `--purge`。永久下线时删除对应的 DNS 记录，撤销可选的 BT 端口放行，更新 keepraw/ops 的[端口登记表](https://github.com/keepraw/ops/blob/main/registry.md#端口登记)。确认备份和远端文件完整后再单独处置本地数据与凭据。
