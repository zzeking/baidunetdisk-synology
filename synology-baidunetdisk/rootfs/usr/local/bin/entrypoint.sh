#!/usr/bin/env bash
# 容器入口：起虚拟显示 -> 起 VNC/noVNC -> 以普通用户身份拉起百度网盘
#
# 设计说明
#  - 所有可写状态都落在 /config，删容器不丢登录态和传输列表。
#  - 下载目录通过 /downloads 暴露，并额外把 ~/Downloads 指向它，
#    这样即使应用默认往用户目录下载，文件也会落在 NAS 共享盘上。
#  - dbus 会话总线用 dbus-launch 拉起，并在需要时放开 socket 权限，
#    否则 root 起的总线普通用户连不上。
set -euo pipefail

APP_USER=abc
APP_BIN=/opt/baidunetdisk/baidunetdisk
XVFB_DISPLAY=:99

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
warn() { log "WARN: $*" >&2; }
die()  { log "FATAL: $*" >&2; exit 1; }

PUID="${PUID:-1026}"
PGID="${PGID:-100}"
TZ="${TZ:-Asia/Shanghai}"
SCREEN_WIDTH="${SCREEN_WIDTH:-1440}"
SCREEN_HEIGHT="${SCREEN_HEIGHT:-900}"
SCREEN_DEPTH="${SCREEN_DEPTH:-24}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
VNC_PORT="${VNC_PORT:-5900}"
NOVNC_PORT="${NOVNC_PORT:-6080}"
APP_RESTART="${APP_RESTART:-1}"
# 窗口看护：进程活着但窗口消失了就重启应用（见文件末尾的说明）
APP_KEEP_VISIBLE="${APP_KEEP_VISIBLE:-1}"
APP_HIDE_GRACE="${APP_HIDE_GRACE:-20}"

# --------------------------------------------------------------------------
# 参数校验：数值不对时早失败，比 Chromium 崩溃好排查
# --------------------------------------------------------------------------
for v in PUID PGID SCREEN_WIDTH SCREEN_HEIGHT SCREEN_DEPTH VNC_PORT NOVNC_PORT; do
  [[ "${!v}" =~ ^[0-9]+$ ]] || die "$v 必须是数字，当前值 '${!v}'"
done
[[ -x "$APP_BIN" ]] || die "找不到可执行文件 $APP_BIN，镜像构建可能失败"
[[ $SCREEN_DEPTH =~ ^(8|16|24|32)$ ]] || die "SCREEN_DEPTH 只能是 8/16/24/32"

# --------------------------------------------------------------------------
# 环境
# --------------------------------------------------------------------------
export HOME=/config
export XDG_CONFIG_HOME=/config/.config
export XDG_CACHE_HOME=/config/.cache
export XDG_DATA_HOME=/config/.local/share
export DISPLAY="$XVFB_DISPLAY"
export TZ

# 先判断时区文件存在：ln 对不存在的目标同样返回 0，直接 ln 会静默产生悬空链接
if [[ -f "/usr/share/zoneinfo/${TZ}" ]]; then
  ln -sf "/usr/share/zoneinfo/${TZ}" /etc/localtime
else
  warn "时区 ${TZ} 无效，沿用 UTC"
fi

mkdir -p /config /downloads "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" \
         /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix

# 让应用的默认下载落点也指向共享盘
[[ -e /config/Downloads ]] || ln -sfn /downloads /config/Downloads

# --------------------------------------------------------------------------
# 用户身份对齐：让容器内 uid 与 DSM 共享文件夹属主一致，避免写权限问题
# --------------------------------------------------------------------------
if [[ "$(id -u "$APP_USER")" != "$PUID" ]]; then
  log "调整 $APP_USER uid -> $PUID"
  usermod -o -u "$PUID" "$APP_USER"
fi
if [[ "$(id -g "$APP_USER")" != "$PGID" ]]; then
  log "调整 $APP_USER gid -> $PGID"
  groupmod -o -g "$PGID" "$APP_USER"
fi

# /config 需要递归纠偏（历史文件可能是别的 uid）；/downloads 只改顶层，
# 避免在大容量共享目录上做全量 chown。
chown -R "$PUID:$PGID" /config "$XDG_CACHE_HOME" "$XDG_DATA_HOME" 2>/dev/null || true
chown "$PUID:$PGID" /downloads 2>/dev/null || true
chown -R "$PUID:$PGID" /opt/baidunetdisk 2>/dev/null || true

