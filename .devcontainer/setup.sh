#!/usr/bin/env bash
set -e
npm config set registry https://registry.npmmirror.com
npm i -g @deepseek-ai/dsh@0.3.0-rc.2
npm i -g pnpm || true
echo "DSH_INSTALLED $(dsh --version 2>/dev/null | head -1)"
