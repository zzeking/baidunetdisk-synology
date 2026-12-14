# syntax=docker/dockerfile:1
#
# 百度网盘 8.9.7 (amd64) -> Synology DSM 7.2 / 7.3 Container Manager
#
# 设计要点
#  1. 基底用 Debian 12 bookworm (glibc 2.36 / GLIBCXX_3.4.30)：与 DSM 7.2 自身的 glibc 2.36 对齐，
#     且该版本仍在支持期内（apt 源可用）。Debian 11 已过 LTS 期限，源随时可能归档，不再选用。
#  2. 两阶段构建：deb 只在第一阶段解包，最终镜像里不留 267MB 的安装包副本
#     （若用单阶段 COPY，即使后续 RUN 删掉，那一层仍会永久留在镜像里）。
#  3. 用 dpkg-deb -x 解包而不是 dpkg -i：原包 postinst 依赖 dde-file-manager / update-desktop-database
#     这些桌面环境组件，容器里不存在会让安装直接失败；而且我们不需要它的桌面菜单项。
#  4. 权限位由 deb 自带 tar 保留（可执行位等），不经过宿主机文件系统。
#  5. GUI 无法在无显示设备的 DSM 上直接运行，所以容器内置 Xvfb + openbox + x11vnc + noVNC。

# ---------------------------------------------------------------------------
# 第一阶段：解包，产物只有 /app
# ---------------------------------------------------------------------------
FROM debian:12-slim AS payload

ARG DEB_FILE=baidunetdisk_8.9.7_amd64.deb
ARG APP_UID=1026
ARG APP_GID=1000

COPY ${DEB_FILE} /tmp/app.deb
# chown 必须放在这一阶段、和创建文件同一个 RUN 里：
# 放到下一阶段会对 COPY 进来的 697MB 文件做 metadata 修改，
# overlayfs 会把所有文件复制一份进新层，镜像凭空胖 697MB。
RUN dpkg-deb -x /tmp/app.deb /app \
    && test -x /app/opt/baidunetdisk/baidunetdisk \
    && chown -R "${APP_UID}:${APP_GID}" /app/opt/baidunetdisk

# ---------------------------------------------------------------------------
# 第二阶段：实际运行的镜像
# ---------------------------------------------------------------------------
FROM debian:12-slim

ARG DEBIAN_FRONTEND=noninteractive

LABEL org.opencontainers.image.title="baidunetdisk" \
      org.opencontainers.image.description="百度网盘 Linux 客户端 8.9.7 (amd64)，内置 Xvfb/noVNC，可用于群晖 DSM 7.2+ 等无显示环境的 NAS" \
      org.opencontainers.image.version="8.9.7-r2" \
      org.opencontainers.image.licenses="Proprietary" \
      org.opencontainers.image.base.name="docker.io/library/debian:12-slim"

# ---------------------------------------------------------------------------
# 1. 运行时依赖
# ---------------------------------------------------------------------------
# 前 47 个包由 tools/deps_coverage.py 从 ELF 的 DT_NEEDED 推导，覆盖全部 54 个 SONAME。
RUN apt-get update && apt-get install -y --no-install-recommends \
      libc6 libgcc-s1 libstdc++6 libatomic1 \
      libglib2.0-0 libgdk-pixbuf-2.0-0 libfontconfig1 libfreetype6 libexpat1 \
      libnss3 libnspr4 libcups2 libdbus-1-3 libasound2 \
      libatk1.0-0 libatk-bridge2.0-0 libatspi2.0-0 \
      libgtk-3-0 libgtk2.0-0 libpango-1.0-0 libpangoft2-1.0-0 libpangocairo-1.0-0 libcairo2 \
      libgtkmm-2.4-1v5 libglibmm-2.4-1v5 libatkmm-1.6-1v5 libpangomm-1.4-1v5 \
      libcairomm-1.0-1v5 "libsigc++-2.0-0v5" \
      libx11-6 libx11-xcb1 libxcb1 libxext6 libxrender1 libxfixes3 libxrandr2 \
      libxcomposite1 libxdamage1 libxi6 libxtst6 libxss1 libxcursor1 libxinerama1 \
      libxkbcommon0 libxkbcommon-x11-0 libxshmfence1 libdrm2 libgbm1 \
      libgl1 libegl1 \
      libsecret-1-0 libnotify4 \
    && apt-get install -y --no-install-recommends \
      xvfb x11vnc openbox xauth x11-utils xkb-data wmctrl \
      novnc websockify \
      dbus-x11 gosu procps tini \
      locales tzdata ca-certificates xdg-utils \
      fonts-noto-cjk fonts-dejavu-core fonts-noto-color-emoji \
      bzip2 \
    # 用 localedef 直接编译 locale，不依赖 /etc/locale.gen 的注释状态
    && localedef -i zh_CN -f UTF-8 zh_CN.UTF-8 \
    && localedef -i en_US -f UTF-8 en_US.UTF-8 \
    && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 2. 应用本体
# ---------------------------------------------------------------------------
# 运行身份：构建期用 1026:1000，运行时由 entrypoint 按 PUID/PGID 改写成 DSM 的实际 uid/gid。
# 注意构建期不能用 GID 100：Debian 基础镜像里 100 已被 users 组占用，groupadd 会失败。
ARG APP_UID=1026
ARG APP_GID=1000

RUN groupadd --gid "${APP_GID}" abc \
    && useradd --uid "${APP_UID}" --gid "${APP_GID}" --create-home \
       --shell /bin/bash --home-dir /config abc

# 属主已在上一步设好，这里只拷不 chown（拷进来的目录保留原 uid/gid）
COPY --from=payload /app/ /
RUN mkdir -p /downloads && chown -R "${APP_UID}:${APP_GID}" /config /downloads

# ---------------------------------------------------------------------------
# 3. 启动脚本
# ---------------------------------------------------------------------------
COPY rootfs/ /
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh \
    && mkdir -p /tmp/.X11-unix && chmod 1777 /tmp/.X11-unix

# ---------------------------------------------------------------------------
# 4. 运行环境
# ---------------------------------------------------------------------------
ENV LANG=zh_CN.UTF-8 \
    LANGUAGE=zh_CN:zh \
    LC_ALL=zh_CN.UTF-8 \
    TZ=Asia/Shanghai \
    DISPLAY=:99 \
    HOME=/config \
    XDG_CONFIG_HOME=/config/.config \
    XDG_CACHE_HOME=/config/.cache \
    XDG_DATA_HOME=/config/.local/share \
    SCREEN_WIDTH=1440 \
    SCREEN_HEIGHT=900 \
    SCREEN_DEPTH=24 \
    NOVNC_PORT=6080 \
    VNC_PORT=5900 \
    APP_RESTART=1 \
    APP_KEEP_VISIBLE=1 \
    APP_HIDE_GRACE=20

VOLUME ["/config", "/downloads"]
EXPOSE 5900 6080

HEALTHCHECK --interval=60s --timeout=10s --start-period=90s --retries=3 \
    CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
