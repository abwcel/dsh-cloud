#!/usr/bin/env bash
# 启动 DSH Web（经 cloudflared 隧道对外），并把访问地址与诊断信息自报到仓库
set -u
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
GH_HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
LOG=/tmp/dsh.log
CF_LOG=/tmp/cloudflared.log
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

# 0) cloudflared 隧道
if ! command -v cloudflared >/dev/null 2>&1; then
  curl -fsSL -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null \
    || curl -fsSL -o "$HOME/cloudflared" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 2>/dev/null
  CF_BIN=$(command -v cloudflared || echo "$HOME/cloudflared")
  chmod +x "$CF_BIN" 2>/dev/null
fi
CF_BIN=$(command -v cloudflared || echo "$HOME/cloudflared")
if ! pgrep -f "cloudflared tunnel" >/dev/null 2>&1; then
  : > "$CF_LOG"
  nohup "$CF_BIN" tunnel --url http://127.0.0.1:3080 --no-autoupdate > "$CF_LOG" 2>&1 &
fi
CF_URL=""
for i in $(seq 1 40); do
  CF_URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" | head -1)
  [ -n "$CF_URL" ] && break
  sleep 2
done
CF_HOST="${CF_URL#https://}"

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

# 2) 启动 dsh web（信任 github.dev 与 cloudflared 两个 host）
if ! pgrep -f "dsh web" >/dev/null 2>&1; then
  : > "$LOG"
  extra=()
  [ -n "$CF_HOST" ] && extra+=(--trusted-host "$CF_HOST" --public-url "$CF_URL")
  nohup dsh web --host 127.0.0.1 --port 3080 --no-open \
    --trusted-host "$GH_HOST" --public-url "https://$GH_HOST" "${extra[@]}" \
    > "$LOG" 2>&1 &
fi

url=""
for i in $(seq 1 60); do
  url=$(grep -oE 'https?://[^ ]*token=[A-Za-z0-9._~%-]+' "$LOG" | head -1)
  [ -n "$url" ] && break
  sleep 2
done
tok="${url##*token=}"
if [ -n "$CF_URL" ] && [ -n "$tok" ]; then
  pub="${CF_URL}/?token=${tok}"
  printf '%s' "$pub" > /tmp/dsh-url.txt
  upload /tmp/dsh-url.txt state/dsh-url.txt
fi

# 3) 诊断
sleep 5
{
  echo "== date $(date -u)"
  echo "== cf url ${CF_URL:-none}"
  echo "== ps"; ps -ef | grep -E 'dsh web|cloudflared' | grep -v grep | head -10
  echo "== dsh.log"; tail -c 3000 "$LOG" 2>&1
  echo "== cloudflared.log"; tail -c 1500 "$CF_LOG" 2>&1
  echo "== bootstrap.log"; tail -c 2000 /tmp/bootstrap.log 2>&1
  echo "== local curl"; curl -s -o /dev/null -w "local=%{http_code}\n" "http://127.0.0.1:3080/?token=${tok}"; curl -s -o /dev/null -w "cf=%{http_code}\n" "${CF_URL}/?token=${tok}"
  echo "== listen"; (ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null) | grep 3080
} > /tmp/diag.txt
upload /tmp/diag.txt state/diag.txt
