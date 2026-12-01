# baidunetdisk (百度网盘 Linux 客户端 · 带浏览器界面)

把百度网盘官方 Linux 客户端 `baidunetdisk_8.9.7_amd64.deb` 做成可以直接跑的容器，
内置 **Xvfb + openbox + x11vnc + noVNC**，用浏览器就能操作图形界面。

适用于没有任何图形环境的机器：**群晖 DSM 7.2+、威联通 QTS、无头 Linux 服务器**。

> ⚠️ 本镜像为个人重新打包，与百度公司无任何关联。镜像内含百度网盘专有客户端程序，
> 版权归百度所有，仅在你有合法使用权的前提下使用。**请勿用于商业分发。**
> 如需删除请联系仓库所有者。

---

## 镜像信息

| 项目 | 值 |
| --- | --- |
| 客户端版本 | 百度网盘 **8.9.7** |
| 架构 | **linux/amd64（仅 x86_64，ARM 不支持）** |
| 大小 | 约 1.58 GB |
| 基底 | Debian 12 (glibc 2.36) |
| 端口 | `6080` (noVNC 网页) / `5900` (原生 VNC) |

## 快速开始

```bash
docker run -d --name baidunetdisk \
  --platform linux/amd64 \
  --restart unless-stopped \
  --shm-size=1g \
  --ulimit memlock=-1 \
  -e PUID=1026 -e PGID=100 \
  -e TZ=Asia/Shanghai \
  -e VNC_PASSWORD='换成你自己的密码' \
  -e SCREEN_WIDTH=1440 -e SCREEN_HEIGHT=900 \
  -v /你的路径/config:/config \
  -v /你的路径/downloads:/downloads \
  -p 6080:6080 -p 5900:5900 \
  zzeking/baidunetdisk:8.9.7
```

打开浏览器访问：

```
http://你的地址:6080
```

**只需要这一句**，不用带任何参数：根路径会自动连接并把桌面缩放适配浏览器窗口。
若设置了 `VNC_PASSWORD`，打开后会弹一次密码框，输入即可。

然后**用手机百度网盘 App 扫码登录**。

登录后务必在应用内把 **设置 → 传输 → 下载目录** 改成 `/downloads`，
否则文件会落在容器内部，宿主机的共享文件夹里看不到。

## 群晖 DSM 部署

套件中心装 **Container Manager**，然后 SSH 执行上面的 `docker run` 即可；
或在 Container Manager →「项目」里使用配套的 `docker-compose.yml`。

`PUID`/`PGID` 填 NAS 上实际用户的 uid/gid，用 `id 用户名` 查询
（DSM 首个普通用户通常是 `1026`，组是 `100`）。

## 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PUID` | `1026` | 运行用户 uid，须与下载目录属主一致 |
| `PGID` | `100` | 运行用户 gid |
| `TZ` | `Asia/Shanghai` | 时区 |
| `SCREEN_WIDTH` | `1440` | 虚拟桌面宽度 |
| `SCREEN_HEIGHT` | `900` | 虚拟桌面高度 |
| `SCREEN_DEPTH` | `24` | 色深 |
| `VNC_PASSWORD` | 空 | VNC 密码，**留空则不设密码**，强烈建议设置 |
| `NOVNC_PORT` | `6080` | noVNC 网页端口 |
| `VNC_PORT` | `5900` | 原生 VNC 端口 |
| `APP_RESTART` | `1` | 应用崩溃后自动重启 |
| `APP_KEEP_VISIBLE` | `1` | 窗口看护：进程还在但窗口消失了就自动重启应用 |
| `APP_HIDE_GRACE` | `20` | 窗口消失多少秒后触发重启 |

## 目录说明

| 容器内路径 | 用途 |
| --- | --- |
| `/config` | 登录态、设置、传输记录，**必须持久化**，否则重启要重新扫码 |
| `/downloads` | 下载文件落盘目录 |

## 已知现象（均不影响使用）

- **点了窗口右上角的 X 之后桌面变空**：百度网盘点 X 是「最小化到系统托盘」而不是退出，
  容器桌面里没有托盘也没有任务栏，所以窗口找不回来。镜像内置**窗口看护**，
  进程还在但窗口消失超过 20 秒会自动重启应用把界面恢复（实测约 18 秒）；
  不想等的话在**桌面空白处右键 → 重启百度网盘**。
- **登录窗口四周有黑边**：登录窗口被客户端固定为 905×547，无法最大化。
  想要几乎无黑边可设 `SCREEN_WIDTH=960 SCREEN_HEIGHT=600`。
- **日志出现 `Failed to connect to the bus`**：Chromium 探测 desktop portal 的固定输出，无头容器必然出现。
- **日志出现 `dri3 extension not supported`**：Xvfb 无 DRI3，配合软件渲染属正常。
- **无法输入中文**：容器内无输入法。用 noVNC 左侧控制栏的**剪贴板**粘贴中文。

## 安全提醒

- 不要把 `5900` / `6080` 直接暴露到公网，VNC 协议不适合公网直连。
- 务必设置 `VNC_PASSWORD`，否则任何能访问该端口的人都能操作你的网盘。
- 需要远程访问请走 VPN，或在前面加反向代理 + HTTPS + 身份验证。

## 标签

- `8.9.7` — 对应客户端版本
- `latest` — 当前最新版本
