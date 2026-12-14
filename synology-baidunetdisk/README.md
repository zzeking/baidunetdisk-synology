# 百度网盘 8.9.7 → 群晖 DSM 7.2 / 7.3 移植包

把 `baidunetdisk_8.9.7_amd64.deb` 变成一个可以在群晖 Container Manager 里跑的容器：
自带虚拟显示和浏览器访问，下载文件直接落到 NAS 共享文件夹。

目标环境：**x86_64 机型 + DSM 7.2 / 7.3 + Container Manager**

> 当前发布版 **`zzeking/baidunetdisk:8.9.7-r2`**（客户端仍是 8.9.7，`-r2` 是镜像修订号）。
> 相比初版修了两个会慢慢吃掉 NAS 磁盘的问题，升级请见第 9 节。
> 变更摘要：`/config` 不可写导致应用崩溃重启（现在启动时自动纠正权限并告警）、
> 崩溃重启时泄漏在容器 `/tmp` 的 Chromium 临时文件（现在入口脚本会清、compose 用 tmpfs 限容）、
> 窗口看护此前依赖 `wmctrl`，而初版发布镜像里其实没有这个命令、看护从未生效
> （`-r2` 补回 `wmctrl`，并加了 `xprop` 兜底）。

---

## 0. 一句话结论

| 做法 | 可行性 | 原因 |
| --- | --- | --- |
| 把 deb 直接装进 DSM（原生 / spk） | ❌ 不可行 | DSM 没有 X 服务器，Electron 应用无法创建窗口；且 DSM 7.0/7.1 只有 glibc 2.26，低于程序要求的 2.28 |
| **容器 + 虚拟显示（本方案）** | ✅ 可行 | 容器自带完整的 X11 + GTK 运行时，DSM 只负责跑容器 |

---

## 1. 这个 deb 里到底是什么

用工具把包解开后得到的实际结构（不是猜测，是解包核对过的）：

| 项目 | 值 |
| --- | --- |
| 包名 / 版本 | `baidunetdisk` 8.9.7 (buildVersion 497) |
| 架构 | **amd64（x86-64）only** |
| 文件数 / 解包后体积 | 130 项 / 697,049,238 字节（与 deb 里 `Installed-Size: 680712` KiB 一致） |
| 应用类型 | Electron + Vue2 桌面程序，主进程 `dist/electron/entry.js` |
| 主程序 | `/opt/baidunetdisk/baidunetdisk`（163 MB） |
| 附属二进制 | `baidunetdiskhost`、`netdisk_service`、`chrome_crashpad_handler`、`chrome-sandbox` |
| 私有 .so | `libkernel.so`、`libbrowserengine.so`、`libdls.so`（下载引擎）、`libplayer.so`、`libbnusdk.so`、`libffmpeg.so` 等 |
| 声明的依赖 | `libgtkmm-2.4-1v5`，推荐 `libappindicator3-1` |
| 符号链接 / setuid 文件 | **没有**（全部文件权限只有 0644 / 0755，这点很省事） |

## 2. 为什么必须用容器：两个硬约束

**约束一：glibc 版本。**
实测每个二进制的符号版本需求，最高的是 `libkernel.so`：

```
libkernel.so    glibc>=2.28   GLIBCXX_3.4.23
libbrowserengine.so  glibc>=2.17
baidunetdisk    glibc>=2.17
```

DSM 版本对应的 glibc：**7.0/7.1 是 2.26（不够）**，7.2/7.3 是 2.36（够）。
所以就算是 DSM 7.2，也只是"版本够"，还得解决第二个问题。

**约束二：没有显示服务器。**
这是 Electron/Chromium 程序，必须有 X11 才能画窗口，而 DSM 本身完全没有图形层。
因此容器里必须自带 `Xvfb`（虚拟显示）+ `openbox`（窗口管理器）+ `x11vnc`/`noVNC`（把画面送到浏览器）。

**结论：** 容器里装 Debian 12（glibc 2.36，与 DSM 7.2 对齐）+ 全套 GTK/X11 + 你的 deb 内容。

## 3. 这个目录里有什么

