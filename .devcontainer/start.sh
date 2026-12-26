#!/usr/bin/env bash
# 启动 DSH Web，并把访问地址与诊断信息自报到仓库，供本地 gh api 读取
set -u
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
LOG=/tmp/dsh.log
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${GITHUB_REPOSITORY:-abwcel/dsh-cloud}"

upload() { # upload <local-file> <repo-path>
  local f="$1" p="$2"
  [ -n "${GITHUB_TOKEN:-}" ] || return 0
  local api="https://api.github.com/repos/$REPO/contents/$p"
  local sha b64 body
  sha=$(curl -s -H "Authorization: Bearer $GITHUB_TOKEN" "$api" | sed -n 's/.*"sha": "\([0-9a-f]\{40\}\)".*/\1/p' | head -1)
  b64=$(base64 -w0 < "$f")
  if [ -n "$sha" ]; then
    body=$(printf '{"message":"state %s","content":"%s","sha":"%s"}' "$p" "$b64" "$sha")
  else
    body=$(printf '{"message":"state %s","content":"%s"}' "$p" "$b64")
  fi
  curl -s -X PUT -H "Authorization: Bearer $GITHUB_TOKEN" -H "Content-Type: application/json" -d "$body" "$api" > /dev/null
}

# 1) 应用 bootstrap（只做一次）：插件 + 模型配置 + 账号凭据
if [ -d "$REPO_DIR/bootstrap" ] && [ ! -f "$HOME/.dsh/.bootstrap-done" ]; then
  mkdir -p "$HOME/.dsh"
  cp -r "$REPO_DIR/bootstrap/workbuddy-vault" "$HOME/.dsh/" 2>/dev/null || true
  cp "$REPO_DIR"/bootstrap/.workbuddy-*.json "$HOME/.dsh/" 2>/dev/null || true
  if ! command -v pnpm >/dev/null 2>&1; then
    corepack enable pnpm >/dev/null 2>&1 || npm i -g pnpm >/dev/null 2>&1 || true
  fi
  { echo "--- pnpm: $(command -v pnpm || echo none)"; dsh plugin --profile web add dsh-connect-workbuddy@5.43.1; echo "--- plugin exit=$?"; node "$REPO_DIR/bootstrap/apply.mjs"; echo "--- apply exit=$?"; } >> /tmp/bootstrap.log 2>&1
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
if [ -n "$url" ]; then
  echo "$url" > /tmp/dsh-url.txt
  tok="${url##*token=}"
  pub="https://${HOST}/?token=${tok}"
  printf '%s' "$pub" > /tmp/dsh-url.txt
  upload /tmp/dsh-url.txt state/dsh-url.txt
fi

# 3) 诊断信息
sleep 5
{
  echo "== date $(date -u)"
  echo "== ps"; ps -ef | grep -E 'dsh' | grep -v grep | head -20
  echo "== dsh.log"; tail -c 4000 "$LOG" 2>&1
  echo "== bootstrap.log"; tail -c 3000 /tmp/bootstrap.log 2>&1
  echo "== profile"; ls "$HOME/.dsh/profiles/web" 2>&1 | head -20
  echo "== patch workbuddy count"; grep -c "dsh-connect-workbuddy" "$HOME/.dsh/profiles/web/cordis.patch.yml" 2>&1
  echo "== listen"; (ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null) | grep 3080
} > /tmp/diag.txt
upload /tmp/diag.txt state/diag.txt
