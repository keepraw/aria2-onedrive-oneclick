# 部署 keepraw-download

## 基本信息

本项目遵循 [keepraw/ops 原生服务规范](https://github.com/keepraw/ops/blob/main/DEPLOY-STANDARD.md)。新服务器由 root 安装和管理，systemd 以 root 身份启动 aria2 和 rclone。

| 项目 | 配置 |
| --- | --- |
| 项目目录 | `/opt/keepraw-download`，新安装的属主为 root |
| 系统服务 | `/etc/systemd/system/keepraw-download.service`，新安装使用 `User=root` |
| 公网入口 | 宿主机 Caddy 独占 80、443，站点在 `/etc/caddy/sites/keepraw-download.caddy` |
| 本机回环 | `127.0.0.1:8140` 仅提供原版 AriaNg 静态文件，`127.0.0.1:8141` 为 aria2 RPC，8142–8149 预留 |
| 可选公网端口 | 仅启用 BT 入站时放通 TCP 和 UDP 6888 |
| 持久化数据 | `.env`、`data/config/` 和 `data/downloads/` |
| 可再生成 | `data/AriaNg.zip`、`data/webui/`、`data/config/native.conf` |
| 备份 | `/var/backups/keepraw-download/` 和加密的异机副本 |

请在可信服务器上部署。**root 只应执行自己持有且其他账号不可写的仓库中的脚本。** systemd 对服务启用 `NoNewPrivileges`、只读系统目录和家目录隔离，项目中只有配置和下载目录可写。服务内存上限 1800 MiB，CPU 上限 1.5 核。

`.env` 保存域名、bcrypt 密码哈希、RPC 密钥和运行选项。rclone 会更新 `data/config/rclone.conf` 内的令牌。aria2 使用权限为 600 的 `native.conf`。Caddy 通过 ACL 读取站点启动文件，包括含密钥的 `webui.json`，不能读取 `data/config/`。不要把这些文件、会话和调试输出发给他人。只有可信管理员才能使用网页。

同机的 OpenClaw 等客户端可通过 `http://127.0.0.1:8141/jsonrpc` 调用 aria2。客户端只需能访问该地址并持有 `ARIA2_RPC_SECRET`，无需指定 Linux 用户名或读取项目文件。RPC 密钥允许管理全部任务、修改下载选项和保存路径，只交给可信客户端。

## 首次部署

### 一键安装

适用于使用 systemd 的 Debian 12/13、Ubuntu 22.04/24.04/26.04 LTS，amd64 或 arm64。需要 curl、runuser、可用的发行版软件源和支持 POSIX ACL 的文件系统。先将完整域名解析到本机，检查 IPv4 和 IPv6 记录，放通 TCP 80、443。不要开放 8140、8141。

在 root 的私密 Bash 终端执行，SSH 需分配 TTY。如果当前使用普通账号，可以先单独执行 `su -` 并输入 root 密码，或使用服务商的 root 控制台。执行 `id -u` 确认输出为 `0`。一键安装不需要 sudo，普通账号直接运行会提前退出。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

1. 脚本检查项目目录、站点和端口，通过 apt 补齐工具，克隆 `main`。全新服务器只在本次新装的 Caddy 仍使用默认欢迎页时初始化主配置。已有 Caddy 2 必须由 systemd 管理，主配置仅含 `import sites/*.caddy`。不要为本项目单独安装 Docker。若发行版没有 Caddy 包，先按 [Caddy 官方说明](https://caddyserver.com/docs/install#debian-ubuntu-raspbian) 安装，按上述规范准备好主配置和 sites 目录再运行。
2. 输入域名和两次 WebUI 密码（至少 9 个字符，最多 72 字节）。密码不符合要求或两次输入不一致时，只需重新输入密码。安装器自动生成 RPC 密钥。已有 rclone 远端只有一个时直接使用，有多个时按提示输入名称。没有远端时按 `n` 新建 OneDrive 远端，按提示授权、保存并用 `q` 退出。
3. 脚本验证远端、创建 `RemoteDownloads`，下载并校验 [AriaNg 1.3.15](https://github.com/mayswind/AriaNg/releases/tag/1.3.15) 压缩包。安装和启动 systemd 服务，确认 RPC 认证成功后才发布 Caddy 站点。服务开机自动启动，注销 SSH 不影响运行。
4. 打开安装后显示的 HTTPS 地址，用 `admin` 和刚设置的密码登录。允许浏览器使用站点存储。AriaNg 通过同域 `wss://域名/jsonrpc` 连接，密钥在内存中使用，网页内无需填写。

中断后保留原目录。确认属于本次克隆且没有服务、站点、aria2 配置或会话时，执行 `cd /opt/keepraw-download && git pull --ff-only && bash install.sh` 更新脚本并继续首次安装。已有完整原生数据时按[升级](#升级)操作。站点更新失败时检查原站点和服务状态，首次部署失败可能需要重新输入域名及密码。

### 手动安装

由 root 操作。已有符合上述规范的 Caddy，确认本机没有同名服务、旧站点和端口占用。下列命令只用于目标目录不存在时。

```bash
apt-get update
apt-get install -y --no-remove ca-certificates git curl openssl jq unzip acl iproute2 aria2 rclone
mkdir -m 755 /opt/keepraw-download &&
  git clone https://github.com/keepraw/keepraw-download.git /opt/keepraw-download &&
  cd /opt/keepraw-download
```

要隔离其他 rclone 凭据，先运行下面两条命令，交互创建专用远端。也可把已有专用文件以 600 权限放在同一路径。服务不读取家目录，配置应能独立运行，不能依赖密码提示或家目录内的其他文件。

```bash
install -d -m 700 data data/config
rclone --config "$PWD/data/config/rclone.conf" config
```

运行 `bash install.sh`。项目没有 rclone.conf 时，安装器会查找 `RCLONE_CONFIG` 或 root 的 rclone 配置，复制整个文件及所有远端凭据。请勿让 root 直接使用普通账号可写的配置。之前只在普通账号下授权过 OneDrive 时，可在项目中重新授权。需要预置网页登录信息时，可复制 `.env.example` 为权限 600 的 `.env`，填写 `DOMAIN`，用 `caddy hash-password --algorithm bcrypt` 交互生成哈希，用单引号包裹后填入 `WEBUI_PASSWORD_HASH`。不要在命令行中传递密码。

### 从 Docker 版迁移

旧版必须先用原版本停机，不能直接 `git pull` 后并行启动。以下示例针对原目录为 `/opt/keepraw-download` 的 Compose 部署。记下原版本、站点、域名、BT 选项、远端和下载队列。暂停新任务并等待上传结束，预留足够的复制空间。原目录及备份均应保留到验收完成。

1. 由原部署管理员在旧目录执行 `docker compose stop`，冷备份 `.env`、`data/`、原站点和版本。确认备份可用后，用**旧版本**的 `bash uninstall.sh` 撤下站点和容器。确认没有其他同名容器、自动重启任务或残留转发。将旧目录移到单独的回退路径，例如 `/opt/keepraw-download-rollback`，先确认目标不存在。
2. 将冷备份中的 `.env` 和 `data/` 解包到空的 `/opt/keepraw-download-docker`，由 root 持有，目录和配置文件不能让其他账号写入。使用 root 执行 `tar --no-same-owner --keep-old-files -xpf 备份文件 -C /opt/keepraw-download-docker`。归档须来自可信的停机备份，不要调整原件的属主。
3. 按“手动安装”的第一组命令安装依赖，克隆新仓库。**跳过授权和 install.sh**。在新目录以 root 运行以下命令。

```bash
cd /opt/keepraw-download
bash migrate.sh keepraw-download-docker
```

4. 核对 `.env`、`data/config/script.conf`、`aria2.session` 和下载文件。迁移只复制数据，保留下载进度、远端、域名、密码哈希和 RPC 密钥。会话中的 `/downloads` 目录转换为宿主机路径，旧版标准 BT 映射转换为 `BT_ENABLED=true`。镜像脚本、自定义 aria2.conf、rclone.env 和旧 WebUI 不会执行或导入。含自定义绝对路径、钩子或插件的任务需逐一核对，必要时手动重新添加。
5. 运行 `bash upgrade.sh`，按下方验收。更早的 `/opt/aria2-onedrive`（顶层 config 和 downloads）与 `/opt/aria2-onedrive-oneclick`（data 子目录）也可在备份、停机、撤掉旧入口并准备好可读副本后，向 migrate.sh 传入对应目录名。

回退时先停止新任务，备份新产生的数据、刷新过的凭据和已上传文件清单，执行新版 `bash uninstall.sh`。把新目录移出原路径，确认无残留站点、服务或占用后，将原目录移回原位，由管理员按旧版说明恢复原站点和容器。不要同时启动两份下载队列。

### 验收与运维

```bash
systemctl show keepraw-download.service -p User -p ActiveState
ss -H -ltn '( sport = :8140 or sport = :8141 )'
curl -fsS http://127.0.0.1:8140/ -o /dev/null
for path in / /webui.json /jsonrpc; do
  curl -sS -o /dev/null -w '%{http_code}\n' "https://dl.example.com$path"
done
```

将示例域名换成实际域名。新服务应显示 `User=root` 和 `ActiveState=active`，两个端口只监听 127.0.0.1，未登录请求均返回 401。登录后用一个小文件确认远端目录、内容以及成功后本地文件移除。

上传钩子只移动任务中已选择且完成的普通文件，保留下载目录内的相对路径。失败时检查 `journalctl -u keepraw-download -n 50` 和远端已有文件，未移动的文件留在本地。任务记录还在且文件齐全时可用 `bash upload.sh 任务GID` 重试。若已部分上传、重启或清除记录，先核对两端文件，再用项目的 rclone 配置单独补传缺失文件。不要对整个下载目录执行 move。

切换远端时先暂停任务，等待上传完成并备份。执行 `systemctl stop keepraw-download`。用 `rclone --config "$PWD/data/config/rclone.conf" config` 添加账号，确认远端可访问，再修改 `data/config/script.conf` 的 `drive-name`（不带冒号）和 `drive-dir`（以 / 开头）。运行 `bash upgrade.sh` 并用小文件复验。切换不会搬迁旧文件。

默认关闭 DHT，systemd 通过 SocketBindDeny 限制 6888。主机防火墙仍应默认阻止入站，尤其在不支持 cgroup BPF 的环境。若需要 BT 入站，将 `.env` 中的 `BT_ENABLED` 改为 `true`，运行 `bash upgrade.sh` 并放通 TCP/UDP 6888。停用时先撤销放行。原生版不再从外部更新 tracker 列表。

## 升级

仅用于原生版。等待上传完成并冷备份，记录原提交。root 安装的实例由 root 运行以下命令。旧版由普通账号安装的实例仍由原账号操作，管理系统服务时沿用其 sudo 权限，升级不会更改运行账号。要切换到 root，先用旧版下线，保留原目录以便回退，再按“恢复”从可信备份恢复到 root 新克隆的仓库。请检查会话、远端配置并重新生成原账号已知的 RPC 密钥。

```bash
cd /opt/keepraw-download
git rev-parse HEAD
git pull --ff-only
bash upgrade.sh
```

升级重建服务配置并重启，系统软件由发行版包管理器单独更新。只改域名用 `bash upgrade.sh --site-only`，重置密码用 `bash upgrade.sh --reset-password`。后两项要求服务正在运行，不重启下载。先验证 Caddy 配置并重载，成功后再保存交互输入的哈希。失败时回退站点，代码和已重启的服务不会自动回退。若原配置也无法重载，请限制公网访问并检查 Caddy。轮换 RPC 密钥时需先下线，在 `.env` 中更换密钥，再执行 `bash upgrade.sh`。

## 备份

先暂停任务、等待上传结束。将以下命令作为一组在 root 的 Bash 中运行。备份包含令牌和会话，归档要加密并异机保存，定期试解包。OneDrive 已有文件须另行保护。

```bash
(
  set -euo pipefail
  cd /opt/keepraw-download
  git rev-parse HEAD
  umask 077
  install -d -m 700 /var/backups/keepraw-download
  systemctl stop keepraw-download
  trap 'systemctl start keepraw-download' EXIT
  tar --exclude=data/config/native.conf -cpf "/var/backups/keepraw-download/$(date +%Y%m%d-%H%M%S).tar" .env data/config data/downloads
)
```

## 恢复

1. 用 root 准备原生依赖和符合规范的 Caddy，确认旧实例已停止。
2. 按“手动安装”将记录的版本克隆到空的 `/opt/keepraw-download`，不要执行首次安装脚本。
3. 在项目目录用 root 运行 `tar --keep-old-files --no-same-owner -xpf 可信归档路径`，恢复 `.env` 和数据，检查属主、权限与会话路径。
4. 执行 `bash upgrade.sh` 安装和启动原生服务。
5. 同一脚本会校验 RPC、重新生成站点、验证并重载 Caddy。确认服务运行账号、站点和回环监听。
6. 将域名解析到新服务器，核对 HTTPS 登录、下载及上传结果后再恢复任务。

## 下线

暂停任务，等待上传完成并备份。使用原部署账号执行以下命令。

```bash
cd /opt/keepraw-download
bash uninstall.sh
```

脚本先撤下本站并重载 Caddy，再停用和删除本项目的 systemd 单元。保留仓库、`.env`、配置及下载文件。永久下线时另行处理 DNS、防火墙、OneDrive 授权、数据和 [端口登记](https://github.com/keepraw/ops/blob/main/registry.md)。