```
synology-baidunetdisk/
├── baidunetdisk_8.9.7_amd64.deb   原始安装包（267 MB，构建时拷进镜像）
├── Dockerfile                     镜像定义：装依赖 → 解包 → 内置显示栈
├── docker-compose.yml             Container Manager「项目」可直接用
├── build.sh                       构建 / 导出 / 启动脚本
├── .dockerignore
├── rootfs/usr/local/bin/
│   ├── entrypoint.sh              启动编排：Xvfb → openbox → VNC → 应用
│   └── healthcheck.sh             健康检查（显示/进程/端口三项）
├── docs/
│   ├── deps-coverage.txt          依赖覆盖验证报告（见第 11 节）
│   ├── screenshot-login.png       实机运行截图（登录界面，证明 GUI 真的渲染）
│   ├── elf-report.json            每个二进制的 ELF 依赖与 glibc 需求原始数据
│   ├── package-manifest.json      deb 内每个文件的权限位/属主清单
│   └── ar-members.json            deb 容器结构
└── tools/                         自检工具（换 deb 版本时用，见第 11 节）
    ├── extract_deb.py             纯 Python 解 deb（无需 Linux / dpkg）
    ├── elf_info.py                读 ELF 的 DT_NEEDED 与符号版本需求
    ├── deps_coverage.py           SONAME → Debian 包 覆盖校验
    └── asar.py                    读 Electron 的 app.asar
```

---

## 4. 部署前确认

1. **机型**：必须是 Intel/AMD 的 x86_64 机型（DS918+、DS920+、DS923+、DS1522+、DS1621+、DS220+、DS720+ …）。
   ARM 机型（DS223、DS220j 等）装不了这个包，只能换 CLI 方案。
2. **系统**：DSM **7.2 或 7.3**。7.0/7.1 虽然靠容器也能跑，但建议先升级。
3. **套件**：套件中心安装 **Container Manager**。
4. **内存**：留出 **≥ 2 GB** 可用内存给容器（Chromium 吃内存）。
5. **磁盘**：镜像约 **1.85 GB**（实测值），另外 `/config` 需要几十 MB。
6. **网络**：构建时要拉基础镜像和 apt 包，需要能访问外网（国内网络建议先给 Docker 配镜像加速）。

---

## 5. 部署（四选一）

### 方案 0：直接拉取已发布镜像（最快，无需构建）

镜像已发布到 Docker Hub（**公开仓库**）：`zzeking/baidunetdisk`

```bash
docker pull zzeking/baidunetdisk:8.9.7-r2

docker run -d --name baidunetdisk \
  --platform linux/amd64 \
  --restart unless-stopped \
  --shm-size=1g \
  --ulimit memlock=-1 \
  --tmpfs /tmp:size=2g,exec \
  -e PUID=1026 -e PGID=100 \
  -e TZ=Asia/Shanghai \
  -e VNC_PASSWORD='你的密码' \
  -v /volume1/docker/baidunetdisk/config:/config \
  -v /volume1/downloads:/downloads \
  -p 6080:6080 -p 5900:5900 \
  zzeking/baidunetdisk:8.9.7-r2
```

拉取体积约 **615 MB**（压缩后），解压后 1.58 GB。

> 该仓库是公开的，内含百度专有客户端程序。若介意公开再分发的合规问题，
> 请走方案 A 在自己机器上构建，得到的是同一个镜像、但不公开分发。

### 方案 A：SSH 在 NAS 上直接构建（推荐）

**① 开启 SSH**
控制面板 → 终端机和 SNMP → 勾选「启动 SSH 功能」。

**② 上传本目录**
用 File Station 把整个 `synology-baidunetdisk` 文件夹传到
`/volume1/docker/baidunetdisk-kit/`（里面要能看到 `.deb`、`Dockerfile`）。

**③ 构建**

```bash
ssh 你的管理员账号@NAS地址
sudo -i
cd /volume1/docker/baidunetdisk-kit
bash build.sh build
```

构建过程大约 5–15 分钟（取决于网速），期间会下载约 400 MB 的依赖包。
看到 `>> 构建完成: baidunetdisk:8.9.7-r2` 即成功。

**④ 构建后自检（强烈建议，30 秒）**

这一步能提前查出"缺库"问题，比开容器看黑屏快得多：

