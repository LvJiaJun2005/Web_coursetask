# 智慧校园公共设施协同治理平台

本仓库用于建设单校区试点的公共设施报修、工单协同、维修验收、GIS 分析与预测预警平台。

## 当前开发阶段

- **D0 工程底座：** 已合并到 develop，GitHub Actions 已通过后端、前端和 PostGIS 集成验收。
- **D1 账号与权限：** 正在 feature/d1-auth-permission 开发，包含真实登录、单角色账号、业务管理员区域授权链、对象/字段权限策略。
- 后续设施、故障报告、工单、维修、验收和 GIS 业务按增量计划交付。

## 业务角色

本期严格使用四类角色，一个账号只绑定一种角色，角色变更采用替换而非叠加：

| roleCode | 角色 |
|---|---|
| CAMPUS_USER | 师生用户 |
| BUSINESS_ADMIN | 业务管理员 |
| TECHNICIAN | 维修人员 |
| ACCEPTOR | 验收人员 |

本期不设置独立的核心系统管理员业务角色。业务管理员的有效区域由服务端授权链计算，客户端不能提交或覆盖 regionScope。

## 技术基线

| 层次 | 技术 |
|---|---|
| 后端 | Java 21、Spring Boot 3.5.7、Spring Security、Spring JDBC |
| 前端 | Vue 3、TypeScript、Vite、Element Plus、Axios、Pinia |
| 数据库 | PostgreSQL 17 + PostGIS |
| 数据库迁移 | Flyway；迁移账号与应用运行账号分离 |
| 工程 | Maven、Docker Compose、GitHub Actions |

## 目录结构

- `backend/`：Spring Boot 模块化单体后端。
- `frontend/`：Vue 3 前端。
- `infra/postgres/`：PostGIS 初始化脚本。
- `scripts/db/`：Flyway 迁移脚本。
- `docs/engineering/`：架构基线、D0 验收和 D1 权限设计。

## 本地环境要求

- JDK 21
- Maven 3.9+
- Node.js 22.12+（22.x）
- npm 10+
- Docker Desktop / Docker Engine（支持 Compose）

## 本地启动

### 1. 创建环境文件

macOS / Linux / Git Bash：

```bash
cp .env.example .env
```

Windows PowerShell：

```powershell
Copy-Item .env.example .env
```

设置三个不同的强随机数据库密码：

- `POSTGRES_PASSWORD`：本地数据库初始化账号。
- `MIGRATOR_PASSWORD`：Flyway 迁移账号。
- `DB_PASSWORD`：应用运行账号。

建议使用十六进制随机密码，避免 shell 环境文件解析特殊字符时出现问题。不要提交 `.env`。

### 2. 配置首个业务管理员

默认不自动创建账号。需要本地演示登录时，在 `.env` 中配置：

```dotenv
BOOTSTRAP_ADMIN_ENABLED=true
BOOTSTRAP_ADMIN_USERNAME=你的管理员账号
BOOTSTRAP_ADMIN_PASSWORD=至少12位的强密码
BOOTSTRAP_ADMIN_DISPLAY_NAME=业务管理员
```

首次启动时，如果该账号不存在，系统会创建一个 BUSINESS_ADMIN 账号，并授予全校根区域初始授权。账号已存在时不会重置密码。首次创建成功后，建议将 `BOOTSTRAP_ADMIN_ENABLED` 改回 `false`。仓库不包含任何固定默认密码。

### 3. 启动 PostGIS 并执行迁移

```bash
docker compose up -d db
```

Git Bash / macOS / Linux：

```bash
bash scripts/db/migrate.sh
```

Windows PowerShell：

```powershell
.\scripts\db\migrate.ps1
```

首次创建数据卷时，初始化脚本会创建 `app_migrator`、`app_runtime`、`app` schema 和 PostGIS 扩展。初始化脚本只在数据卷首次初始化时运行；修改 `.env` 不会自动修改已有数据卷中的数据库密码。

### 4. 启动后端

在仓库根目录执行：

```bash
mvn -pl backend spring-boot:run
```

后端默认地址：`http://localhost:8080`。

### 5. 启动前端

```bash
cd frontend
npm install
npm run dev
```

前端默认地址：`http://localhost:5173`。Vite 将 `/api` 请求代理到本机 Spring Boot 服务。

## D1 认证与安全行为

- 登录前先请求 `GET /api/auth/csrf`，写请求携带 `X-XSRF-TOKEN`。
- `POST /api/auth/login` 使用 BCrypt 校验密码；登录成功后轮换 Session ID。
- `GET /api/auth/session` 返回当前会话和角色，不返回 Session ID。
- `POST /api/auth/logout` 注销服务端 Session。
- Session 空闲超时默认 30 分钟，绝对有效期默认 8 小时。
- 账号停用、角色变更和区域授权撤销会递增 session_version，旧会话在下一次请求时失效。
- 登录失败按账号和直连客户端 IP 限流，默认 5 次 / 15 分钟；当前为单实例内存限流。
- 401 表示未认证，403 表示权限不足；登录失败提示不区分账号是否存在。
- 附件下载必须先校验父业务对象权限；存储键不返回给客户端。
- 密码重置的邮件/短信交付渠道尚未配置，相关流程不在当前 D1 可用范围内。

## D1 API

| 方法 | 路径 | 用途 |
|---|---|---|
| GET | `/api/auth/csrf` | 初始化 CSRF Cookie |
| POST | `/api/auth/login` | 登录 |
| GET | `/api/auth/session` | 查询当前会话 |
| POST | `/api/auth/logout` | 退出登录 |
| GET / POST | `/api/users` | 查询 / 创建账号 |
| PATCH | `/api/users/{id}` | 更新资料或受控替换角色 |
| POST | `/api/users/{id}/status-changes` | 启停账号 |
| GET / POST | `/api/admin/region-grants` | 查询 / 创建区域授权 |
| POST | `/api/admin/region-grants/{id}/revocations` | 撤销区域授权 |

## 数据库账号边界

| 账号 | 用途 | 权限边界 |
|---|---|---|
| `postgres` | 本地容器初始化 | 不用于应用连接 |
| `app_migrator` | Flyway 迁移 | 负责 DDL |
| `app_runtime` | Spring Boot 运行 | 无 DDL；角色字典只读；审计日志和角色历史不可修改或删除 |

## Git 分支约定

- `main`：稳定版本。
- `develop`：集成分支。
- `feature/*`：功能开发分支。
- `fix/*`：缺陷修复分支。

功能通过 PR 合并。数据库迁移、API、角色权限和区域范围变更必须在 PR 中说明。

更多规则见 `CONTRIBUTING.md`、`SECURITY.md` 和 `docs/engineering/`。
