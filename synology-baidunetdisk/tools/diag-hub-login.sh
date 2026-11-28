#!/usr/bin/env bash
# 诊断 Docker Hub 登录接口：打印 HTTP 状态与响应体，不暴露完整令牌。
set -uo pipefail

read -r TOK
echo "token_len=${#TOK}"
echo "token_prefix=${TOK:0:8}..."

BODY=$(printf '{"username":"zzeking","password":"%s"}' "$TOK")

for url in \
  "https://hub.docker.com/v2/users/login/" \
  "https://hub.docker.com/v2/users/login"
do
  echo "--- POST ${url} ---"
  code=$(curl -sS -o /tmp/login.out -w '%{http_code}' -X POST "$url" \
           -H 'Content-Type: application/json' -d "$BODY" 2>&1)
  echo "http=${code}"
  echo "body_bytes=$(wc -c < /tmp/login.out)"
  head -c 300 /tmp/login.out; echo
done

echo "--- 直接用 docker 凭据验证（不打网络请求） ---"
docker login -u zzeking --password-stdin <<< "$TOK" 2>&1 | tail -2
