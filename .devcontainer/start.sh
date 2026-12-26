#!/usr/bin/env bash
# 启动 DSH Web，并把访问地址（含启动 token）自报到仓库，供本地 gh api 读取
set -u
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
LOG=/tmp/dsh.log
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# 1) 应用 bootstrap（只做一次）：插件 + 模型配置 + 账号凭据
if [ -d "$REPO_DIR/bootstrap" ] && [ ! -f "$HOME/.dsh/.bootstrap-done" ]; then
  mkdir -p "$HOME/.dsh"
  cp -r "$REPO_DIR/bootstrap/workbuddy-vault" "$HOME/.dsh/" 2>/dev/null || true
  cp "$REPO_DIR"/bootstrap/.workbuddy-*.json "$HOME/.dsh/" 2>/dev/null || true
  if ! command -v pnpm >/dev/null 2>&1; then
    corepack enable pnpm >/dev/null 2>&1 || npm i -g pnpm >/dev/null 2>&1 || true
  fi
  dsh plugin --profile web add dsh-connect-workbuddy@5.43.1 >> /tmp/bootstrap.log 2>&1 || true
  node "$REPO_DIR/bootstrap/apply.mjs" >> /tmp/bootstrap.log 2>&1 || true
  touch "$HOME/.dsh/.bootstrap-done"
fi

# 2) 启动 dsh web
if ! pgrep -f "dsh web" >/dev/null 2>&1; then
  : > "$LOG"
  nohup dsh web --host 127.0.0.1 --port 3080 --no-open \
    --trusted-host "$HOST" --public-url "https://$HOST" \
    > "$LOG" 2>&1 &
fi

url=""
for i in $(seq 1 60); do
  url=$(grep -oE 'https?://[^ ]*token=[A-Za-z0-9._~%-]+' "$LOG" | head -1)
  [ -n "$url" ] && break
  sleep 2
done
[ -z "$url" ] && exit 0
echo "$url" > /tmp/dsh-url.txt

# 统一成公网地址
tok="${url##*token=}"
pub="https://${HOST}/?token=${tok}"

# 自报到仓库（GITHUB_TOKEN 由 Codespaces 注入）
if [ -n "${GITHUB_TOKEN:-}" ]; then
  api="https://api.github.com/repos/${GITHUB_REPOSITORY:-abwcel/dsh-cloud}/contents/state/dsh-url.txt"
  sha=$(curl -s -H "Authorization: Bearer $GITHUB_TOKEN" "$api" | sed -n 's/.*"sha": "\([0-9a-f]\{40\}\)".*/\1/p' | head -1)
  b64=$(printf '%s' "$pub" | base64 -w0)
  if [ -n "$sha" ]; then
    body=$(printf '{"message":"dsh url state","content":"%s","sha":"%s"}' "$b64" "$sha")
  else
    body=$(printf '{"message":"dsh url state","content":"%s"}' "$b64")
  fi
  curl -s -X PUT -H "Authorization: Bearer $GITHUB_TOKEN" -H "Content-Type: application/json" -d "$body" "$api" > /dev/null
fi