# --------------------------------------------------------------------------
# dbus
# --------------------------------------------------------------------------
# Chromium 会同时连接系统总线和会话总线，缺任何一个都会刷一堆
# "Failed to connect to the bus"。两个都起，把噪音消掉。
if command -v dbus-daemon >/dev/null 2>&1; then
  mkdir -p /run/dbus
  if dbus-daemon --system --fork >/dev/null 2>&1; then
    log "dbus 系统总线已就绪"
  else
    warn "dbus 系统总线未启动（不影响应用运行）"
  fi
fi

# 用 dbus-launch 而不是 --address 直连：dbus-daemon 的 --address 只在配了
# --config-file 时才生效。dbus-launch 通常在 Linux 上给出 abstract socket，
# 不受文件权限限制；若退化成 path socket，则需放开权限让普通用户能连。
if command -v dbus-launch >/dev/null 2>&1; then
  bus_env="$(dbus-launch --sh-syntax 2>/dev/null || true)"
  if [[ -n "$bus_env" ]]; then
    eval "$bus_env"
    export DBUS_SESSION_BUS_ADDRESS
    if [[ "$DBUS_SESSION_BUS_ADDRESS" == *"path="* ]]; then
      bus_path="${DBUS_SESSION_BUS_ADDRESS#*path=}"
      bus_path="${bus_path%%,*}"
      [[ -e "$bus_path" ]] && chmod 777 "$bus_path" 2>/dev/null || true
    fi
    log "dbus 会话总线已就绪"
  else
    warn "dbus 会话总线启动失败，应用仍可运行，但通知/剪贴板可能受限"
  fi
fi

