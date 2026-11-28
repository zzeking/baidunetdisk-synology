#!/usr/bin/env bash
# 用 Docker Hub API 更新仓库说明。令牌从 stdin 读入，不出现在命令行参数里。
#
# 注意：从 Windows 经 ssh 管道传入时会带 \r，必须在解析前剔除，
# 否则 JSON 里混入回车字符，Docker Hub 会返回 400 malformed request。
set -euo pipefail

REPO_SLUG="zzeking/baidunetdisk"

TOK=$(tr -d '\r\n' < /dev/stdin)
[ -n "$TOK" ] || { echo "NO_TOKEN"; exit 1; }

case "$TOK" in
  dckr_pat_*) : ;;
  *) echo "TOKEN_FORMAT_UNEXPECTED（应以 dckr_pat_ 开头）"; exit 1 ;;
esac
echo "token_len=${#TOK}"

JWT=$(curl -sf -X POST https://hub.docker.com/v2/users/login/ \
        -H 'Content-Type: application/json' \
        --data-binary "$(python3 -c 'import json,sys; print(json.dumps({"username":"zzeking","password":sys.argv[1]}))' "$TOK")" \
      | python3 -c 'import sys,json; print(json.load(sys.stdin)["token"])') \
  || { echo "LOGIN_FAIL"; exit 1; }
echo "JWT_OK"

python3 - <<'PY' > /tmp/body.json
import json
with open('/tmp/desc.md', encoding='utf-8') as fh:
    print(json.dumps({'full_description': fh.read()}))
PY

code=$(curl -s -o /tmp/patch.out -w '%{http_code}' -X PATCH \
  "https://hub.docker.com/v2/repositories/${REPO_SLUG}/" \
  -H "Authorization: JWT ${JWT}" \
  -H 'Content-Type: application/json' \
  --data-binary @/tmp/body.json)

echo "PATCH_HTTP=${code}"
if [ "$code" = "200" ]; then
  python3 - <<'PY'
import json
d = json.load(open('/tmp/patch.out'))
print("repo        :", d.get("name"))
print("namespace   :", d.get("namespace"))
print("is_private  :", d.get("is_private"))
print("desc_chars  :", len(d.get("full_description") or ""))
print("last_updated:", d.get("last_updated"))
PY
else
  echo "--- 响应 ---"
  head -c 500 /tmp/patch.out
  echo
fi
