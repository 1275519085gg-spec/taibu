#!/usr/bin/env bash
# dev-local.sh
#
# 本地开发启动脚本（带系统代理）。
#
# 背景：Supabase、Google Gemini 等域名在本地网络直连会被 TLS 层重置
# （Recv failure: Connection reset by peer），必须经本地代理（Clash 等）出网。
# Node 24 支持 NODE_USE_ENV_PROXY=1，配合 HTTP_PROXY/HTTPS_PROXY 让
# 全局 fetch（含 supabase-js / AI SDK）自动走代理。
#
# 用法：
#   ./scripts/dev-local.sh
#   TAIBU_PROXY_PORT=7890 ./scripts/dev-local.sh
#
# 若本机没有代理，可直接 `pnpm dev`（但 Supabase 相关功能会间歇性失败）。

set -e

PROXY_HOST="${TAIBU_PROXY_HOST:-127.0.0.1}"
PROXY_PORT="${TAIBU_PROXY_PORT:-7897}"

if ! nc -z "${PROXY_HOST}" "${PROXY_PORT}" 2>/dev/null; then
  echo "⚠️  未检测到 ${PROXY_HOST}:${PROXY_PORT} 上的本地代理。"
  echo "    如仍需代理，请设置 TAIBU_PROXY_HOST / TAIBU_PROXY_PORT 后重试。"
  echo "    继续以直连方式启动…"
  exec pnpm dev "$@"
fi

export NODE_USE_ENV_PROXY=1
export HTTP_PROXY="http://${PROXY_HOST}:${PROXY_PORT}"
export HTTPS_PROXY="${HTTP_PROXY}"
export ALL_PROXY="${HTTP_PROXY}"
export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1}"

cd "$(dirname "$0")/.."
exec pnpm dev "$@"
