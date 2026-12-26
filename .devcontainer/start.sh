#!/usr/bin/env bash
set -e
DOMAIN="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
HOST="${CODESPACE_NAME:-localhost}-3080.${DOMAIN}"
if pgrep -f "dsh web" >/dev/null 2>&1; then
  grep -o 'https\?://[^ ]*' /tmp/dsh.log | head -1 > /tmp/dsh-url.txt || true
  exit 0
fi
nohup dsh web --host 127.0.0.1 --port 3080 --no-open \
  --trusted-host "$HOST" --public-url "https://$HOST" \
  > /tmp/dsh.log 2>&1 &
sleep 4
grep -o 'https\?://[^ ]*' /tmp/dsh.log | head -1 > /tmp/dsh-url.txt || true
cat /tmp/dsh-url.txt
