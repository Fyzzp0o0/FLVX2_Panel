# FLVX2_Panel

哆啦A梦转发面板（flux-panel **2.0.7-beta**）二开版 —— **纯 systemd 部署（无 Docker）**、
**PostgreSQL** 存储、**go-gost v3.2.6 定制内核** 的流量转发管理面板。

> 上游项目：[bqlpfy/flux-panel](https://github.com/bqlpfy/flux-panel) · [go-gost/gost](https://github.com/go-gost/gost) v3.2.6

---

## ✨ 特性

- **TCP / UDP 端口转发** 与 **隧道转发**（多节点链式转发）
- 多用户 / 多节点管理，**用户级流量配额**（总量、到期、状态）
- **限速**：按用户隧道绑定限速规则，节点端实时生效
- **流量统计**：节点内核统计 → 加密上报 → PostgreSQL 入库（转发/用户/隧道三级累计）
- 单向 / 双向计费（`tunnel.flow`），流量倍率（`traffic_ratio`）
- 实时监控：节点 WebSocket 连接 + 配置热下发（`AddService` / `UpdateService` / `DeleteService` / `AddLimiters` 等）
- **systemd 全托管**：`flux-backend`（面板）、`flux-agent`（节点内核）、`postgresql`、`nginx`

## 🏗 架构

```
┌─────────────────────────────┐        WebSocket / HTTP        ┌──────────────────────────┐
│  面板 (Spring Boot :6365)   │ ◄────────────────────────────► │ 节点 flux_agent (gost)   │
│  ├ PostgreSQL  (:5432)      │   配置下发 / 流量上报 / 实时监控 │  ├ go-gost v3.2.6 内核   │
│  ├ 前端 (nginx :6366)       │                                │  └ 监听转发端口          │
│  └ systemd 管理             │                                └ systemd 管理             │
└─────────────────────────────┘                                └──────────────────────────┘
```

## ⚡ 免编译一键安装（推荐）

> 无需本地编译：直接下载 GitHub Releases 预编译产物（admin.jar + 前端 dist + 节点内核二进制）。

```bash
# 安装面板（自动装 JDK21 + PostgreSQL + nginx + systemd 服务）
curl -fsSL https://raw.githubusercontent.com/Fyzzp0o0/FLVX2_Panel/main/scripts/install-flvx2.sh | bash -s -- install

# 安装节点内核（面板创建节点后，用节点密钥执行）
NODE_SECRET=<面板中创建的节点密钥> NODE_PANEL_ADDR=<面板IP>:6365 \
  curl -fsSL https://raw.githubusercontent.com/Fyzzp0o0/FLVX2_Panel/main/scripts/install-flvx2.sh | bash -s -- install-agent

# 升级面板 / 卸载
curl -fsSL .../scripts/install-flvx2.sh | bash -s -- upgrade
curl -fsSL .../scripts/install-flvx2.sh | bash -s -- uninstall
```

| 环境变量 | 默认 | 说明 |
|------|------|------|
| `PORT` | `6366` | 面板 Web 端口 |
| `WITH_NGINX` | `1` | 是否代装并配置 nginx |
| `DB_NAME/DB_USER/DB_PASSWORD` | `flvx2` / `flvx2` / 随机 | PostgreSQL 配置 |
| `NODE_SECRET` | 空 | 节点密钥（install-agent 必填） |
| `FLVX2_TARGET_VERSION` | latest release | 指定安装版本 |

预编译产物发布在 [GitHub Releases](https://github.com/Fyzzp0o0/FLVX2_Panel/releases)：
`flvx2-panel-v<版本>.tar.gz`（面板包）、`flvx2-agent-linux-amd64/arm64`（节点内核）。

## 🚀 快速部署（Debian 12 / Ubuntu 22.04+）

### 一键安装（面板 + 节点内核）

```bash
curl -L https://raw.githubusercontent.com/Fyzzp0o0/FLVX2_Panel/main/install_panel_systemd.sh -o install_panel_systemd.sh
chmod +x install_panel_systemd.sh
WITH_NGINX=1 ./install_panel_systemd.sh
```

脚本自动完成：安装 JDK21 / Node20 / Maven / PostgreSQL → 构建后端与前端 →
初始化数据库（建库建用户，自动执行 schema/data）→ 部署 `flux-backend` →
构建并部署节点内核 `flux_agent`（go-gost v3.2.6 定制版，服务 `flux-agent`）。

### 常用参数

| 参数 | 默认值 | 说明 |
|------|--------|------|
| `WITH_NGINX` | `0` | 设为 `1` 代装并配置 nginx（反代 127.0.0.1:6365） |
| `WITH_NODE` | `1` | 是否安装节点内核 flux_agent（`0` 仅装面板） |
| `NODE_PANEL_ADDR` | 本机 IP:6365 | 节点连接的面板地址 |
| `NODE_SECRET` | 空 | 节点密钥（面板创建节点后填入） |
| `DB_NAME` / `DB_USER` / `DB_PASSWORD` | flux_panel / fluxuser / 随机 | PostgreSQL 配置 |
| `JWT_SECRET` | 随机 | JWT 密钥 |

仅装面板示例：

```bash
WITH_NODE=0 WITH_NGINX=1 ./install_panel_systemd.sh
```

### 节点单独部署（已有面板时）

```bash
git clone https://github.com/Fyzzp0o0/FLVX2_Panel /opt/flux-panel
cd /opt/flux-panel/go-gost
# 需 Go 1.24+：
CGO_ENABLED=0 go build -ldflags="-s -w" -o /opt/flux-agent/flux_agent ./cmd/gost
```

面板中创建节点获取 `secret`，写入 `/opt/flux-agent/config.json`：

```json
{
  "addr": "面板IP:6365",
  "secret": "面板中创建的节点密钥",
  "http": 1,
  "tls": 0,
  "socks": 1
}
```

创建 systemd 服务 `flux-agent`（WorkingDirectory=`/opt/flux-agent`，无参启动
`/opt/flux-agent/flux_agent`），节点自动连接面板并接收配置下发。

### 手动部署

```bash
# 后端（JDK 21 + Maven）
cd springboot-backend && mvn clean package -DskipTests

# 前端（Node 20）
cd vite-frontend && npm install --legacy-peer-deps && npm run build

# PostgreSQL 初始化（后端启动自动执行 schema.sql/data.sql）
#   CREATE USER fluxuser WITH PASSWORD '<密码>';
#   CREATE DATABASE flux_panel OWNER fluxuser;

# 运行
java -jar springboot-backend/target/admin.jar
# 环境变量: DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD JWT_SECRET LOG_DIR
```

### 默认管理员

- 账号：`admin_user`
- 密码：`admin_user`（首次登录后请立即修改）

## 🗄 数据库（PostgreSQL）

- 驱动 `org.postgresql.Driver`，JDBC：`jdbc:postgresql://${DB_HOST}:${DB_PORT}/${DB_NAME}`
- 表结构在 `springboot-backend/src/main/resources/schema.sql`，初始数据 `data.sql`
- 核心表：`user` / `node` / `tunnel` / `forward` / `forward_port` / `user_tunnel` /
  `speed_limit` / `chain_tunnel` / `statistics_flow` / `vite_config`

## 📁 目录结构

```
├── install_panel_systemd.sh      # systemd 一键安装脚本（面板 + 节点内核）
├── springboot-backend/           # 面板后端（Spring Boot + PostgreSQL）
├── vite-frontend/                # 面板前端（Vite + React）
├── go-gost/                      # 节点内核（go-gost v3.2.6 定制版）
│   ├── cmd/gost/                 # 入口（main/program/register/version）
│   ├── panel/                    # 面板扩展包（WebSocket/流量统计/热重载）
│   └── x/                        # fork 的 go-gost/x v0.8.1（含本地适配）
└── doc/                          # 文档资源
```

## 🔧 二开改动（相对上游 flux-panel 2.0.7-beta）

| 模块 | 改动 |
|------|------|
| 数据库 | SQLite → **PostgreSQL**（pom / application.yml / schema.sql / 类型适配） |
| 转发内核 | v0.x → **go-gost v3.2.6 定制版**：panel 扩展包（WebSocket 实时监控、流量统计 observer、配置热重载 `config.OnUpdate` 修复、loader 保留代码注册 observer） |
| 部署 | Docker 全部移除 → **systemd**（flux-backend / flux-agent 服务） |
| 安装脚本 | 新增 `install_panel_systemd.sh`：JDK21/Node20/PG 自动部署、节点内核构建 |
| 前端 | nginx 反代 `backend:6365` → `127.0.0.1:6365`；移除移动端（android-app / ios-app / flux.ipa）；移除页面底部版本标签与跳转链接 |
| 修复 | `chain_type` 列 PG 类型（6 处）；流量上报 ID 参数 String → Long；安装脚本 Go 路径冲突 |

## ⚠️ 免责声明

本项目仅供个人学习与研究使用，基于开源项目进行二次开发。

使用本项目所带来的任何风险均由使用者自行承担，包括但不限于：

- 配置不当或使用错误导致的服务异常或不可用；
- 使用本项目引发的网络攻击、封禁、滥用等行为；
- 服务器因使用本项目被入侵、渗透、滥用导致的数据泄露、资源消耗或损失；
- 因违反当地法律法规所产生的任何法律责任。

本项目为开源的流量转发工具，仅限合法、合规用途。使用者必须确保其使用行为
符合所在国家或地区的法律法规。**禁止将本项目用于任何违法或未经授权的行为。**

**作者不对因使用本项目导致的任何法律责任、经济损失或其他后果承担责任。**

如不同意上述条款，请立即停止使用本项目。
