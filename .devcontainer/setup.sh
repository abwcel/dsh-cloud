#!/usr/bin/env bash
set -e
npm config set registry https://registry.npmmirror.com
npm i -g @deepseek-ai/dsh
echo "DSH_INSTALLED $(dsh --version 2>/dev/null | head -1)"
