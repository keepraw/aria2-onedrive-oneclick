# Aria2 OneDrive One-Click

## 这是什么

用 AriaNg 网页管理 Aria2 下载，完成后自动移到 OneDrive。

**首次安装**先把域名解析到服务器，放通 TCP 80 和 443。在 root 终端运行以下命令。支持的系统和已有部署的处理方式见[部署文档](DEPLOY.md)。

```bash
curl -fsSL https://raw.githubusercontent.com/keepraw/aria2-onedrive-oneclick/main/bootstrap.sh | bash
```

1. 输入域名和自设的 WebUI 密码。首次连接 OneDrive 时，按提示完成授权；有多个 rclone 远端时，选择要用的那个。
2. 打开安装结束时显示的 HTTPS 地址，用 **`admin`** 和刚设置的密码登录。AriaNg 会自动连接，无需填写 RPC 参数。

## 本地运行

仅供开发测试，见[本地测试](DEPLOY.md#本地测试)。已有安装请看[升级或旧版迁移](DEPLOY.md#升级)。

## 测试

在仓库运行 `bash tests/deploy.sh`。测试依赖和 AriaNg 测试见[离线测试](DEPLOY.md#离线测试)。

## 配置

下载完成后，Aria2 容器调用 `rclone move` 上传到选定的远端，默认目录为 `/RemoteDownloads`。只有一个远端时自动使用，有多个时会询问。选择会写入 `data/config/script.conf`，升级时沿用。其他 rclone 进程不参与。详见[选择或更换远端](DEPLOY.md#选择或更换远端)和[环境变量](.env.example)。

## 部署

见 [DEPLOY.md](DEPLOY.md)
