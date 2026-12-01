#!/bin/sh
# 群晖 DSM 开机自启脚本（最后一道保险）
#
# 为什么需要它：compose 里已经设了 restart: always，正常情况下 NAS 重启后容器会自己回来。
# 但 DSM 的 Container Manager 在某些时序下（守护进程尚未就绪、或项目被标记为停止）
# 会让容器停在退出状态。这个脚本挂在「触发的任务 → 开机」上，确保容器一定会被拉起。
#
# 安装方法：
#   控制面板 → 任务计划 → 新增 → 触发的任务 → 用户自定义的脚本
#   事件：开机    用户：root    然后把本文件内容整个粘进去。
#
# 手工执行也可以，用来验证脚本本身没问题：
#   sudo sh /volume1/docker/baidunetdisk/dsm-boot-start.sh

CONTAINER=${CONTAINER:-baidunetdisk}
LOG=${LOG:-/var/log/baidunetdisk-boot.log}

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG" 2>/dev/null
}

# 找到 docker 命令：DSM 上 Container Manager 装在 /usr/local/bin
if command -v docker >/dev/null 2>&1; then
    DOCKER=$(command -v docker)
elif [ -x /usr/local/bin/docker ]; then
    DOCKER=/usr/local/bin/docker
else
    log "ERROR: 找不到 docker 命令，Container Manager 可能未安装"
    exit 1
fi

# 开机早期 Docker 守护进程往往还没起来，最多等 120 秒
i=0
while [ "$i" -lt 60 ]; do
    if "$DOCKER" info >/dev/null 2>&1; then
        break
    fi
    i=$((i + 1))
    sleep 2
done

if ! "$DOCKER" info >/dev/null 2>&1; then
    log "ERROR: Docker 守护进程 120 秒内未就绪"
    exit 1
fi

if ! "$DOCKER" inspect "$CONTAINER" >/dev/null 2>&1; then
    log "ERROR: 容器 $CONTAINER 不存在（是否还没创建？）"
    exit 1
fi

running=$("$DOCKER" inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)
if [ "$running" = "true" ]; then
    log "容器已在运行，无需处理"
else
    if "$DOCKER" start "$CONTAINER" >>"$LOG" 2>&1; then
        log "容器已启动"
    else
        log "ERROR: 启动失败，请检查 docker logs $CONTAINER"
        exit 1
    fi
fi

exit 0