```bash
docker run --rm --entrypoint bash baidunetdisk:8.9.7-r2 -c \
  'ldd /opt/baidunetdisk/baidunetdisk | grep -i "not found" || echo "所有库都已解析"'
```

输出 `所有库都已解析` 就说明运行时依赖齐了。

**⑤ 启动**

```bash
cd /volume1/docker/baidunetdisk-kit
DOWNLOAD_DIR=/volume1/downloads PUID=1026 PGID=100 VNC_PASSWORD='你的密码' \
  bash build.sh run
```

或直接写全参数：

```bash
docker run -d --name baidunetdisk \
  --platform linux/amd64 \
  --restart unless-stopped \
  --shm-size=1g \
  --tmpfs /tmp:size=2g,exec \
  -e PUID=1026 -e PGID=100 \
  -e TZ=Asia/Shanghai \
  -e SCREEN_WIDTH=1440 -e SCREEN_HEIGHT=900 \
  -e VNC_PASSWORD='你的密码' \
  -v /volume1/docker/baidunetdisk/config:/config \
  -v /volume1/downloads:/downloads \
  -p 6080:6080 -p 5900:5900 \
  baidunetdisk:8.9.7-r2
```

### 方案 B：在电脑上构建，再导入 NAS

适合 NAS 拉不到外网、或电脑上已有 Docker Desktop 的情况。

电脑（Windows / macOS，需 Docker Desktop）：

```powershell
cd D:\DeepSeek\BaiduNetdisk\synology-baidunetdisk
docker build --platform linux/amd64 -t baidunetdisk:8.9.7-r2 .
docker save baidunetdisk:8.9.7-r2 | gzip -1 > baidunetdisk-image.tar.gz
```

把 `baidunetdisk-image.tar.gz` 传到 NAS，然后：

```bash
sudo docker load -i /volume1/docker/baidunetdisk-kit/baidunetdisk-image.tar.gz
```

之后按方案 A 的第 ⑤ 步启动。

> ⚠️ 在 Apple Silicon / ARM 电脑上构建时**必须**带 `--platform linux/amd64`，
> 否则会构出 arm64 镜像，到 NAS 上跑不起来。

### 方案 C：用 Container Manager 图形界面（最省事，不用碰命令行）

配套的 `docker-compose.yml` 直接引用已发布镜像，**不需要构建**：

1. File Station 在 `/volume1/docker/` 下新建 `baidunetdisk` 文件夹，
   把本目录里的 `docker-compose.yml` 传进去。
2. 用 DSM 的文本编辑器打开它，改四处：
   - `PUID` / `PGID` → 你的 NAS 用户 uid/gid（`id 用户名` 查询）
   - `VNC_PASSWORD` → 你自己的密码
   - `volumes` 左边两行路径 → 你的实际路径
3. Container Manager → **项目** → **新增** → 选择该文件夹 → 下一步 → 完成。
4. 浏览器打开 `http://NAS地址:6080`，会自动进入界面。

这份 compose 已经包含 NAS 长期运行需要的全部设置：`shm_size`（防止大目录崩溃）、
`tmpfs`（`/tmp` 限容，防止容器可写层被临时文件吃满）、`ulimits.memlock`
（消除 SQLCipher 报错）、`logging` 限制（防止日志吃满系统分区）。

---

## 6. 首次使用

**打开界面**（浏览器，建议 Chrome/Edge）：

```
http://你的NAS地址:6080
```

就这一句，不用带任何参数。根路径会自动跳到已连接状态，桌面自动缩放适配浏览器窗口。

如果设置了 `VNC_PASSWORD`，页面打开后会弹密码框，输入即可（**只会在首次连接时问一次**）。

> 想多开/多用户各自独立连接时仍可用完整地址，含义写在注释里：
> `http://地址:6080/vnc.html?autoconnect=1&resize=scale`
> （`autoconnect=1` 自动连接；`resize=scale` 自适应缩放，默认是 `off` 会出滚动条）

- 等 30–60 秒，第一次启动 Chromium 初始化较慢
- 用手机百度网盘 App **扫码登录**
- **务必改下载目录**：应用内 → 设置 → 传输 → 下载目录，改成 `/downloads`
  （不改成 `/downloads` 的话文件会落在容器卷里，共享文件夹看不到）

**验证下载落盘**：在界面里随便下载一个小文件，然后在 NAS 上看 `/volume1/downloads` 是否出现。

