#!/bin/bash
# 可选：交叉编译 Linux/amd64 二进制并部署到你的服务器（systemd + Caddy）。
set -euo pipefail

SSH_HOST="${SSH_HOST:-root@your-server-ip}"
REMOTE_DIR="${REMOTE_DIR:-/opt/lumo-notes}"

cd "$(dirname "$0")/.."

echo "==> 交叉编译 Linux/amd64 二进制"
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -o /tmp/lumo-notes-server .

echo "==> 在服务器上准备目录与运行账号"
ssh "$SSH_HOST" "
  set -e
  id -u lumonotes &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin lumonotes
  mkdir -p $REMOTE_DIR
  chown lumonotes:lumonotes $REMOTE_DIR
"

echo "==> 上传二进制"
scp /tmp/lumo-notes-server "$SSH_HOST:$REMOTE_DIR/lumo-notes-server.new"
ssh "$SSH_HOST" "
  set -e
  mv $REMOTE_DIR/lumo-notes-server.new $REMOTE_DIR/lumo-notes-server
  chmod +x $REMOTE_DIR/lumo-notes-server
  chown lumonotes:lumonotes $REMOTE_DIR/lumo-notes-server
"

echo "==> 检查环境配置"
ssh "$SSH_HOST" "[ -f $REMOTE_DIR/env ]" || {
  scp deploy/env.example "$SSH_HOST:$REMOTE_DIR/env"
  echo "!! 已上传 env 模板到 $REMOTE_DIR/env，请填好真实密钥与域名后再重启。"
}

echo "==> 安装/更新 systemd 服务"
scp deploy/lumo-notes-server.service "$SSH_HOST:/etc/systemd/system/lumo-notes-server.service"
ssh "$SSH_HOST" "
  set -e
  systemctl daemon-reload
  systemctl enable lumo-notes-server
  systemctl restart lumo-notes-server
  systemctl status lumo-notes-server --no-pager -l | head -15
"
