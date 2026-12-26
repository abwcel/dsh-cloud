#!/usr/bin/env bash
# 启动 DSH Web（经 cloudflared http2 隧道对外）。
# 无参数：做一次性初始化后拉起看护进程并退出；--watch：看护循环（隧道/进程挂了自动重起）。
set -u
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
GH_HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
LOG=/tmp/dsh.log
CF_LOG=/tmp/cloudflared.log
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${GITHUB_REPOSITORY:-abwcel/dsh-cloud}"
STATE=/tmp/state
mkdir -p "$STATE"
CF_BIN=$(command -v cloudflared || echo "$HOME/cloudflared")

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

CF_URL=""; CF_HOST=""; TOK=""; LAST_URL=""; LAST_DIAG=0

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
    --trusted-host "$GH_HOST" --public-url "https://$GH_HOST" ${extra[@]+"${extra[@]}"} > "$LOG" 2>&1 &
  local url=""
  for i in $(seq 1 60); do
    url=$(grep -oE 'https?://[^ ]*token=[A-Za-z0-9._~%-]+' "$LOG" | head -1)
    [ -n "$url" ] && break
    sleep 1
  done
  TOK="${url##*token=}"
}

upload_url() {
  [ -n "$CF_URL" ] && [ -n "$TOK" ] || return 0
  local pub="${CF_URL}/?token=${TOK}"
  [ "$pub" = "$LAST_URL" ] && return 0
  printf '%s' "$pub" > "$STATE/dsh-url.txt"
  upload "$STATE/dsh-url.txt" state/dsh-url.txt
  LAST_URL="$pub"
}

upload_diag() {
  local now; now=$(date +%s)
  [ $((now - LAST_DIAG)) -ge 60 ] || return 0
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
}

watch_loop() {
  while true; do
    pgrep -f "cloudflared tunnel" >/dev/null 2>&1 || start_tunnel
    if ! pgrep -f "dsh web" >/dev/null 2>&1 || { [ -n "$CF_HOST" ] && ! pgrep -f -- "--trusted-host $CF_HOST" >/dev/null 2>&1; }; then
      start_dsh
    fi
    upload_url
    upload_diag
    sleep 10
  done
}

if [ "${1:-}" = "--watch" ]; then
  watch_loop
  exit 0
fi

# ---- 一次性初始化 ----
if [ -z "$(command -v cloudflared || true)" ] && [ ! -x "$CF_BIN" ]; then
  curl -fsSL -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null \
    || curl -fsSL -o "$HOME/cloudflared" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null
  CF_BIN=$(command -v cloudflared || echo "$HOME/cloudflared")
  chmod +x "$CF_BIN" 2>/dev/null
fi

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

start_tunnel
start_dsh
upload_url
upload_diag

# 看护进程：新会话（setsid），与 postStart 的进程组解耦
setsid nohup bash "$REPO_DIR/.devcontainer/start.sh" --watch >> /tmp/watchdog.log 2>&1 &
echo "watchdog started pid=$!"