**退出**：直接关浏览器标签即可，应用会继续在后台跑、继续传输。

**注意：点窗口右上角的 X 不等于退出。** 百度网盘在那里是「最小化到系统托盘」，
而容器桌面里没有托盘也没有任务栏，窗口会就此消失。镜像内置了**窗口看护**：
进程还活着但窗口消失超过 20 秒，会自动重启应用把界面恢复回来（实测 18 秒左右）。
如果不想等，在**桌面空白处右键 → 重启百度网盘**即可。

---

## 7. 参数速查

启动时可覆盖的环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PUID` | `1026` | 运行用户 uid，**必须**与下载目录属主一致 |
| `PGID` | `100` | 运行用户 gid（DSM 的 users 组是 100） |
| `TZ` | `Asia/Shanghai` | 时区 |
| `SCREEN_WIDTH` | `1440` | 虚拟桌面宽度 |
| `SCREEN_HEIGHT` | `900` | 虚拟桌面高度 |
| `SCREEN_DEPTH` | `24` | 色深，支持 8/16/24/32 |
| `VNC_PASSWORD` | 空 | VNC 密码；**留空则不设密码** |
| `NOVNC_PORT` | `6080` | noVNC 的 web 端口 |
| `VNC_PORT` | `5900` | 原生 VNC 端口 |
| `APP_RESTART` | `1` | 应用崩溃后是否自动重启（`0` = 容器直接退出） |
| `APP_KEEP_VISIBLE` | `1` | 窗口看护：进程还在但窗口消失了就自动重启应用（`0` = 关闭看护） |
| `APP_HIDE_GRACE` | `20` | 窗口消失多少秒后触发重启，默认 20 秒 |

> 宿主机侧还有一项建议一定要加：`--tmpfs /tmp:size=2g,exec`
> （compose 里写成 `tmpfs: ["/tmp:size=2g,mode=1777,exec"]`）。
> 它决定容器 `/tmp` 的上限，漏了这条，应用一旦陷入崩溃重启循环就可能把 NAS 的存储池写满。

**查自己的 uid/gid**：

```bash
id 你的用户名
# 输出示例：uid=1026(zhang) gid=100(users) groups=100(users),101(administrators)
```

**看下载目录的属主**（判断 PUID 该填多少）：

```bash
ls -lnd /volume1/downloads
```

两个数字要和 `PUID`/`PGID` 一致，否则容器里写不进去。

---

## 8. 故障排查

| 现象 | 原因与处理 |
| --- | --- |
| 浏览器打开白屏 / 一直黑 | 首次启动慢，等 60 秒；再看 `docker logs -f baidunetdisk` 有没有 `启动百度网盘` |
| 日志里 `error while loading shared libraries` | 缺运行时库。说明换过 deb 版本，按第 11 节的命令重新核对依赖并补包 |
| 程序启动即退出，退出码非 0 | 看日志。多为内存不足（`free -m` 确认），或 `/dev/shm` 太小（必须 `--shm-size=1g`） |
| 日志里 `Failed to get 'userData' path`，容器每 10 秒重启一次 | `/config` 对应的宿主机目录不可写（权限 `0555` 之类）。执行 `sudo chown -R 1026:100 <目录> && sudo chmod -R u+rwX <目录>` 后 `docker restart`。入口脚本现在每次启动都会自己纠一遍权限，仍报错就按这条手动查 |
| 存储池被写满，但卷里 `du` 找不到对应的大文件 | 是**容器可写层**在吃盘：`docker ps -s` 看 `SIZE` 那一列，再用 `sudo du -sh /volume1/@docker/btrfs` 复核。这类增长基本都是应用崩溃重启时泄漏在容器 `/tmp` 里的 Chromium 临时文件（每个约 1.7MB）。重建容器即可清空，长期靠 `--tmpfs /tmp:size=2g,exec` 挡住 |
| 启动报 `failed to map segment from shared object` | `/tmp` 挂了 tmpfs 但没带 `exec`（tmpfs 默认 `noexec`）。改成 `--tmpfs /tmp:size=2g,exec` |
| 下载完成但共享文件夹里没有 | 应用内下载目录没改成 `/downloads`；或 `PUID` 与目录属主不一致（文件写到容器内层了） |
| 中文显示成方块 | 镜像已内置 `fonts-noto-cjk`；若仍异常，检查 `LANG` 是否为 `zh_CN.UTF-8` |
| 无法输入中文 | 容器内没有输入法，这是正常限制。用 noVNC 左侧控制栏的**剪贴板**粘贴中文 |
| 扫码后提示设备异常 / 要短信验证 | 百度账号风控，与移植无关，按提示走手机验证 |
| 端口 6080 / 5900 被占用 | 改 `-p 6081:6080`，访问时用 6081 |
| 窗口太小 / 字太糊 | 调大 `SCREEN_WIDTH`/`SCREEN_HEIGHT`；noVNC 里点齿轮 → Scaling mode 选 `Remote Resizing` |
| **点了右上角 X 之后桌面变空** | 百度网盘点 X 是「最小化到托盘」而不是退出，容器里没有托盘所以窗口找不回来。镜像内置了窗口看护，20 秒内会自动把应用拉回来；急的话在**桌面空白处右键 → 重启百度网盘** |
| 登录窗口四周一圈黑边 | **正常现象**。登录窗口被应用硬固定成 905×547（`WM_NORMAL_HINTS` 里 min size == max size），任何窗口管理器都最大化不了。想几乎无黑边就把 `SCREEN_WIDTH=960`、`SCREEN_HEIGHT=600` |
| 日志里反复出现 `Failed to connect to the bus` | Chromium 探测 desktop portal 的固定输出，无头容器里必然出现，不影响任何功能 |
| 日志里出现 `dri3 extension not supported` | Xvfb 没有 DRI3，配合 `--disable-gpu` 走软件渲染，正常 |
| 提示有新版本可更新 | 忽略。更新会替换容器内程序，导致与镜像版本不一致；要升级请重新构建镜像 |
| **NAS 重启后要手动启动容器** | 重启策略被标记为「手动停止」。见第 13 节 |

常用运维命令：

```bash
docker logs -f --tail 100 baidunetdisk     # 看日志
docker restart baidunetdisk                # 重启
docker stats baidunetdisk                  # 看内存/CPU
docker exec -it baidunetdisk /usr/local/bin/healthcheck.sh   # 手动健康检查
```

---

## 9. 升级 / 卸载 / 备份

**升级到新版本 deb**：把新 deb 放进本目录（**同时只留一个 .deb**），重新 `bash build.sh build`，
再 `docker rm -f baidunetdisk` 后重新 `run`。`/config` 卷保留登录态，不用重新扫码。

**从 `8.9.7` 升到 `8.9.7-r2`**（只换镜像，不动数据）：

```bash
docker pull zzeking/baidunetdisk:8.9.7-r2
docker rm -f baidunetdisk     # 旧容器连同可写层一起删掉，崩溃期间堆在 /tmp 的临时文件随之清空
# 再按第 5 节重新 docker run，注意补上 --tmpfs /tmp:size=2g,exec
```

`/config` 是外部卷，登录态和传输列表都在，不会因为换镜像丢失。
如果旧容器的 `/config` 权限是只读的，`-r2` 启动时会自己改回来；
想手动确认就 `ls -ld /volume1/docker/baidunetdisk/config`，属主应为 `PUID`、且至少 `755`。

**发布新版本到 Docker Hub**（可选，需要带 Read & Write 权限的访问令牌）：

```bash
docker build --platform linux/amd64 -t zzeking/baidunetdisk:新版本号 .
docker tag zzeking/baidunetdisk:新版本号 zzeking/baidunetdisk:latest
docker login -u zzeking                     # 口令处粘贴访问令牌
docker push zzeking/baidunetdisk:新版本号
docker push zzeking/baidunetdisk:latest
```

发布后可用 `bash tools/verify-hub.sh` 核验 Hub 上的镜像与本地是否一致。

**备份**：`/volume1/docker/baidunetdisk/config` 整个目录打包即可（登录态、传输列表都在这）。

**彻底卸载**：

```bash
docker rm -f baidunetdisk
docker rmi baidunetdisk:8.9.7-r2
# 确认不再需要后，再删 /volume1/docker/baidunetdisk/config
```

---

## 10. 安全提醒

- **不要**把 5900 / 6080 端口映射到公网。VNC 协议本身不适合直接暴露。
- 一定要设 `VNC_PASSWORD`；留空意味着任何能访问该端口的人都能操作你的网盘。
- 需要远程访问时，用 DSM 的**反向代理 + HTTPS**，再叠加 VPN 或二次验证，不要只靠端口转发。
- 容器以普通用户（`PUID`）运行，不使用 root，这是刻意的设计，不要改成 root。

---

## 11. 技术附录：验证做到哪一步

移植过程中所有依赖不是凭经验列的，而是从二进制里读出来的：

| 验证项 | 方法 | 结果 |
| --- | --- | --- |
| 包结构完整 | 自写 `ar` + `tar.bz2` 解析器解包 | 130 项 / 697 MB，与 `Installed-Size` 吻合 |
| 架构 | 读 ELF 头 | 全部 x86-64，无 32 位或 ARM 文件 |
| glibc 需求 | 解析 `.gnu.version_r` 符号版本 | 最高 `GLIBC_2.28`（`libkernel.so`） |
| libstdc++ 需求 | 同上 | 最高 `GLIBCXX_3.4.23` |
| 依赖覆盖 | 54 个 DT_NEEDED SONAME → Debian 包映射 | **0 个未映射**（见 `docs/deps-coverage.txt`） |
| 脚本语法 | `bash -n` 静态检查 | 3 个脚本全部通过 |
| 镜像实际构建 | 在 Ubuntu 20.04 + Docker 28.1.1 真机构建 | ✅ 7 层全部成功，镜像 1.85 GB |
| 运行时缺库 | 容器内逐个 `ldd` 11 个二进制 | ✅ 全部 `missing=0` |
| 容器能否跑起来 | 真实启动 + 健康检查 | ✅ `healthy`，健康检查返回 `ok` |
| 界面是否真的渲染 | 从容器内截取 X 根窗口 | ✅ 见 `docs/screenshot-login.png`，中文与二维码正常 |
| 崩溃能否自愈 | `pkill` 掉主程序观察 | ✅ 退出码 133 → 10 秒后自动重启，进程恢复 |
| 配置是否落在卷上 | 检查宿主机 `/config` 映射目录 | ✅ 生成 `baidunetdisk/`、`autostart/`，未污染镜像内路径 |
| 发布到 Docker Hub | Registry v2 API 比对 config digest | ✅ `sha256:c244ab68…` 与本地镜像 ID 完全一致 |
| 根路径直接进界面 | `curl /` + WebSocket 握手 | ✅ 返回入口页，`/websockify` 升级为 101 |
| 点 X 后窗口能否恢复 | 实测关闭窗口并观察 45 秒 | ✅ 18 秒后自动重启应用，窗口恢复 |
| 桌面右键菜单 | `xdotool` 右键点击 + 截图核对 | ✅ 两个菜单项正常弹出，中文渲染正确 |

实测环境：**Ubuntu 20.04.6 LTS / x86_64 / 2 核 / 8 GB / Docker 28.1.1**，容器以 `PUID=1000` 运行，
日志与上述结论一致。DSM 侧只需把 `PUID`/`PGID` 换成 NAS 上的实际值。

**实测中修掉的问题**（都是真跑起来才暴露的）：

| 现象 | 根因 | 修法 |
| --- | --- | --- |
| 日志持续刷 `sqlcipher_mlock: errno=12` | SQLCipher 要锁定内存页，Docker 默认 `memlock` 限制太小 | 加 `--ulimit memlock=-1`（compose 里是 `ulimits.memlock`） |
| 日志刷 `xdg-mime: not found` | 应用启动时要注册 `baiduyunguanjia://` 协议 | 镜像加装 `xdg-utils` |
| 界面周围黑边 | 登录窗口被应用固定 905×547 | 无法消除（应用限制），已写入常见问题并给出 `SCREEN_WIDTH` 调法 |

