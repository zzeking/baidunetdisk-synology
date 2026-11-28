#!/usr/bin/env bash
# 健康检查：显示服务器、主进程、noVNC 三样都在才算健康。
# 用 /dev/tcp 而不是 curl，省一个包。
set -uo pipefail

[[ -S /tmp/.X11-unix/X99 ]] || { echo "Xvfb 未运行"; exit 1; }
pgrep -f '/opt/baidunetdisk/baidunetdisk' >/dev/null 2>&1 \
  || { echo "百度网盘进程不在"; exit 1; }

port="${NOVNC_PORT:-6080}"
if ! (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
  echo "noVNC 端口 ${port} 不通"
  exit 1
fi
exec 3>&- 2>/dev/null || true

echo "ok"
exit 0
