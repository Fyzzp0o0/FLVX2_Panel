#!/bin/bash
# ============================================================
# FLVX2_Panel 免编译一键安装脚本（curl | bash）
#
# 用法：
#   curl -fsSL https://raw.githubusercontent.com/Fyzzp0o0/FLVX2_Panel/main/scripts/install-flvx2.sh | bash -s -- install
#
# 动作：
#   install          安装面板（下载预编译产物 + JDK21 + PostgreSQL + nginx + systemd）
#   install-agent    安装节点内核（下载预编译二进制 + config.json + systemd）
#   upgrade          升级面板
#   uninstall        卸载面板
#
# 环境变量：
#   PORT              面板 Web 端口（默认 6366）
#   WITH_NGINX        是否代装并配置 nginx（默认 1）
#   DB_NAME/DB_USER/DB_PASSWORD  PostgreSQL 配置（默认随机）
#   JWT_SECRET        JWT 密钥（默认随机）
#   NODE_SECRET       节点密钥（install-agent 时必填，面板创建节点后获得）
#   NODE_PANEL_ADDR   节点连接的面板地址（默认 本机IP:6365）
#   FLVX2_TARGET_VERSION  指定版本（默认 latest release）
# ============================================================
set -euo pipefail

ACTION="${1:-install}"
REPO_SLUG="${FLVX2_GITHUB_REPO:-Fyzzp0o0/FLVX2_Panel}"
APP_DIR="${FLVX2_PANEL_DIR:-/opt/flvx2}"
AGENT_DIR="${FLVX2_AGENT_DIR:-/opt/flvx2-agent}"
SERVICE_NAME="flvx2-backend"
AGENT_SERVICE="flvx2-agent"
WWW_DIR="${FLVX2_WWW_DIR:-/var/www/flvx2}"
PORT="${PORT:-6366}"
BACKEND_PORT="${BACKEND_PORT:-6365}"
DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-flvx2}"
DB_USER="${DB_USER:-flvx2}"
DB_PASSWORD="${DB_PASSWORD:-$(openssl rand -hex 12)}"
JWT_SECRET="${JWT_SECRET:-$(openssl rand -hex 16)}"
NODE_SECRET="${NODE_SECRET:-}"
NODE_PANEL_ADDR="${NODE_PANEL_ADDR:-}"
WITH_NGINX="${WITH_NGINX:-1}"
JAVA_HOME_DIR="${JAVA_HOME_DIR:-/opt/jdk-21}"
JDK_VERSION="${JDK_VERSION:-21.0.6}"

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
ok()  { echo -e "${GREEN}[OK] $1${NC}"; }
err() { echo -e "${RED}[FAIL] $1${NC}"; exit 1; }

require_root() {
  [ "$(id -u)" = "0" ] || err "请以 root 运行"
}

normalize_version() {
  local raw="${1:-}"
  raw="${raw#v}"
  printf "%s\n" "$raw"
}

latest_release_version() {
  # /releases/latest 不包含 prerelease，改用 releases 列表取最新（含 prerelease）
  local tag=""
  tag="$(curl -fsSL --retry 3 --connect-timeout 10 "https://api.github.com/repos/${REPO_SLUG}/releases?per_page=1" \
    | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v?([^"]+)".*/\1/p' | head -1 || true)"
  [ -n "$tag" ] || err "无法获取最新版本号: https://api.github.com/repos/${REPO_SLUG}/releases?per_page=1"
  printf "%s\n" "$tag"
}

resolve_release_version() {
  local v="${FLVX2_TARGET_VERSION:-}"
  if [ -n "$v" ]; then normalize_version "$v"; else latest_release_version; fi
}

panel_bundle_url() {
  printf "https://github.com/%s/releases/download/v%s/flvx2-panel-v%s.tar.gz" "$REPO_SLUG" "$1" "$1"
}

agent_binary_url() {
  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) err "不支持的架构: $(uname -m)" ;;
  esac
  printf "https://github.com/%s/releases/download/v%s/flvx2-agent-linux-%s" "$REPO_SLUG" "$1" "$arch"
}

# ---------- 依赖 ----------
install_base_deps() {
  local need=""
  command -v curl >/dev/null 2>&1 || need="$need curl"
  command -v tar >/dev/null 2>&1 || need="$need tar"
  command -v openssl >/dev/null 2>&1 || need="$need openssl"
  command -v java >/dev/null 2>&1 || [ -x "$JAVA_HOME_DIR/bin/java" ] || need="$need openjdk21"
  command -v psql >/dev/null 2>&1 || need="$need postgresql"
  if [ "$WITH_NGINX" = "1" ] && ! command -v nginx >/dev/null 2>&1; then need="$need nginx"; fi

  if [ -n "$need" ]; then
    echo "[INFO] 安装系统依赖: $need"
    export DEBIAN_FRONTEND=noninteractive
    # fonts-dejavu-core/fontconfig：TAC 验证码 FontCache 依赖系统字体，缺省会启动崩溃
    apt-get update -qq
    apt-get install -y -qq curl tar openssl postgresql nginx fonts-dejavu-core fontconfig >/dev/null
  fi
}

ensure_jdk21() {
  if [ -x "$JAVA_HOME_DIR/bin/java" ]; then return; fi
  echo "[INFO] 下载 JDK $JDK_VERSION（官方预编译包，无需编译）..."
  local arch
  case "$(uname -m)" in
    x86_64) arch="x64" ;;
    aarch64|arm64) arch="aarch64" ;;
    *) err "不支持的架构: $(uname -m)" ;;
  esac
  curl -fsSL -o /tmp/jdk.tar.gz "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-${JDK_VERSION}%2B7/OpenJDK21U-jdk_${arch}_linux_hotspot_${JDK_VERSION}_7.tar.gz"
  mkdir -p /opt && tar xzf /tmp/jdk.tar.gz -C /tmp
  rm -rf "$JAVA_HOME_DIR"
  mv "/tmp/jdk-${JDK_VERSION}+7" "$JAVA_HOME_DIR"
  rm -f /tmp/jdk.tar.gz
  ok "JDK: $("$JAVA_HOME_DIR/bin/java" -version 2>&1 | head -1)"
}