**换 deb 版本时怎么自查**（纯 Python，不用 Linux、不用 dpkg，Windows 上就能跑）：

```powershell
# 1) 解包（不依赖 ar/tar 工具，脚本自己解析）
python tools\extract_deb.py 新的包.deb work
# 2) 读出每个二进制真正需要的库和 glibc 符号版本
python tools\elf_info.py work\root\opt\baidunetdisk --json work\elf-report.json
# 3) 核对 Debian 包覆盖情况
python tools\deps_coverage.py work\elf-report.json
```

第 3 步的 `UNMAPPED` 必须是 **0**。若不为 0，说明新版本引入了新依赖：
把列出的 SONAME 查到对应的 Debian 包名，补进 `Dockerfile` 的 apt 列表即可。

**镜像可复现性**：镜像由 `Dockerfile` 加原始 deb 构建，deb 随包提供（SHA256
`6C0A5DF4FE90F7F1AA5E07E9A7044E3E4D1B6CCAA7BEABDC1F7F9CC25FA3B31C`），
在任何能跑 Docker 的 x86_64 机器上重建结果一致。

**跳过原包 `postinst` 的原因**：原安装脚本要调用 `update-desktop-database`、
往 dde-file-manager 和 `/usr/share/applications` 写菜单项、还会 `runuser ... xdg-mime`。
容器里没有桌面环境，`dpkg -i` 会因这些命令失败而整个安装回滚。
所以改用 `dpkg-deb -x` 只解包内容，权限位由 deb 自带的 tar 原样恢复（`chrome-sandbox` 等不需要特殊处理，
因为启动时本来就用 `--no-sandbox`，与原 `.desktop` 里的参数一致）。

