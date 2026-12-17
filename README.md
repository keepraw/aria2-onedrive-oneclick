# keepraw-download

## 这是什么

用 AriaNg 管理 aria2 下载，完成后用 rclone 移到 OneDrive。Debian 和 Ubuntu 上直接运行原生程序，无需 Docker。下载和上传都使用安装账号（如 `dev`），由 systemd 管理，宿主机 Caddy 提供 HTTPS 和网页登录。

**新服务器**先将域名解析到本机，放通 TCP 80 和 443。用有 sudo 权限的普通账号登录，执行以下命令。只有安装系统软件、准备系统目录和管理服务等操作会调用 sudo。不要给整条命令加 sudo。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

按提示输入域名、设置密码并授权 OneDrive。打开安装结束时显示的网址，用 `admin` 和设置的密码登录。AriaNg 会自动连接。

**已有 Docker 版**请先[停机迁移](DEPLOY.md#从-docker-版迁移)，不要在原目录直接更新。本机测试无需 sudo。

## 本地运行

使用已安装 aria2、rclone、jq、OpenSSL、curl、Caddy 和 unzip 的 Linux 主机。在新克隆的测试目录运行以下命令。示例用本地目录模拟远端，避免读取个人 OneDrive 凭据。

```bash
mkdir -p data/config data/test-remote
printf '[test]\ntype = alias\nremote = %s/data/test-remote\n' "$PWD" >data/config/rclone.conf
bash install.sh --prepare
bash run.sh
```

另开终端，在同一目录执行 `bash run.sh --webui`。打开 <http://127.0.0.1:8140>，在 AriaNg 中选 WebSocket，关闭 SSL，主机填 `127.0.0.1`，端口填 `8141`，路径填 `/jsonrpc`，密钥使用本机 `.env` 中的 `ARIA2_RPC_SECRET`。给一个测试文件添加下载任务，完成后检查 `data/test-remote/RemoteDownloads/`。

两个前台进程分别用 Ctrl+C 停止。再次运行只需两条 `run.sh` 命令。本地模式没有网页登录和 systemd 沙箱，只在可信主机测试 HTTP 下载，勿对公网转发端口。

## 测试

在普通账号下运行。除本地运行依赖外，部署测试还需要 acl、iproute2、systemd-analyze、Python 3 和 libcrypt。不会调用真实 sudo 或修改系统服务。

```bash
bash tests/deploy.sh
python3 tests/native.py
```

第一条在临时目录验证安装、迁移、密码、权限、升级及回退。第二条需要本机 8141 空闲，使用真实 aria2c 和 rclone 测试回环 HTTP 下载、上传、文件边界及失败保留。另可用 Node.js 20+ 和 [AriaNg 1.3.15 源码](https://github.com/mayswind/AriaNg/tree/1.3.15) 运行 `node tests/webui.mjs /path/to/AriaNg`。

## 配置

见 [.env.example](.env.example)。远端名称和目录保存在 `data/config/script.conf`，默认上传到 `/RemoteDownloads`。已有项目凭据优先使用。项目缺少凭据时，安装器会复制运行账号的整份 rclone 配置，包含所有远端凭据。需要隔离账号时请[预置专用配置](DEPLOY.md#手动安装)。

## 部署

见 [DEPLOY.md](DEPLOY.md)
