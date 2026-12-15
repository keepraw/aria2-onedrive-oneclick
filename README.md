# keepraw-download

用 AriaNg 网页管理 Aria2 下载，完成后自动移到 OneDrive。

## 首次安装

已有服务请看[升级](DEPLOY.md#升级)或[旧版迁移](DEPLOY.md#从旧目录迁移仅一次)，不要重复安装。

在[支持的 Debian 或 Ubuntu 主机](DEPLOY.md#一条命令安装)上，将域名解析到服务器，放通 TCP 80 和 443。在 root 的 Bash 终端执行以下命令。

> [GitHub 仓库](https://github.com/keepraw/keepraw-download)改名后此命令才可用。改名前新地址可能返回 404，见[本地审阅与切换顺序](DEPLOY.md#仓库改名顺序)。

```bash
(set -o pipefail && curl -fsSL https://raw.githubusercontent.com/keepraw/keepraw-download/main/bootstrap.sh | bash)
```

1. 输入域名和自设的 WebUI 密码。首次连接 OneDrive 时，按提示完成授权；有多个 rclone 远端时，选择要用的那个。
2. 打开安装结束时显示的 HTTPS 地址，用 **`admin`** 和刚设置的密码登录。AriaNg 会自动连接，无需填写 RPC 参数。

## 本地运行

仅供开发测试，见[本地测试](DEPLOY.md#本地测试)。

## 测试

在仓库运行 `bash tests/deploy.sh`。测试依赖和 AriaNg 测试见[离线测试](DEPLOY.md#离线测试)。

## 配置

下载完成后，Aria2 容器调用 `rclone move` 上传到选定的远端，默认目录为 `/RemoteDownloads`。只有一个远端时自动使用，有多个时会询问。选择会写入 `data/config/script.conf`，升级时沿用。其他 rclone 进程不参与。详见[选择或更换远端](DEPLOY.md#选择或更换远端)和[环境变量](.env.example)。

## 部署

见 [DEPLOY.md](DEPLOY.md)