**为什么用 `--no-sandbox`**：容器内无法满足 Chromium SUID sandbox 的要求
（需要 setuid root 的 `chrome-sandbox`），官方 `.desktop` 里也是这么传的。
配套加了 `--disable-dev-shm-usage`（Docker 默认 `/dev/shm` 只有 64 MB，会让大目录列表崩）
和 `--disable-gpu`（没有真实 GPU，走软件合成更快更稳）。

---

## 12. 如果哪天想不用 Docker

替代思路（不是本包的方案，仅供参考）：用 `BaiduPCS-Go` 这类第三方 CLI 直接对接网盘 API，
纯命令行、无 GUI、可脚本化。缺点是功能远少于官方客户端（没有相册、同步盘、在线预览等），
且有账号安全风险。本包选择官方客户端 + 容器，是为了保住功能完整性和登录态合法性。

---

## 13. 让 NAS 重启后自动恢复

如果每次重启 NAS 后都要手动去 Container Manager 点「启动」，按下面两步处理。

### 第 1 步：把重启策略改成 always

`unless-stopped` 的语义是「**除非它被显式停止过**」。只要点过一次「停止」（或执行过
`docker stop`），容器就被打上「手动停止」的标记，之后重启再多次也不会自己起来。
`always` 不理会这个标记，Docker 守护进程一启动就把容器拉起。

