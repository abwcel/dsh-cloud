#!/usr/bin/env bash
# 启动 DSH Web（经 cloudflared http2 隧道对外），带看护循环：隧道挂了就重起并同步 host
set -u
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
GH_HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
LOG=/tmp/dsh.log
CF_LOG=/tmp/cloudflared.log
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${GITHUB_REPOSITORY:-abwcel/dsh-cloud}"
STATE=/tmp/state
mkdir -p "$STATE"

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

# 0) cloudflared 二进制
CF_BIN=$(command -v cloudflared || true)
if [ -z "$CF_BIN" ]; then
  curl -fsSL -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null \
    || curl -fsSL -o "$HOME/cloudflared" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null
  CF_BIN=$(command -v cloudflared || echo "$HOME/cloudflared")
  chmod +x "$CF_BIN" 2>/dev/null
fi

# 1) 应用 bootstrap（只做一次）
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

CF_URL=""
CF_HOST=""
TOK=""
LAST_CF=""
LAST_URL=""
LAST_DIAG=0

start_tunnel() {
  pkill -f "cloudflared tunnel" 2>/dev/null; sleep 1
  : > "$CF_LOG"
  nohup "$CF_BIN" tunnel --protocol http2 --url http://127.0.0.1:3080 --no-autoupdate >> "$CF_LOG" 2>&1 &
  for i in $(seq 1 45); do
    CF_URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" | head -1)
    [ -n "$CF_URL" ] && break
    sleep 1
  done
  CF_HOST="${CF_URL#https://}"
}

start_dsh() {
  pkill -f "dsh web" 2>/dev/null; sleep 1
  : > "$LOG"
  local extra=()
  [ -n "$CF_HOST" ] && extra+=(--trusted-host "$CF_HOST" --public-url "$CF_URL")
  nohup dsh web --host 127.0.0.1 --port 3080 --no-open \
    --trusted-host "$GH_HOST" --public-url "https://$GH_HOST" "${extra[@]}" > "$LOG" 2>&1 &
  local url=""
  for i in $(seq 1 60); do
    url=$(grep -oE 'https?://[^ ]*token=[A-Za-z0-9._~%-]+' "$LOG" | head -1)
    [ -n "$url" ] && break
    sleep 1
  done
  TOK="${url##*token=}"
}

# 首次
start_tunnel
start_dsh

while true; do
  # 隧道死了就重起
  if ! pgrep -f "cloudflared tunnel" >/dev/null 2>&1; then
    start_tunnel
  fi
  # dsh 死了、或信任的 host 与当前隧道不一致 → 重起 dsh
  if ! pgrep -f "dsh web" >/dev/null 2>&1 || { [ -n "$CF_HOST" ] && ! pgrep -f -- "--trusted-host $CF_HOST" >/dev/null 2>&1; }; then
    start_dsh
  fi
  # 地址变了就上传
  if [ -n "$CF_URL" ] && [ -n "$TOK" ]; then
    pub="${CF_URL}/?token=${TOK}"
    if [ "$pub" != "$LAST_URL" ]; then
      printf '%s' "$pub" > "$STATE/dsh-url.txt"
      upload "$STATE/dsh-url.txt" state/dsh-url.txt
      LAST_URL="$pub"
    fi
  fi
  # 诊断（每 60 秒）
  now=$(date +%s)
  if [ $((now - LAST_DIAG)) -ge 60 ]; then
    LAST_DIAG=$now
    {
      echo "== date $(date -u)"
      echo "== cf url ${CF_URL:-none} tok ${TOK:+set}"
      echo "== ps"; ps -ef | grep -E 'dsh web|cloudflared' | grep -v grep | head -10
      echo "== dsh.log"; tail -c 1500 "$LOG" 2>&1
      echo "== cloudflared.log"; tail -c 2500 "$CF_LOG" 2>&1
      echo "== local curl"; curl -s -o /dev/null -w "local=%{http_code}\n" --max-time 10 "http://127.0.0.1:3080/?token=${TOK}"
      echo "== cf curl"; curl -s -o /dev/null -w "cf=%{http_code}\n" --max-time 15 "${CF_URL}/?token=${TOK}"
    } > "$STATE/diag.txt" 2>&1
    upload "$STATE/diag.txt" state/diag.txt
  fi
  sleep 10
done
