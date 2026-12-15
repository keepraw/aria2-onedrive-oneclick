# 部署 keepraw-download

本项目遵循 [keepraw/ops 部署规范](https://github.com/keepraw/ops/blob/main/DEPLOY-STANDARD.md)。

## 基本信息

| 项目 | 配置 |
| --- | --- |
| 仓库 | [keepraw/keepraw-download](https://github.com/keepraw/keepraw-download) |
| Compose 项目 | `keepraw-download` |
| 域名 | `.env` 中的 `DOMAIN`，例如 `dl.example.com` |
| 服务器 | 域名指向的 Debian 或 Ubuntu 主机，amd64 或 arm64 |
| 目录 | `/opt/keepraw-download` |
| 备份 | `/var/backups/keepraw-download/` |
| 本机端口 | `127.0.0.1:8140` 到 AriaNg 6880，`127.0.0.1:8141` 到 Aria2 RPC 6800，8142–8149 预留 |
| 公网端口 | 宿主机 Caddy 独占 80、443。可选的非 HTTP 例外为 BitTorrent TCP 和 UDP 6888，默认关闭 |
| 数据 | `data/config/` 存放 Aria2 配置、会话、上传脚本和 rclone 凭据，`data/downloads/` 存放下载和进度文件，`data/webui/` 是重新生成的网页入口和含密钥的启动配置。无具名卷 |
| 密钥 | `.env` 中的 `ARIA2_RPC_SECRET` 和 `WEBUI_PASSWORD_HASH`，`data/webui/site.*/webui.json` 中的 RPC 密钥副本，`data/config/rclone.conf` 中的 OAuth 凭据 |
| 依赖的外部服务 | DNS、OneDrive、镜像仓库和上游初始化脚本下载源 |

宿主机 `/etc/caddy/Caddyfile` 只保留 `import sites/*.caddy`。项目只生成 `/etc/caddy/sites/keepraw-download.caddy`。Caddy 管理证书，先对整个 HTTPS 站点执行 [HTTP Basic 认证](https://caddyserver.com/docs/caddyfile/directives/basic_auth)，包括静态资源、启动配置和 WebSocket 握手。它从本机受限目录提供入口、`/webui.js` 和 `/webui.json`，将 `/jsonrpc` 转发到 8141，其余资源转发到 8140。回环连接用 HTTP，不向容器转发浏览器的认证头和 Cookie。不要把回环端口映射到公网或在其他站点转发。端口冲突时先排查占用，脚本不会改用其他端口。

## 仓库改名顺序

1. 先在现有仓库的待审工作树中检查脚本和本文，直接运行 `bash tests/deploy.sh`。该测试用本地副本模拟下载、克隆和安装，无需新仓库地址，也无需访问服务器。不要在旧部署目录拉取改名版本。
2. 准备好应用的 `main` 和 keepraw/ops 的[端口登记表](https://github.com/keepraw/ops/blob/main/registry.md#端口登记)。登记项目、仓库、目录和站点改用 `keepraw-download`，沿用原域名和端口段，不重复分配。先确认是否已有部署，安排好迁移和回退窗口。
3. **最后由仓库所有者亲自在 GitHub 将仓库改名为 `keepraw-download`**。改名前新仓库、Raw 地址和脚本内的克隆地址可能返回 404。旧地址即使能跳转也不能保证取到正确版本。改名后核对上表地址和 `main/bootstrap.sh` 的内容，确认无误再使用下方命令。改仓库名不会迁移服务器上的文件或容器。

## 首次部署

### 一条命令安装

一键入口仅供首次安装。已有 `/opt/aria2-onedrive` 或 `/opt/aria2-onedrive-oneclick` 请按[从旧目录迁移](#从旧目录迁移仅一次)操作。已部署到 `/opt/keepraw-download` 请看[升级](#升级)。下方命令在[仓库改名](#仓库改名顺序)后使用。

1. 准备一台使用 systemd、apt、Bash 和 curl 的新主机。支持 [Debian](https://docs.docker.com/engine/install/debian/) 12、13 和 [Ubuntu](https://docs.docker.com/engine/install/ubuntu/) 22.04、24.04、26.04 LTS，架构为 amd64 或 arm64。主机需要能访问 GitHub、软件源、镜像仓库和 OneDrive。
2. 让专用域名的 A 记录直达主机，仅在 IPv6 可达时添加 AAAA。在防火墙和云安全组放通 TCP 80、443。保留这两个端口给宿主机 Caddy，确保 TCP 8140、8141 空闲。不要在公网开放回环端口，也不要用会解密 HTTPS 的第三方代理、CDN 或 Tunnel 传递凭据。
3. 在 root 的私密交互终端执行以下命令。SSH 会话须有控制终端。域名解析和防火墙放行需要自行完成。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

输入完整域名（如 `dl.example.com`，不带协议、端口或路径），再输入两次独立的 WebUI 强密码（12–72 字节）。密码不回显，只保存 bcrypt 哈希。按下节提示完成远端选择或首次授权。安装成功后打开终端显示的 HTTPS 地址，以 **`admin`** 和刚设置的密码登录。Caddy 首次申请证书可能需要一点时间。

### 选择或更换远端

[Aria2 Pro](https://github.com/P3TERX/Aria2-Pro-Docker) 以 `SPECIAL_MODE=rclone` 启动。下载完成后，容器内的[上传钩子](https://github.com/P3TERX/aria2.conf/blob/master/upload.sh)读取 `/config/script.conf` 的 `drive-name` 和 `drive-dir`，调用 `rclone move`。它只使用这个目标，不寻找宿主机上正在运行的 rclone 进程，也不向全部远端分发。传输成功的文件会从本地移除，失败的文件留在本地。安装脚本启动的临时 rclone 容器只负责配置、检查和建目录。

- 优先使用项目的 `data/config/rclone.conf`。仅在它不存在时，才复制执行用户（公网安装为 root）的[宿主机配置](https://rclone.org/docs/#config-string)。优先识别 `RCLONE_CONFIG`，有宿主机 rclone 时查询 `rclone config file`，没有时依次查找 `$XDG_CONFIG_HOME/rclone/rclone.conf`、`~/.config/rclone/rclone.conf` 和旧版 `~/.rclone.conf`。复制的是**整个文件和所有远端的凭据**，项目后续独立使用副本。需要隔离账户时按下方手动安装步骤预置专用文件，权限设为 600。
- 新配置没有远端时，在 `rclone config` 菜单用 `n` 新建，取名如 `work`，存储类型选 `onedrive`。容器里无法打开浏览器，询问自动浏览器授权时选 `n`。在有浏览器和 rclone 的电脑执行菜单给出的 `rclone authorize` 命令，登录微软账户，将授权结果粘回服务器的 `config_token>` 提示，选对网盘，确认保存后用 `q` 退出。见 [rclone 无浏览器授权说明](https://rclone.org/remote_setup/)。请勿录屏、记录终端或分享令牌。
- 仅有一个远端时自动使用它。多个时列出名称，即使包含 `o:` 也要明确选择。看到 `work:` 就输入 `work`，区分大小写。请确认选中的是目标 OneDrive 账户，脚本不会按名称推断存储类型。安装会检查访问权限，新建 `RemoteDownloads` 并把 `drive-name=work` 和 `drive-dir=/RemoteDownloads` 分行保存到 `data/config/script.conf`。
- 已有 `script.conf` 时保留原选择和目录，迁移和升级也沿用。名称不匹配时会停止，请核对项目副本，避免把同名的另一个账户当作原账户。无终端时无法授权或选择多个远端。

**更换目标**时先暂停任务、等待上传结束并按“备份”保存数据。进入项目目录，用 `docker compose exec -T aria2 rclone listremotes` 确认项目里的名称。需要新授权时在私密终端执行 `docker compose exec aria2 rclone config` 新增远端，保留旧账户。先检查新账户和目标目录，下面以 `work` 为例。

```bash
docker compose exec -T aria2 rclone lsd -- work: >/dev/null
docker compose exec -T aria2 rclone mkdir -- work:RemoteDownloads
```

两项都成功后执行 `docker compose stop aria2`，只修改 `data/config/script.conf` 内唯一的 `drive-name=work` 和 `drive-dir=/RemoteDownloads` 两行，按实际名称和目录替换。执行 `docker compose start aria2`，用一个小文件验证去向，再恢复任务。切换不会迁移旧远端的文件。若选错，请暂停任务、检查两端文件并恢复原设置。

### 主机初始化和中断恢复

入口先检查系统、目录和端口，缺少 `ss` 时通过 apt 补装 iproute2。它补齐所需的 Git、jq 和 OpenSSL 后，在临时目录克隆本仓库的 `main` 分支。新主机没有 Caddy 和相关配置时，下载[固定版本的 ops 初始化脚本](https://github.com/keepraw/ops/blob/7c03128049afa53bcfafb4f114d33aad4ef769f8/host/bootstrap.sh)，核对 SHA-256 后执行。该脚本配置软件源，安装缺少的 Docker Engine、Compose 插件和宿主机 Caddy，交给 systemd 启动。不会自动卸载冲突软件包。

已有 Caddy 的主机须先符合 ops 规范，Caddy 2 正由 systemd 管理，`caddy` 用户和组能穿过 `/opt` 和项目目录。需有可用的本机 Docker 默认套接字和 Compose v2 或更新的插件。入口不会在已有 Caddy 上运行 ops 初始化或改写主配置。若初始化中断留下软件源或服务，请先按 ops 规范核对现有配置，补齐缺少的软件，确认 `docker compose version`、`docker ps` 和 `systemctl is-active caddy` 正常。已有自定义入口或端口冲突时须先协调现有服务。

主机检查通过后，入口将完整仓库放到 `/opt/keepraw-download`，进入目录执行 `bash install.sh`。所有交互从 `/dev/tty` 读取。上面的 Bash 命令启用 `pipefail`，下载或安装失败均返回非零状态。

已有新旧目录、同名站点或关联容器（含已停止）时，入口拒绝覆盖或拉取更新。安装中断后保留已落盘的仓库、配置和下载。先检查报错和文件，确认是本次克隆的完整仓库后进入目录。没有旧项目、新站点、容器、`data/config/aria2.conf` 或会话时可继续 `bash install.sh`。已有本站容器或 Aria2 状态且项目数据完整时按“升级”执行 `bash upgrade.sh`。缺少数据时先恢复备份。只有站点重载成功后才保存交互输入的域名和密码哈希，中断后可能需要重新输入。

### 手动安装和预置配置

若需预置独立凭据，先准备好符合上述要求的 Docker、Compose、宿主机 Caddy、Git、OpenSSL、iproute2 和 jq，再克隆仓库。管理脚本只使用本机默认 Docker 套接字，请取消 `DOCKER_HOST` 和 `DOCKER_CONTEXT`。

```bash
git clone https://github.com/keepraw/keepraw-download.git /opt/keepraw-download
cd /opt/keepraw-download
```

放好专用 `data/config/rclone.conf` 后运行 `bash install.sh`。项目配置须能在容器中独立使用，依赖宿主机密码提示或外部文件的配置无法直接复用。缺少 `.env` 时按示例创建，权限为 600。首次安装会为留空的 `ARIA2_RPC_SECRET` 生成独立的 32 字节随机值，不在终端显示。默认时区为 `Asia/Shanghai`。

无人值守时请提供只有目标远端的项目配置，预置权限为 600 的 `.env` 并填写 `DOMAIN`。在可信终端执行 `caddy hash-password --algorithm bcrypt` 交互生成哈希。将完整哈希用一对英文单引号包裹后写在 `WEBUI_PASSWORD_HASH=` 后，防止 Compose 展开其中的 `$`。不要填写明文密码或将密码放进命令参数。请直接运行仓库中的 `bash install.sh`，管道入口始终需要终端。

三个镜像均固定到多架构摘要。Aria2 Pro 同时标注了[对应的版本 202209060423](https://hub.docker.com/layers/p3terx/aria2-pro/202209060423/images/sha256-41eb2a91901b7b612f7eb87a617ad05aa02e3f7ed0b7e9531e805818608f99ca)。[上游镜像初始化](https://github.com/P3TERX/Aria2-Pro-Docker/blob/master/rootfs/etc/cont-init.d/18-mode)仍需联网安装 rclone 和获取缺少的脚本。

请使用可信的独立主机，限制本机账号和 Docker 权限。WebUI 启动配置通过管道生成，站点文件和启动文件仅允许 root 和 `caddy` 组读取。Aria2 Pro 仍通过容器环境读取密钥。它的[初始化脚本](https://github.com/P3TERX/Aria2-Pro-Docker/blob/master/rootfs/etc/cont-init.d/28-fix)和[下载钩子](https://github.com/P3TERX/aria2.conf/blob/master/core)可能在容器内将密钥短暂带入子进程参数。不要公开进程列表、容器环境或调试输出。

### 登录与验收

以下操作在项目目录 `/opt/keepraw-download` 和浏览器中完成。直接打开 `https://dl.example.com/`，把示例域名换成实际域名。在浏览器的登录框输入 **`admin`** 和安装时设置的密码。首次使用请允许本站存储。浏览器会复用这次登录，AriaNg 自动连接 `wss://dl.example.com:443/jsonrpc`。无需在 AriaNg 里填写连接参数，本站 RPC 密钥栏留空即可。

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

### 本地测试

仅在本机测试时，使用有 Docker、Compose 插件和 OpenSSL 的 Linux 主机，在新克隆的测试仓库中用测试账户运行以下命令。准备步骤也会访问远端并创建目录，勿误用生产账户。

```bash
bash install.sh --prepare
docker compose up -d
```

这个模式不配置 Caddy、域名或网页登录。直接打开 <http://127.0.0.1:8140>，在原版 AriaNg 中选择 WebSocket，关闭 SSL，主机填 `127.0.0.1`，端口填 `8141`，路径填 `/jsonrpc`。在本机私下从 `.env` 读取 `ARIA2_RPC_SECRET` 填入密钥栏。不要转发这些端口。停止用 `docker compose down`。公网安装无需这些步骤。

### 离线测试

在有 Bash、util-linux、OpenSSL、Docker Compose、Caddy、jq、Python 3 和 libcrypt 的 Debian 或 Ubuntu 主机运行 `bash tests/deploy.sh`。它包含 `bash tests/bootstrap.sh`，用临时目录、命令替身和伪终端验证管道安装、远端选择、密码保护、迁移、升级、站点回退和下线。配置解析使用实际的 Compose 和 Caddy，无需 root、Docker 守护进程或真实凭据，不运行真实 ops 初始化。

用 Node.js 20 或更新版本和 [AriaNg 1.3.15 源码](https://github.com/mayswind/AriaNg/tree/1.3.15) 运行 `node tests/webui.mjs /path/to/AriaNg`，检查首次连接、设置保留、密钥轮换和错误处理。

## 升级

仅适用于已经部署到 `/opt/keepraw-download` 的实例。若仍在旧目录运行，请先[离线迁移](#从旧目录迁移仅一次)当前使用的那一份。先记录当前 `git rev-parse HEAD` 并按“备份”保存数据。日常升级在新目录运行以下命令。

```bash
cd /opt/keepraw-download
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

先安排停机窗口。全程保留旧版本、目录、凭据和备份，停用会自动拉起旧项目的定时任务。不要在旧目录拉取新版、直接改目录名、运行旧卸载脚本或用新安装命令覆盖。两套服务共用域名和端口，且会移动下载文件，**任何时候只运行一套**。

| 旧目录和默认 Compose 项目名 | 需要迁移的内容 | 原入口 |
| --- | --- | --- |
| `/opt/aria2-onedrive-oneclick`，`aria2-onedrive-oneclick` | `.env`、`data/`，含已有 WebUI 哈希和可选 BT 设置 | 宿主机 `sites/aria2-onedrive-oneclick.caddy` 指向旧 `data/webui/site.*` |
| `/opt/aria2-onedrive`，`aria2-onedrive` | `.env`、`config/`、`downloads/` | 可能有容器内 Caddy、Cloudflare Tunnel 或自建入口 |

#### 1. 确认来源并准备新仓库

在本机 root 私密 Bash 终端核对目录、Compose 文件、实际挂载、站点和 DNS。记录原版本、端口、TTL、Tunnel 路由和自动启动方式。用下面的命令分别查项目名和工作目录，避免漏掉换过目录、使用过 `-p` 或已停止的容器。不要输出完整的容器环境、配置或日志。

```bash
check_download_containers() {
  local name label
  for name in aria2-onedrive aria2-onedrive-oneclick keepraw-download; do
    for label in "project=$name" "project.working_dir=/opt/$name"; do
      docker ps -a --filter "label=com.docker.compose.$label" \
        --format '{{.ID}} {{.Status}} {{.Label "com.docker.compose.project"}} {{.Label "com.docker.compose.project.working_dir"}}' || return 1
    done
  done
}
check_download_containers
```

同一容器可能列出两次。检查失败、来源不明、两套都有数据或目标已有部署时先停下来核实，不合并数据。若目录、项目名或挂载自定义，按实际标签和原 Compose 文件停机，另备份真实挂载内容。软链接和外部挂载须先整理成表中的独立真实目录。没有旧部署才使用首次安装。

确认目标没有目录、站点和容器，预留冷备份和完整数据副本所需空间。按“手动安装和预置配置”准备主机，**只克隆**改名后的仓库，不创建 `.env` 或 `data/`。若旧 Caddy 占用 80、443，先等旧服务下线再完成宿主机 Caddy 初始化。不得覆盖其他站点或抢占共用入口。

```bash
test ! -e /opt/keepraw-download && test ! -L /opt/keepraw-download &&
  git clone https://github.com/keepraw/keepraw-download.git /opt/keepraw-download
```

#### 2. 停止旧服务并做冷备份

以下各段在同一终端依次执行，**任一步失败立即停止**。示例来源是已使用宿主机 Caddy 的版本。最早版本将第一行改成 `old=aria2-onedrive`。先暂停下载、等待上传结束，禁止新任务。

```bash
old=aria2-onedrive-oneclick
src=/opt/$old
old_site=/etc/caddy/sites/$old.caddy
disabled=$old_site.disabled-keepraw-download
(
  set -e
  cd "$src"
  docker compose -p "$old" --profile tunnel stop
  umask 077
  install -d -m 700 /var/backups/keepraw-download
  backup=$(mktemp -d /var/backups/keepraw-download/"$old".XXXXXXXX)
  echo "$backup"
  tar --sparse --exclude=./.git -cpf "$backup/source.tar" .
  tar -df "$backup/source.tar"
  if [[ -e $old_site || -L $old_site ]]; then
    [[ -f $old_site && ! -L $old_site ]]
    cp -p "$old_site" "$backup/"
    cmp -s "$old_site" "$backup/$old.caddy"
  fi
)
```

记录输出的备份目录，核对内容并加密另存到受限异机存储。迁移冷备份包含旧启动文件、配置、令牌和密钥，旧站点回退时要配套使用。确认备份可恢复后，在**旧目录**执行 `down`，包含可能存在的 Tunnel，保留卷和数据。仅 `stop` 仍会留下容器。

```bash
(cd "$src" && docker compose -p "$old" --profile tunnel down)
check_download_containers
ss -H -ltn '( sport = :8140 or sport = :8141 )'
```

两个检查都应成功且无输出。若仍有容器，核实原项目名、目录和配置文件后对所属项目执行 `down`，不要批量清理。检查是否有其他程序或 Docker 发布占用了 8140、8141，以及启用 BT 时的 TCP、UDP 6888。

#### 3. 撤下旧站点

已部署宿主机站点时，确认下方文件确属旧项目并已备份，再将它移出 `sites/*.caddy` 的匹配范围。保留原目录下的 `data/webui/` 原件。**不要简单改成新站点名**，其中的绝对路径仍指向旧目录。没有宿主机站点的旧容器版跳过本段命令。应有的站点缺失、存在其他同域名配置或两个旧站点都在时，先核对归属并分别备份处理。

```bash
(
  set -e
  main=/etc/caddy/Caddyfile
  [[ -f $old_site && ! -L $old_site && ! -e $disabled && ! -L $disabled ]]
  mv -nT "$old_site" "$disabled"
  [[ ! -e $old_site && -f $disabled ]]
  if ! caddy validate --config "$main" || ! systemctl reload caddy; then
    mv -nT "$disabled" "$old_site"
    [[ ! -e $disabled && -f $old_site ]]
    caddy validate --config "$main" && systemctl reload caddy
    exit 1
  fi
)
```

确认宿主机 Caddy 已按规范启动，旧域名没有仍在工作的旧路由。验证或重载失败时检查文件和实际服务状态，恢复旧入口后再安排切换。新脚本不会自动移动任何旧站点或停止旧容器。

#### 4. 复制、核对、启动

```bash
cd /opt/keepraw-download
bash migrate.sh "$old"
```

仅一个旧目录时也可直接执行 `bash migrate.sh`。若同时保留两份旧目录，必须明确指定当前数据来源。脚本拒绝已有的目标 `.env`、`data/`、站点或容器，检查两个旧项目的站点及容器。它只复制数据，不启动服务。复制失败时保留原件，检查新目录和残留的 `.migration.*`，不要将不完整的副本当成恢复源。

- 两个版本都保留 `.env` 和原有 RPC 密钥。核对原域名、密码哈希、时区、`rclone.conf`、`rclone.env`、`script.conf` 中唯一的 `drive-name` 与 `drive-dir`、会话、隐藏进度文件和下载。用 `cmp -s` 私下核对敏感文件，不要打印内容。若设置过自定义 `COMPOSE_PROJECT_NAME` 或绝对 `COMPOSE_FILE`，在副本中核对并改回本项目名和相对路径。
- 已使用 `data/` 的版本保留该树中的数据和设置，跳过可再生成的 `data/webui/`。原有 `COMPOSE_FILE=compose.yaml:compose.bt.yaml` 继续生效，不要重复添加。最早版本的 `config/` 和 `downloads/` 进入 `data/`，仅在副本中去掉旧的 `upload-log=/config/upload.log`。该版原 Compose 硬编码的 6888 映射需按原使用意图在新 `.env` 显式启用上述 BT 配置，否则保持关闭。
- 原 Tunnel 用户保留旧凭据供回退，解除该主机名的旧路由和 CNAME，改为同一域名直达服务器的 A 和可用的 AAAA。使用宿主机 Caddy 的版本沿用原域名和 DNS。

确认配置和解析后执行以下命令。首次启动用完整升级流程。脚本再次检查旧容器和站点，沿用已有远端和登录信息，仅在缺少哈希或域名时提示输入。它会生成指向新 `data/webui/site.*` 的 `keepraw-download.caddy`，验证整个 Caddy 配置并重载。该文件首行是 `# Managed by keepraw-download`。同名文件缺少此标记时脚本拒绝接管，先核实来源，备份后按第 3 步处理冲突站点。

```bash
cd /opt/keepraw-download
docker compose config --quiet && bash upgrade.sh
check_download_containers
```

此时只应列出 `keepraw-download` 和 `/opt/keepraw-download` 的两个服务。按[登录与验收](#登录与验收)核对 HTTPS、认证、WSS、BT 选择和小文件上传，再恢复任务和更新备份任务。过了回退窗口，确认备份可恢复后再单独处置旧数据、停用的站点和本项目专用的 Tunnel 凭据，不能影响共用连接器。

#### 5. 回退

站点写入失败会撤销本次站点变更，容器可能已经启动。若新服务已尝试启动，先在 `/opt/keepraw-download` 运行 `bash uninstall.sh`。如无法下线，核实新项目归属后在新目录单独执行 `docker compose -p keepraw-download down`，并备份、撤下残留的新站点，验证和重载 Caddy。再次执行 `check_download_containers`，确认无新旧容器、端口空闲、新站点已撤下且重载成功。保留新目录，核对切换期间新增的下载、刷新过的令牌和已上传的文件，避免丢失或重复处理。

恢复时只使用原目录和版本。确保原 `.env`、数据和旧站点引用的启动文件完整，必要时从冷备份恢复到空目录，保持原路径和权限。先执行 `(cd "$src" && docker compose -p "$old" up -d)`，原来启用了 Tunnel 才加 `--profile tunnel`，连接器正常后恢复其原路由和 DNS。若旧入口独占 80、443，须先协调端口归属。之前撤下了宿主机站点时再执行以下命令，核对登录和下载。

```bash
(
  set -e
  [[ -f $disabled && ! -L $disabled && ! -e $old_site && ! -L $old_site ]]
  mv -nT "$disabled" "$old_site"
  [[ ! -e $disabled && -f $old_site ]]
  caddy validate --config /etc/caddy/Caddyfile
  systemctl reload caddy
)
```

## 备份

每天及升级前暂停任务，等待上传结束。以下命令在项目目录中停机打包并对照原文件验证。任一步失败应先排查，确认数据完好再启动。

```bash
(
  set -e
  cd /opt/keepraw-download
  umask 077
  install -d -m 700 /var/backups/keepraw-download
  archive=$(mktemp /var/backups/keepraw-download/"$(date +%Y%m%d-%H%M%S)".XXXXXXXX.tar)
  docker compose stop
  tar --sparse --exclude=data/webui -cpf "$archive" .env data
  tar -df "$archive"
  echo "$archive"
  docker compose start
)
```

将归档加密后另存至受限的异机存储并记录对应的 Git 提交。定期在空目录试解包，核对 `.env` 中的密码哈希与 RPC 密钥、rclone 配置、Aria2 会话及下载文件，使用 `docker compose config --quiet` 检查恢复的配置。不要同时启动恢复副本。Caddy 站点文件和 `data/webui/` 由脚本重新生成，不进备份。已移到 OneDrive 的内容须在远端另行保护。

## 恢复

1. 先停止来源服务，确认不会自动重启。在新主机按 keepraw/ops 初始化 Docker 和 Caddy，备好 Git、OpenSSL、iproute2 和 jq。核对没有同名站点、冲突容器或端口占用。
2. 对本项目的日常备份，只执行“手动安装和预置配置”中的 `git clone` 和 `cd`，切到备份对应的提交。恢复时跳过一键安装和 `install.sh`。
3. 将已验证并解密的归档放到 `/root/restore.tar`，权限设为 600。确认全新的项目目录中没有 `.env` 或 `data/`（包括软链接），执行 `tar --keep-old-files -xpf /root/restore.tar`。失败时停止排查，勿在部分恢复的目录启动。
4. 核对上传账户和目录、密钥、域名、BT 选择以及下载进度。将域名指向新服务器，执行 `bash upgrade.sh` 检查配置、启动服务、重新生成启动文件和站点，再按“登录与验收”验证。

若只有旧版备份，例如 `/var/backups/aria2-onedrive-oneclick/` 下的 `.env` 和 `data/`，或早期的 `.env`、`config/` 和 `downloads/`，先在新主机的空旧目录恢复对应布局。保留归档，不启动旧服务，不导入旧站点。完成上面的容器、端口和入口检查后，用新版仓库按[迁移第 4 步](#4-复制核对启动)复制并启动。不要在新目录检出旧项目名的版本启动。

## 下线

```bash
cd /opt/keepraw-download
bash uninstall.sh
```

脚本移除本站并验证、重载 Caddy，清理生成的启动文件，再执行 `docker compose down`。保留 `.env`、`data/config/` 和 `data/downloads/`，不再提供 `--purge`。永久下线时删除对应的 DNS 记录，撤销可选的 BT 端口放行，更新 keepraw/ops 的[端口登记表](https://github.com/keepraw/ops/blob/main/registry.md#端口登记)。确认备份和远端文件完整后再单独处置本地数据与凭据。