配套的 `docker-compose.yml` 已经改成 `always`。容器如果已经在跑，**不用重建**，
直接改现有容器的策略：

```bash
sudo docker update --restart always baidunetdisk
sudo docker inspect -f '当前重启策略: {{.HostConfig.RestartPolicy.Name}}' baidunetdisk
```

第二条命令应输出 `always`。

### 第 2 步：加一个开机触发的任务（保险）

DSM 的 Container Manager 在开机早期偶尔会把项目标记为停止，加一个开机任务兜底：

1. 把 `tools/dsm-boot-start.sh` 传到 NAS，例如 `/volume1/docker/baidunetdisk/`
2. 控制面板 → **任务计划** → 新增 → **触发的任务** → **用户自定义的脚本**
3. 事件选 **开机**，用户选 **root**，命令填：

   ```bash
   sh /volume1/docker/baidunetdisk/dsm-boot-start.sh
   ```

4. 保存后右键该任务 → **运行**，先手工验证一次

脚本会等 Docker 守护进程就绪（最多 120 秒）再拉起容器，容器本来就在运行则什么都不做。
日志写到 `/var/log/baidunetdisk-boot.log`。

### 怎么验证真的修好了

```bash
sudo docker stop baidunetdisk      # 故意停掉，模拟"手动停止过"的状态
```

然后重启 NAS，等 2 分钟，浏览器直接打开 `http://NAS地址:6080`。
能进界面就说明配置生效；若还不行，看 `/var/log/baidunetdisk-boot.log` 记录了哪一步失败。
