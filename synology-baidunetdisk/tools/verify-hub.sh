#!/usr/bin/env bash
# 通过 Docker Registry v2 API 核验已发布镜像与本机镜像是否逐字节一致。
# 不用 docker manifest inspect：某些 CLI 版本会输出 Go 结构体而不是 JSON。
set -euo pipefail

REPO="zzeking/baidunetdisk"
TAG="8.9.7-r2"
LOCAL_TAG="baidunetdisk:8.9.7-r2"

TOKEN=$(curl -s "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${REPO}:pull" \
        | python3 -c 'import sys,json; print(json.load(sys.stdin)["token"])')

curl -s -H "Authorization: Bearer ${TOKEN}" \
     -H "Accept: application/vnd.docker.distribution.manifest.v2+json" \
     -o /tmp/manifest.json -w "manifest_http=%{http_code}\n" \
     "https://registry-1.docker.io/v2/${REPO}/manifests/${TAG}"

python3 - "$LOCAL_TAG" <<'PY'
import json, subprocess, sys

local_tag = sys.argv[1]
m = json.load(open('/tmp/manifest.json'))

if 'config' not in m:
    print("manifest 内容异常:", json.dumps(m)[:200])
    sys.exit(1)

local = subprocess.check_output(
    ['docker', 'image', 'inspect', local_tag, '--format', '{{.Id}}']).decode().strip()
remote = m['config']['digest']
if not remote.startswith('sha256:'):
    remote = 'sha256:' + remote

print('config_local  :', local)
print('config_remote :', remote)
print('结论          :', '✅ 一致，Hub 上就是实测通过的那个镜像' if local == remote else '❌ 不一致')

layers = m.get('layers', [])
total = sum(l['size'] for l in layers)
print('层数          :', len(layers))
print('拉取体积      : %.1f MB（压缩后）' % (total / 1024 / 1024))
for l in sorted(layers, key=lambda x: -x['size']):
    print('    %8.1f MB  %s' % (l['size'] / 1024 / 1024, l['digest'][:22]))
PY

echo "--- Docker Hub 标签列表 ---"
curl -s "https://hub.docker.com/v2/repositories/${REPO}/tags/?page_size=10" | python3 -c '
import sys, json
d = json.load(sys.stdin)
print("  标签数:", d.get("count"))
for t in d.get("results", []):
    print("  {0:<10} {1:>8.1f} MB  {2}".format(
        t.get("name"), t.get("full_size", 0) / 1024 / 1024,
        (t.get("last_updated") or "")[:19]))
'
