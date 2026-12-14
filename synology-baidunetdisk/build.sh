#!/usr/bin/env bash
# 在 NAS（或任意装了 Docker 的 Linux）上构建 / 导出 / 启动镜像
#
#   ./build.sh build   # 构建镜像
#   ./build.sh save    # 导出成 tar.gz，便于拷到无外网的机器
#   ./build.sh run     # 用 docker run 直接起容器（不依赖 compose）
#   ./build.sh logs    # 跟踪日志
set -euo pipefail
cd "$(dirname "$0")"

IMAGE="${IMAGE:-baidunetdisk:8.9.7-r2}"
CONTAINER="${CONTAINER:-baidunetdisk}"
CONFIG_DIR="${CONFIG_DIR:-/volume1/docker/baidunetdisk/config}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-/volume1/downloads}"

need_docker() {
  command -v docker >/dev/null 2>&1 || { echo "找不到 docker 命令" >&2; exit 1; }
  docker info >/dev/null 2>&1 || { echo "无法连接 Docker 守护进程（试试 sudo）" >&2; exit 1; }
}

cmd_build() {
  need_docker
  shopt -s nullglob
  local debs=( ./*.deb )
  shopt -u nullglob
  (( ${#debs[@]} == 1 )) || {
    echo "当前目录需要有且只有一个 .deb，实际找到 ${#debs[@]} 个" >&2; exit 1; }
  echo ">> 使用包: ${debs[0]}"
  docker build --platform linux/amd64 -t "$IMAGE" .
  echo ">> 构建完成: $IMAGE"
  docker image ls "$IMAGE"
}

cmd_save() {
  need_docker
  local out="baidunetdisk-image.tar.gz"
  echo ">> 导出 $IMAGE -> $out（压缩后约 700MB~900MB）"
  docker save "$IMAGE" | gzip -1 > "$out"
  ls -lh "$out"
}

cmd_run() {
  need_docker
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  echo ">> 启动容器 $CONTAINER"
  docker run -d --name "$CONTAINER" \
    --platform linux/amd64 \
    --restart always \
    --shm-size=1g \
    --ulimit memlock=-1 \
    --tmpfs /tmp:size=2g,exec \
    -e PUID="${PUID:-1026}" \
    -e PGID="${PGID:-100}" \
    -e TZ="${TZ:-Asia/Shanghai}" \
    -e SCREEN_WIDTH="${SCREEN_WIDTH:-1440}" \
    -e SCREEN_HEIGHT="${SCREEN_HEIGHT:-900}" \
    -e VNC_PASSWORD="${VNC_PASSWORD:-}" \
    -v "${CONFIG_DIR}:/config" \
    -v "${DOWNLOAD_DIR}:/downloads" \
    -p 6080:6080 -p 5900:5900 \
    "$IMAGE"
  sleep 3
  docker ps --filter "name=$CONTAINER" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
}

cmd_logs() { docker logs -f --tail 100 "$CONTAINER"; }

case "${1:-build}" in
  build) cmd_build ;;
  save)  cmd_save ;;
  run)   cmd_run ;;
  logs)  cmd_logs ;;
  *) echo "用法: $0 {build|save|run|logs}" >&2; exit 1 ;;
esac