# --------------------------------------------------------------------------
# 退出清理
# --------------------------------------------------------------------------
cleanup() {
  log "收到退出信号，正在停止组件"
  pkill -TERM -f "$APP_BIN" 2>/dev/null || true
  pkill -TERM -f "websockify" 2>/dev/null || true
  pkill -TERM -x x11vnc 2>/dev/null || true
  pkill -TERM -x openbox 2>/dev/null || true
  pkill -TERM -x Xvfb 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 0' TERM INT

# --------------------------------------------------------------------------
# 虚拟显示
# --------------------------------------------------------------------------
log "启动 Xvfb ${SCREEN_WIDTH}x${SCREEN_HEIGHT}x${SCREEN_DEPTH} 于 ${XVFB_DISPLAY}"
rm -f "/tmp/.X11-unix/X${XVFB_DISPLAY#:}" "/tmp/.X${XVFB_DISPLAY#:}-lock"
Xvfb "$XVFB_DISPLAY" -screen 0 "${SCREEN_WIDTH}x${SCREEN_HEIGHT}x${SCREEN_DEPTH}" \
     -ac -nolisten tcp +extension GLX +extension RANDR +render -noreset \
     >/tmp/xvfb.log 2>&1 &

for _ in $(seq 1 50); do
  [[ -S "/tmp/.X11-unix/X${XVFB_DISPLAY#:}" ]] && break
  sleep 0.2
done
[[ -S "/tmp/.X11-unix/X${XVFB_DISPLAY#:}" ]] || { cat /tmp/xvfb.log; die "Xvfb 未能启动"; }
log "Xvfb 就绪"

# 辅助进程（openbox / x11vnc / websockify）以 root 运行，但它们没有任何东西需要写进 /config。
# 把它们的 HOME 与 XDG 目录指向 /tmp：否则会在用户的配置卷里留下 root 属主的文件，
# 而 DSM 的 File Station 删不掉这类文件，清理共享文件夹时会很麻烦。
AUX_ENV=(env -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME HOME=/tmp TMPDIR=/tmp)

# 窗口管理器：没有它，弹窗会跑到屏幕左上角且无法拖动。
# 注意：登录窗口被应用硬固定成 905x547（WM_NORMAL_HINTS 里 min size == max size），
# 任何窗口管理器都最大化不了它，桌面比它大就必然留黑边，这是正常现象而非故障。
# 想让画面更紧凑，把 SCREEN_WIDTH/SCREEN_HEIGHT 调成接近 960x600 即可。

# openbox 的配置放在 /tmp（AUX_ENV 里把 HOME 指过去了），每次启动都重新铺一遍，
# 内容是镜像里 /etc/xdg/openbox 下的默认配置加我们自己加的右键菜单。
mkdir -p /tmp/.config/openbox
for f in rc.xml menu.xml; do
  [[ -f "/etc/xdg/openbox/$f" ]] && cp -f "/etc/xdg/openbox/$f" "/tmp/.config/openbox/$f"
done

"${AUX_ENV[@]}" openbox --sm-disable >/tmp/openbox.log 2>&1 &
sleep 0.5

# --------------------------------------------------------------------------
# VNC
# --------------------------------------------------------------------------
VNC_ARGS=(-display "$XVFB_DISPLAY" -forever -shared -noxdamage -rfbport "$VNC_PORT"
          -desktop baidunetdisk -quiet)
if [[ -n "$VNC_PASSWORD" ]]; then
  # umask 只在子 shell 里收紧，不能泄漏到后面：否则应用下载的文件会变成 0600
  ( umask 077; x11vnc -storepasswd "$VNC_PASSWORD" /tmp/.vncpass >/dev/null 2>&1 )
  VNC_ARGS+=(-rfbauth /tmp/.vncpass)
  log "VNC 已启用密码保护"
else
  VNC_ARGS+=(-nopw)
  warn "未设置 VNC_PASSWORD，VNC/noVNC 无密码。请勿把端口暴露到公网"
fi
"${AUX_ENV[@]}" x11vnc "${VNC_ARGS[@]}" >/tmp/x11vnc.log 2>&1 &
log "x11vnc 已启动，端口 ${VNC_PORT}"

# --------------------------------------------------------------------------
# noVNC：浏览器直接访问，免装 VNC 客户端
# --------------------------------------------------------------------------
if [[ -d /usr/share/novnc ]]; then
  "${AUX_ENV[@]}" websockify --web=/usr/share/novnc "$NOVNC_PORT" "127.0.0.1:${VNC_PORT}" \
      >/tmp/websockify.log 2>&1 &
  log "noVNC 已启动：http://<NAS地址>:${NOVNC_PORT}/vnc.html"
else
  warn "未找到 /usr/share/novnc，仅提供原生 VNC 访问"
fi

# --------------------------------------------------------------------------
# 主程序
# --------------------------------------------------------------------------
# --no-sandbox            : 容器内 chrome-sandbox 无法满足 setuid 要求（原 .desktop 同样加了此参数）
# --disable-dev-shm-usage : Docker 默认 /dev/shm 仅 64M，大目录列表会直接崩
# --disable-gpu           : 无真实 GPU，走软件合成，避免 SwiftShader 报错
APP_FLAGS=(--no-sandbox --disable-dev-shm-usage --disable-gpu)

# 「点 X 应用就消失」的成因：
# 百度网盘点右上角 X 时并不退出，而是最小化到系统托盘。容器桌面里没有托盘、
# 也没有任务栏，窗口一被隐藏就再没有任何入口能把它调回来 —— 进程还活着，
# 所以"等进程退出再重启"的循环永远不会触发，用户只能重启容器。
# 对策：除了等进程退出，还盯住窗口数量。一旦窗口曾经出现过、之后连续消失
# 超过 APP_HIDE_GRACE 秒，就结束进程让主循环重新拉起，界面自动回来。
window_count() {
  DISPLAY="$XVFB_DISPLAY" wmctrl -l 2>/dev/null | wc -l | tr -d ' '
}

run_app_once() {
  gosu "$APP_USER" "$APP_BIN" "${APP_FLAGS[@]}" &
  local pid=$! shown=0 hidden=0 n rc=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 5
    n=$(window_count)
    if [[ "${n:-0}" -gt 0 ]]; then
      shown=1
      hidden=0
    elif [[ "$shown" == "1" && "$APP_KEEP_VISIBLE" == "1" ]]; then
      hidden=$((hidden + 5))
      if (( hidden >= APP_HIDE_GRACE )); then
        warn "窗口已消失 ${hidden} 秒（多半是被最小化到托盘），重启应用以恢复界面"
        kill -TERM "$pid" 2>/dev/null || true
        pkill -TERM -f "$APP_BIN" 2>/dev/null || true
        break
      fi
    fi
  done
  wait "$pid" 2>/dev/null || rc=$?
  return "$rc"
}

attempt=0
while : ; do
  attempt=$((attempt + 1))
  log "启动百度网盘（第 ${attempt} 次）"
  rc=0
  run_app_once || rc=$?
  log "百度网盘退出，退出码 ${rc}"
  [[ "$APP_RESTART" == "1" ]] || { log "APP_RESTART=0，容器结束"; exit "$rc"; }
  sleep 10
done
