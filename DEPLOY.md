# 部署 keepraw-download

## 基本信息

本项目遵循 [keepraw/ops 原生服务规范](https://github.com/keepraw/ops/blob/main/DEPLOY-STANDARD.md)。新装由 root 管理依赖、项目代码、站点和服务定义。systemd 以选定的普通账号运行 aria2 及 rclone，Magpie 按需启动同机 stdio MCP。除特别说明外，管理命令都由 root 在 `/opt/keepraw-download` 中执行。

| 项目 | 配置 |
| --- | --- |
| 项目目录 | `/opt/keepraw-download`，新安装的属主为 root |
| 系统服务 | `/etc/systemd/system/keepraw-download.service`，新装的 `User=` 取自 `.env` 的 `RUN_USER` |
| 公网入口 | 宿主机 Caddy 独占 80、443，站点在 `/etc/caddy/sites/keepraw-download.caddy` |
| 本机回环 | `127.0.0.1:8140` 仅提供原版 AriaNg 静态文件，`127.0.0.1:8141` 为 aria2 RPC，8142–8149 预留 |
| 可选公网端口 | 仅启用 BT 入站时放通 TCP 和 UDP 6888 |
| 持久化数据 | `.env`、`data/config/` 和 `data/downloads/` |
| 可再生成 | `data/AriaNg.zip`、`data/webui/`、`data/config/native.conf`、`data/runtime.env`、`.mcp/` |
| 备份 | `/var/backups/keepraw-download/` 和加密的异机副本 |

请在可信服务器上部署。**root 只应执行自己持有且其他账号不可写的仓库中的脚本。** systemd 对服务启用 `NoNewPrivileges`、只读系统目录和家目录隔离，项目中只有配置和下载目录可写。服务内存上限 1800 MiB，CPU 上限 1.5 核。

`.env` 保存域名、bcrypt 密码哈希、RPC 密钥和运行选项。普通账号持有 `data/config/` 和 `data/downloads/`，权限为 700。`data/runtime.env` 由 root 生成，通过 ACL 只向运行账号开放读取。aria2 使用权限为 600 的 `native.conf`。Caddy 通过 ACL 读取站点启动文件，包括含密钥的 `webui.json`，不能读取 `data/config/`。不要把这些文件、会话和调试输出发给他人。只有可信管理员才能使用网页。

`RCLONE_MODE=user`（新装默认）直接使用运行账号的 `~/.config/rclone/rclone.conf`。systemd 用 `ProtectHome=tmpfs` 和 `BindPaths` 仅映射该配置目录，令牌刷新需要目录写权限。`RCLONE_MODE=project` 使用 `data/config/rclone.conf`，服务隐藏家目录。正式部署显式指定配置文件，忽略交互终端的 `RCLONE_CONFIG`、XDG 路径和其他 rclone 环境变量。两种配置都须能无交互读取，目录和文件不能使用软链接。个人授权与项目授权都要限制文件权限，建议 600。

同机的 OpenClaw 等客户端可通过 `http://127.0.0.1:8141/jsonrpc` 调用 aria2。客户端只需能访问该地址并持有 `ARIA2_RPC_SECRET`，无需指定 Linux 用户名或读取项目文件。RPC 密钥允许管理全部任务、修改下载选项和保存路径，只交给可信客户端。

## 首次部署

### 系统要求

| 项目 | 要求和来源 |
| --- | --- |
| 主机 | Debian 12/13 或 Ubuntu 22.04/24.04/26.04 LTS，amd64 或 arm64，systemd、Bash、apt、runuser、可执行且支持 POSIX ACL 的 `/opt` |
| 网络 | 域名解析到本机，公网 TCP 80/443 可用。部署需访问软件源、GitHub、nodejs.org、registry.npmjs.org 和网盘 |
| 主机工具 | 引导需要 curl 和 CA 证书。安装器补齐 Git ≥ 2.34、jq ≥ 1.6、aria2 ≥ 1.35、rclone ≥ 1.53、OpenSSL、unzip、acl、iproute2、tar、gzip、libstdc++6、libatomic1 |
| 网页 | 宿主机 Caddy 2，首次可由 apt 安装。AriaNg 1.3.15 由脚本下载并校验 |
| MCP | [aria2-mcp 固定提交](https://github.com/iavjkae/aria2-mcp/tree/7f8599303a57e2cb10b79cc269e1da831c983ebc)，[私有 Node.js 24.24.0](https://nodejs.org/en/blog/release/v24.24.0)，锁定 TypeScript 5.9.3、MCP SDK 1.32.1、Zod 3.25.76 |

主机已有 Node 20、npm 9、nvm 或没有 Node 均可。安装时用私有 Node 随附的 npm 按上游锁文件安装和编译，保留本地 Node 和生产依赖。启动无需联网安装、调用 npx 或加载登录 Shell。Magpie 和 OpenClaw 客户端按需自行部署。

### 一键安装

仅有 root 的主机先用 `adduser` 创建普通账号。精简系统在 /root 运行 `apt-get update && apt-get install -y curl ca-certificates`。管道末尾可用 `bash -s -- --user "$account"` 预选已有账号，手动入口也接受 `bash install.sh --user "$account"`。

适用于使用 systemd 的 Debian 12/13、Ubuntu 22.04/24.04/26.04 LTS，amd64 或 arm64。需要 curl、runuser、可用的发行版软件源和支持 POSIX ACL 的文件系统。先将完整域名解析到本机，检查 IPv4 和 IPv6 记录，放通 TCP 80、443。不要开放 8140、8141。

在 root 的私密 Bash 终端执行，SSH 需分配 TTY。如果当前使用普通账号，可以先单独执行 `su -` 并输入 root 密码，或使用服务商的 root 控制台。执行 `id -u` 确认输出为 `0`。一键安装不需要 sudo，普通账号直接运行会提前退出。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

1. 脚本检查项目目录、站点和端口，通过 apt 补齐工具，克隆 `main`。全新服务器调用 [ops 初始化脚本](https://github.com/keepraw/ops/blob/c12751acce5533af223ee26fe0ab863e3ead346e/host/bootstrap.sh) 的 `--caddy-only`，先校验摘要，项目不写主配置。已有 Caddy 2 必须由 systemd 管理，主配置仅含 `import sites/*.caddy`。不要为本项目单独安装 Docker。全新服务器需能访问 Caddy 官方软件源。
2. 选择已有普通账号，输入域名和两次 WebUI 密码（至少 9 个字符，最多 72 字节）。密码不符合要求或两次输入不一致时，只需重新输入密码。安装器自动生成 RPC 密钥。已有 rclone 远端只有一个时直接使用，有多个时按提示输入名称。没有远端时按 `n` 新建 OneDrive 远端，按提示授权、保存并用 `q` 退出。
3. 脚本验证远端、创建 `RemoteDownloads`，下载并校验 [AriaNg 1.3.15](https://github.com/mayswind/AriaNg/releases/tag/1.3.15) 压缩包。以 MCP 账号构建并发布本地 MCP，输出不含密钥的 Magpie 配置。安装和启动 systemd 服务，确认 RPC 认证成功后才发布 Caddy 站点。服务开机自动启动，注销 SSH 不影响运行。
4. 打开安装后显示的 HTTPS 地址，用 `admin` 和刚设置的密码登录。允许浏览器使用站点存储。AriaNg 通过同域 `wss://域名/jsonrpc` 连接，密钥在内存中使用，网页内无需填写。

中断后保留原目录。确认属于本次克隆且没有服务、站点、`data/config/script.conf`、aria2 配置或会话时，执行 `cd /opt/keepraw-download && git pull --ff-only && bash install.sh` 更新脚本并继续首次安装。远端设置完成后（含 MCP 构建中断）按[升级](#升级)操作。首次安装的域名及密码哈希在配置远端前保存。

### 手动安装

由 root 操作。已有符合上述规范的 Caddy，确认本机没有同名服务、旧站点和端口占用。下列命令只用于目标目录不存在时。

```bash
umask 022
apt-get update
apt-get install -y --no-remove ca-certificates git curl openssl jq unzip acl iproute2 aria2 rclone
mkdir -m 755 /opt/keepraw-download &&
  git clone https://github.com/keepraw/keepraw-download.git /opt/keepraw-download &&
  cd /opt/keepraw-download
```

直接执行 `bash install.sh` 交互安装。需要定制时，先运行 `install -m 600 .env.example .env`，再用编辑器填入以下选项。不要执行或 source `.env`。

- `RUN_USER` 选已有普通账号，留空时询问。安装器用 passwd 和 id 核对 UID、GID 和真实家目录。该账号需要能穿过 `/opt`，读取项目代码并执行上传脚本。
- `RCLONE_MODE=project` 时安装器会以所选账号提示创建独立授权，不会复制其他账号的配置。需要隔离个人凭据时还应选择独立运行账号。同一账号下的进程通常可以访问彼此的文件。
- `MCP_USER` 留空跟随 `RUN_USER`，也可以填 Magpie 的普通账号或 `-` 停用。无需为 Magpie 追加 sudo 权限。
- 无人值守时预填 `DOMAIN`，并用 `caddy hash-password --algorithm bcrypt` 交互生成哈希，单引号包裹后填入 `WEBUI_PASSWORD_HASH`。可预先用普通账号配置唯一的个人远端。不要在命令行中传递密码。

### MCP 安装与维护

[Magpie 表单和 JSON](#在-magpie-中接入)使用 `/opt/keepraw-download/mcp.sh run`。该命令由 Magpie 启动，无需新增系统服务。安装器检查运行账号、脚本访问权限及依赖，在 `.mcp/release.XXXXXXXX/app/` 使用临时 HOME 和干净的 PATH，按 [mcp-build.sh](mcp-build.sh) 中的架构和 SHA-256 获取私有 Node。Git 获取指定提交，只提取构建所需源码、配置、许可和锁文件。部署阶段禁用 npm 生命周期脚本，显式运行锁定版本的编译器，再按锁文件仅安装生产依赖。

`.mcp/current` 指向已发布目录。构建失败不会切换链接。完成构建后，root 用 ACL 给 MCP 账号单独开放 `rpc.secret` 读取权限。启动入口清空继承环境，使用绝对路径加载本地 Node、[RPC 配置](mcp-env.mjs)及上游 `dist/index.js`。先用当前密钥请求 `aria2.getVersion`，失败时向 stderr 报错并退出，stdout 留给协议。MCP 不使用 Magpie 的 HOME、npm 缓存或登录 Shell 中设置的密钥。

- 单独部署或更新用 `bash mcp.sh install [普通账号]`。显式指定的账号保存为 `MCP_USER`。旧 root 实例首次启用必须指定。构建脚本、账号、架构、密钥相同且关键文件可读时复用。强制重建用 `bash mcp.sh reinstall`。
- 先在 Magpie 断开服务器，再执行 `bash mcp.sh uninstall` 删除本项目的 MCP 文件并记录 `MCP_USER=-`。不会清理用户自己安装的 npm 包、缓存或 Magpie 配置。停用或换账号无法撤销已知密钥，撤权时应按下文轮换 RPC 密钥。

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

**已用 root 部署、Magpie 使用普通账号，只想解决 MCP 启动问题**，由 root 在备份后执行以下命令。将 `account` 设为实际的 Magpie 运行账号。只安装本地 MCP，无需重启下载服务或改动个人 Node。

```bash
cd /opt/keepraw-download && git pull --ff-only && bash mcp.sh install "$account"
```

再按上面的步骤替换 Magpie 的旧条目。旧 root 实例的 RPC 权限较高，只能授权给可信账号。建议按[切换运行账号](DEPLOY.md#切换运行账号)将下载服务迁移到普通账号。普通升级保留原账号与授权。

### 更新、重装和卸载

以下命令由 root 在 `/opt/keepraw-download` 中按需执行。更新前暂停任务并[备份](DEPLOY.md#备份)。更新后在 Magpie 重新连接。不要重复运行首次安装命令。

| 操作 | 命令与效果 |
| --- | --- |
| 更新全部 | `git pull --ff-only && bash upgrade.sh`，重启下载服务，按配置同步 MCP |
| 只更新 MCP | `git pull --ff-only && bash mcp.sh install`，相同版本且文件完整时复用 |
| 重装 MCP | `bash mcp.sh reinstall`，在新目录重新获取并编译，成功后替换 |
| 只卸载 MCP | 先从 Magpie 断开并删除条目，再执行 `bash mcp.sh uninstall`，后续升级保持停用。重新启用执行 `bash mcp.sh install "$account"` |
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

### 从 Docker 版迁移

旧版必须先用原版本停机，不能直接 `git pull` 后并行启动。以下示例针对原目录为 `/opt/keepraw-download` 的 Compose 部署。记下原版本、站点、域名、BT 选项、远端和下载队列。暂停新任务并等待上传结束，预留足够的复制空间。原目录及备份均应保留到验收完成。

1. 由原部署管理员在旧目录执行 `docker compose stop`，冷备份 `.env`、`data/`和版本，记录站点生成方式。确认备份可用后，用**旧版本**的 `bash uninstall.sh` 撤下站点和容器。确认没有其他同名容器、自动重启任务或残留转发。将旧目录移到单独的回退路径，例如 `/opt/keepraw-download-rollback`，先确认目标不存在。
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

由 root 在项目目录执行，替换示例域名。

```bash
systemctl show keepraw-download.service -p User -p MainPID -p ActiveState
systemctl is-enabled keepraw-download.service
ss -H -ltn '( sport = :8140 or sport = :8141 )'
curl -fsS http://127.0.0.1:8140/ -o /dev/null
for path in / /webui.json /jsonrpc; do
  curl -sS -o /dev/null -w '%{http_code}\n' "https://dl.example.com$path"
done
```

服务应已启用，`User` 与选定账号一致，`MainPID` 非零，`ActiveState=active`，两个端口只监听 127.0.0.1，未登录请求均返回 401。登录后用一个小文件确认远端目录、内容以及成功后本地文件移除。重新连接 Magpie 并确认能查询版本和下载列表。

上传钩子只移动任务中已选择且完成的普通文件，保留下载目录内的相对路径。失败时检查 `journalctl -u keepraw-download -n 50` 和远端已有文件，未移动的文件留在本地。任务记录还在且文件齐全时，切换到下载运行账号，在项目目录用 `bash upload.sh 任务GID` 重试。若已部分上传、重启或清除记录，先核对两端文件，再由下载运行账号用同一份 rclone 配置补传缺失文件。不要对整个下载目录执行 move。

切换远端时先暂停任务，等待上传完成并备份。执行 `systemctl stop keepraw-download`。切换到下载运行账号，在项目目录按模式执行 `rclone --config "$HOME/.config/rclone/rclone.conf" config` 或 `rclone --config "$PWD/data/config/rclone.conf" config` 添加账号，确认远端可访问，再修改 `data/config/script.conf` 的 `drive-name`（不带冒号）和 `drive-dir`（以 / 开头）。再由 root 运行 `bash upgrade.sh` 并用小文件复验。切换不会搬迁旧文件。

默认关闭 DHT，systemd 通过 SocketBindDeny 限制 6888。主机防火墙仍应默认阻止入站，尤其在不支持 cgroup BPF 的环境。若需要 BT 入站，将 `.env` 中的 `BT_ENABLED` 改为 `true`，运行 `bash upgrade.sh` 并放通 TCP/UDP 6888。停用时先撤销放行。原生版不再从外部更新 tracker 列表。

## 升级

仅用于原生版。等待上传完成并冷备份，记录原提交。root 安装的实例由 root 运行以下命令。旧原生实例没有 `RUN_USER` 时继续使用原属主和项目授权，不会自动把 root 的凭据交给普通账号。旧版**由普通账号持有仓库**的实例仍由原管理员操作，仅在已具有 sudo 权限时对管理脚本显式加 `KEEPRAW_LEGACY_SUDO=1` 前缀，沿用原来的升级和下线方式。该旧模式不自动安装 MCP，禁止用 root 执行普通账号可改写的脚本。

```bash
cd /opt/keepraw-download
git rev-parse HEAD
git pull --ff-only && bash upgrade.sh
```

完整升级先补齐依赖、核对实际 rclone 配置路径和远端访问并同步已启用的 MCP，再重建服务配置并重启。Magpie 需重新连接。只改域名用 `bash upgrade.sh --site-only`，重置密码用 `bash upgrade.sh --reset-password`。后两项要求服务正在运行，不重启下载。先验证 Caddy 配置并重载，成功后再保存交互输入的哈希。失败时回退站点，代码、已发布的 MCP 和已重启的服务不会自动回退。若原配置也无法重载，请限制公网访问并检查 Caddy。轮换 RPC 密钥时先断开客户端并执行 `bash uninstall.sh`，在 `.env` 中更换为新的随机密钥，再执行 `bash upgrade.sh`。MCP 将获得新密钥，直接使用 RPC 的其他客户端需单独更新。

### 切换运行账号

仅适用于使用项目授权的旧原生 root 实例。先记录版本、服务账号、远端和目标路径。确认新账号的 `~/.config/rclone/rclone.conf` 已有对应授权。暂停提交，等待上传结束，按下节完成停机备份，确认有足够空间复制下载文件。在 Magpie 断开 MCP。由 root 执行，先将 `account` 设为已核实的目标普通账号。

```bash
cd /opt/keepraw-download &&
  git pull --ff-only &&
  bash uninstall.sh &&
  bash migrate-user.sh "$account"
```

若新账号的远端名不同，在账号后加远端名（不带冒号）。脚本核对停机状态和新授权，只转交下载目录副本、队列及目标设置，保留域名、密码哈希和 RPC 密钥。旧 `.env` 和整个 `data/` 留在打印的 root 私有 `.migration.XXXXXXXX` 目录，旧的 rclone 凭据不会转给新账号。核对目标路径、队列和 `MCP_USER` 后执行 `bash upgrade.sh`。完成上方验收和备份恢复确认后再处理旧副本。

回退时先断开客户端、暂停任务并记录新上传情况，执行 `bash uninstall.sh`。把新 `.env` 和 `data/` 移入单独的空目录，保留新增数据。从记录的回退目录将原 `.env` 和 `data/` 移回项目，确认属主仍为 root，核对队列及远端后运行 `bash upgrade.sh`。不要把普通账号写过的配置改属主后交给 root 执行。

## 备份

每日及变更前冷备。本地备份目录须在加密存储上。先暂停任务、等待上传结束。将以下命令作为一组在 root 的 Bash 中运行。备份包含令牌和会话，归档要加密并异机保存，定期试解包。OneDrive 已有文件须另行保护。个人 rclone 授权不在项目归档内，另行加密备份或重新授权。MCP 的安装文件和密钥副本在恢复时重新生成。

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

1. 用 root 准备原生依赖和符合规范的 Caddy，确认旧实例已停止，原普通账号、家目录及 MCP 账号均已就绪。
2. 按“手动安装”将记录的版本克隆到空的 `/opt/keepraw-download`，不要执行首次安装脚本。
3. 在项目目录用 root 运行 `tar --keep-old-files --no-same-owner -xpf 可信归档路径`，恢复 `.env` 和数据，检查权限与会话路径。归档解包后文件归 root，在任何普通账号可写入前，核对无链接、特殊文件及可疑钩子。`chmod 600 .env` 并执行 `chmod 700 data data/config data/downloads`。新版 `RUN_USER` 非空时，仅对可信的离线副本执行 `chown -R "$account": data/config data/downloads`（换成实际运行账号），不要改变项目和 `data` 父目录的属主。个人授权模式由该账号先恢复或重新配置原远端。
4. 执行 `bash upgrade.sh` 安装和启动原生服务。
5. 同一脚本会校验 RPC、重新生成站点、验证并重载 Caddy。确认服务运行账号、站点和回环监听。
6. 将域名解析到新服务器，核对 HTTPS 登录、下载及上传结果后再恢复任务。

## 下线

请先在 Magpie 断开并删除对应条目，暂停任务，等待上传完成并备份。使用原部署账号执行以下命令。

```bash
cd /opt/keepraw-download
bash uninstall.sh
```

脚本撤下本站并重载 Caddy，再停用和删除本项目的 systemd 单元及受管 MCP 目录。保留仓库、`.env`、配置及下载文件。永久下线时另行处理 DNS、防火墙、OneDrive 授权、数据和 [端口登记](https://github.com/keepraw/ops/blob/main/registry.md)。
