#!/usr/bin/env bash
# dev-lan.sh
#
# 显式绑局域网 IP（0.0.0.0）启动 Next.js dev server。
# 让同 WiFi / 同网段的设备可以通过 http://<电脑 LAN IP>:3000 访问。
#
# 用法：
#   ./scripts/dev-lan.sh
# 或：
#   bash scripts/dev-lan.sh
#
# 自动获取本机内网 IPv4（优先 en0 即 Wi-Fi，回落 en1），打印给用户。

set -e

# 取内网 IP（macOS 优先 Wi-Fi 接口 en0）
LAN_IP="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo '<未获取到>')"

cat <<EOF
┌──────────────────────────────────────────────────────────┐
│  LAN dev mode                                             │
│  本机访问: http://localhost:3000                          │
│  同局域网访问: http://${LAN_IP}:3000                       │
│                                                           │
│  退出: Ctrl+C                                            │
└──────────────────────────────────────────────────────────┘
EOF

cd "$(dirname "$0")/.."
exec pnpm dev --hostname 0.0.0.0 -p 3000