# ---------- 下载/部署面板 ----------
download_panel_bundle() {
  local version="$1" url
  url="$(panel_bundle_url "$version")"
  echo "[INFO] 下载面板包: $url"
  local tmp
  tmp="$(mktemp -d)"
  curl -fsSL --retry 3 --connect-timeout 10 -o "$tmp/bundle.tar.gz" "$url" || err "下载失败: $url"
  mkdir -p "$APP_DIR"
  tar xzf "$tmp/bundle.tar.gz" -C "$APP_DIR"
  rm -rf "$tmp"
  [ -f "$APP_DIR/admin.jar" ] || err "面板包不完整（缺少 admin.jar）"
  ok "面板包已解压到 $APP_DIR"
}

deploy_frontend() {
  mkdir -p "$WWW_DIR"
  tar xzf "$APP_DIR/dist.tar.gz" -C "$APP_DIR"
  rm -rf "$WWW_DIR"/*
  cp -r "$APP_DIR/dist/"* "$WWW_DIR/"
  ok "前端静态文件已部署到 $WWW_DIR"
}

setup_postgres() {
  systemctl enable --now postgresql >/dev/null 2>&1 || systemctl start postgresql
  for i in $(seq 1 30); do pg_isready -q -h "$DB_HOST" -p "$DB_PORT" && break; sleep 1; done
  echo "CREATE USER \"$DB_USER\" WITH PASSWORD '$DB_PASSWORD';" | su - postgres -c psql 2>/dev/null || true
  echo "ALTER USER \"$DB_USER\" WITH PASSWORD '$DB_PASSWORD';" | su - postgres -c psql 2>/dev/null || true
  echo "CREATE DATABASE \"$DB_NAME\" OWNER \"$DB_USER\";" | su - postgres -c psql 2>/dev/null || true
  ok "PostgreSQL 就绪: $DB_HOST:$DB_PORT/$DB_NAME (用户 $DB_USER)"
}

write_nginx() {
  cat > /etc/nginx/conf.d/flvx2.conf <<NGINX
server {
    listen $PORT;
    server_name _;
    root $WWW_DIR;
    index index.html;
    location ~* \\.(js|css|png|jpg|jpeg|gif|ico|svg)\$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
    location / { try_files \$uri \$uri/ /index.html; }
    location ^~ /api/v1/ {
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_pass http://127.0.0.1:$BACKEND_PORT/api/v1/;
    }
    location /flow/upload {
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_pass http://127.0.0.1:$BACKEND_PORT/flow/upload;
    }
    location /flow/config {
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_pass http://127.0.0.1:$BACKEND_PORT/flow/config;
    }
    location /system-info {
        proxy_pass http://127.0.0.1:$BACKEND_PORT/system-info;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
NGINX
  nginx -t >/dev/null && systemctl reload nginx
  ok "nginx 已配置: http://服务器IP:$PORT"
}

write_service() {
  mkdir -p "$APP_DIR/logs"
  cat > /etc/systemd/system/$SERVICE_NAME.service <<SVC
[Unit]
Description=FLVX2 Panel Backend (Spring Boot + PostgreSQL)
After=network.target postgresql.service
Wants=postgresql.service

[Service]
Type=simple
WorkingDirectory=$APP_DIR
Environment=DB_HOST=$DB_HOST
Environment=DB_PORT=$DB_PORT
Environment=DB_NAME=$DB_NAME
Environment=DB_USER=$DB_USER
Environment=DB_PASSWORD=$DB_PASSWORD
Environment=JWT_SECRET=$JWT_SECRET
Environment=LOG_DIR=$APP_DIR/logs
Environment=JAVA_OPTS=-Xms256m -Xmx512m -Dfile.encoding=UTF-8 -Duser.timezone=Asia/Shanghai
ExecStart=$JAVA_HOME_DIR/bin/java \$JAVA_OPTS -jar $APP_DIR/admin.jar
Restart=on-failure
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SVC
  systemctl daemon-reload
  systemctl enable --now $SERVICE_NAME
}

install_panel() {
  require_root
  local version
  install_base_deps
  ensure_jdk21
  version="$(resolve_release_version)"
  download_panel_bundle "$version"
  deploy_frontend
  setup_postgres
  write_service
  if [ "$WITH_NGINX" = "1" ]; then write_nginx; fi
  sleep 15
  curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:$BACKEND_PORT/flow/test" --max-time 10 | grep -q 200 || err "后端启动失败，查看: journalctl -u $SERVICE_NAME -f"
  echo ""
  echo "=============================================="
  echo " FLVX2_Panel 面板安装完成（免编译 v$version）"
  echo "----------------------------------------------"
  echo " 访问: http://服务器IP:$PORT"
  echo " 账号: admin_user / admin_user（首次登录请修改）"
  echo " 服务: $SERVICE_NAME / postgresql / nginx"
  echo " 数据库: PostgreSQL $DB_HOST:$DB_PORT/$DB_NAME"
  echo "=============================================="
}

# ---------- 节点 ----------
install_agent() {
  require_root
  local version url
  version="$(resolve_release_version)"
  url="$(agent_binary_url "$version")"
  echo "[INFO] 下载节点内核: $url"
  mkdir -p "$AGENT_DIR"
  curl -fsSL --retry 3 --connect-timeout 10 -o "$AGENT_DIR/flux_agent" "$url" || err "下载失败: $url"
  chmod +x "$AGENT_DIR/flux_agent"

  if [ -z "$NODE_PANEL_ADDR" ]; then
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    NODE_PANEL_ADDR="${ip:-127.0.0.1}:$BACKEND_PORT"
  fi
  if [ -z "$NODE_SECRET" ]; then
    err "缺少 NODE_SECRET：请在面板创建节点后，用 NODE_SECRET=<密钥> 重新执行"
  fi
  cat > "$AGENT_DIR/config.json" <<CFG
{
  "addr": "$NODE_PANEL_ADDR",
  "secret": "$NODE_SECRET",
  "http": 1,
  "tls": 0,
  "socks": 1
}
CFG

  cat > /etc/systemd/system/$AGENT_SERVICE.service <<SVC
[Unit]
Description=FLVX2 Agent (go-gost v3.2.6 panel kernel)
After=network.target

[Service]
Type=simple
WorkingDirectory=$AGENT_DIR
ExecStart=$AGENT_DIR/flux_agent
Restart=on-failure
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SVC
  systemctl daemon-reload
  systemctl enable --now $AGENT_SERVICE || true
  ok "节点已启动（v$version），配置: $AGENT_DIR/config.json"
}

# ---------- 升级/卸载 ----------
upgrade_panel() {
  require_root
  local version
  version="$(resolve_release_version)"
  download_panel_bundle "$version"
  deploy_frontend
  systemctl restart $SERVICE_NAME
  sleep 15
  ok "面板已升级到 v$version 并重启"
}

uninstall_panel() {
  require_root
  systemctl stop $SERVICE_NAME $AGENT_SERVICE 2>/dev/null || true
  systemctl disable $SERVICE_NAME $AGENT_SERVICE 2>/dev/null || true
  rm -f /etc/systemd/system/$SERVICE_NAME.service /etc/systemd/system/$AGENT_SERVICE.service
  rm -f /etc/nginx/conf.d/flvx2.conf
  systemctl daemon-reload
  nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
  echo "[INFO] 服务已卸载；目录 $APP_DIR 和 $AGENT_DIR 保留（如需删除请手动 rm -rf）"
}

case "$ACTION" in
  install) install_panel ;;
  install-agent|agent) install_agent ;;
  upgrade|update) upgrade_panel ;;
  uninstall|remove) uninstall_panel ;;
  *)
    echo "用法: $0 install|install-agent|upgrade|uninstall"
    exit 1
    ;;
esac
