# 百度网盘 Linux 客户端 → 群晖 DSM 移植

把百度网盘官方 Linux 客户端（`baidunetdisk_8.9.7_amd64.deb`）做成可直接部署的容器镜像，
内置 Xvfb + openbox + x11vnc + noVNC，让**没有任何图形环境**的机器（群晖 DSM、无头 Linux 服务器）
能用浏览器操作完整的官方客户端。

已发布镜像：**`zzeking/baidunetdisk:8.9.7-r2`**（Docker Hub，linux/amd64，约 1.58 GB）

```bash
docker run -d --name baidunetdisk --platform linux/amd64 \
  --restart unless-stopped --shm-size=1g --ulimit memlock=-1 \
  -e PUID=1026 -e PGID=100 -e VNC_PASSWORD='你的密码' \
  -v /volume1/docker/baidunetdisk/config:/config \
  -v /volume1/downloads:/downloads \
  -p 6080:6080 zzeking/baidunetdisk:8.9.7-r2
```

浏览器打开 `http://你的地址:6080` 即可，无需任何 URL 参数。

## 目录结构

```
.
├── synology-baidunetdisk/          移植工程（全部交付物都在这）
│   ├── Dockerfile                  两阶段构建，deb 不进最终镜像
│   ├── docker-compose.yml          Container Manager「项目」直接可用
│   ├── build.sh                    构建 / 导出 / 启动
│   ├── rootfs/                     启动脚本与 noVNC 入口页
│   ├── docs/                       依赖验证报告、截图、Hub 说明文档
│   ├── tools/                      解包、ELF 依赖分析、镜像核验脚本
│   └── README.md                   ← 详细安装指南从这里看
└── baidunetdisk_8.9.7_amd64.deb    原始安装包（已在 .gitignore 中排除）
```

**详细部署步骤、参数说明、故障排查请直接看 [synology-baidunetdisk/README.md](synology-baidunetdisk/README.md)。**

## 关于原始 deb

原始安装包 255 MB，是二进制而非源码，所以**没有纳入版本控制**。需要重新构建镜像时，
把它放回仓库根目录即可（`build.sh` 和 `Dockerfile` 都会自动找到它）。

SHA256：`6C0A5DF4FE90F7F1AA5E07E9A7044E3E4D1B6CCAA7BEABDC1F7F9CC25FA3B31C`

## 技术要点

- 客户端要求 **glibc ≥ 2.28**（`libkernel.so`），DSM 7.0/7.1 只有 2.26，必须靠容器自带
- GUI 依赖 54 个 SONAME，含 GTK3 + gtkmm-2.4（GTK2 的 C++ 绑定），DSM 本体没有
- 依赖集合由 ELF 的 `DT_NEEDED` 与 `.gnu.version_r` 逐个推导，`tools/deps_coverage.py` 可复验
- 镜像在 Ubuntu 20.04 + Docker 28 上完成构建、运行、截图、崩溃自愈、registry 一致性全套验证

## 免责声明

本仓库为个人重新打包，与百度公司无任何关联。镜像内含百度网盘专有客户端程序，
版权归百度所有，请仅在你有合法使用权的前提下使用，不要用于商业分发。
