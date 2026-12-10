# 智慧校园公共设施协同治理平台

本仓库用于建设单校区试点的公共设施报修、工单协同、维修验收、GIS 分析与预测预警平台。

> 当前阶段为 D0 工程底座。真实账号、角色授权、设施、报修、工单、维修和验收业务将在后续增量阶段实现；当前状态页不代表这些业务已完成。

## 技术基线

| 层次 | 技术 |
|---|---|
| 后端 | Java 21、Spring Boot 3.5.7、Spring Security、Spring JDBC |
| 前端 | Vue 3、TypeScript、Vite、Element Plus、Axios、Pinia |
| 数据库 | PostgreSQL 17 + PostGIS |
| 数据库迁移 | Flyway；迁移账号与应用运行账号分离 |
| 工程 | Maven、Docker Compose、GitHub Actions |

## 目录结构

- `backend/`：Spring Boot 后端。
- `frontend/`：Vue 3 前端。
- `infra/postgres/`：PostGIS 初始化脚本。
- `scripts/db/`：Flyway 迁移脚本。
- `docs/engineering/`：架构基线和工程验收说明。

## 本地环境要求

- JDK 21
- Maven 3.9+
- Node.js 22.12+（22.x）
- npm 10+
- Docker Desktop / Docker Engine（支持 Compose）

## 本地启动

### 1. 创建本地环境文件

macOS / Linux / Git Bash：

```bash
cp .env.example .env
```

Windows PowerShell：

```powershell
Copy-Item .env.example .env
```

修改 `.env` 中的三个密码，必须使用彼此不同的强随机值：

- `POSTGRES_PASSWORD`：本地数据库超级用户密码。
- `MIGRATOR_PASSWORD`：Flyway 数据库迁移账号密码。
- `DB_PASSWORD`：应用运行账号密码。

不要提交 `.env`。仓库已通过 `.gitignore` 忽略该文件。

### 2. 启动 PostgreSQL + PostGIS

```bash
docker compose up -d db
docker compose ps
```

首次创建数据卷时，初始化脚本会创建 `app_migrator`、`app_runtime`、`app` schema 和 PostGIS 扩展。初始化脚本只在数据卷首次初始化时运行；修改 `.env` 不会自动修改已有数据卷中的数据库密码。

### 3. 执行数据库迁移

Git Bash / macOS / Linux：

```bash
bash scripts/db/migrate.sh
```

Windows PowerShell：

```powershell
.\scripts\db\migrate.ps1
```

### 4. 启动后端

在仓库根目录执行：

```bash
mvn -pl backend spring-boot:run
```

后端默认地址：`http://localhost:8080`。

### 5. 启动前端

新开一个终端：

```bash
cd frontend
npm install
npm run dev
```

前端默认地址：`http://localhost:5173`。Vite 将 `/api` 请求代理到本机 Spring Boot 服务。

## D0 验收入口

- `GET /api/health`：检查应用、数据库连接、PostGIS 版本和当前 schema。
- `GET /api/auth/csrf`：初始化 CSRF Token Cookie，供 SPA 后续写请求携带 `X-XSRF-TOKEN` 请求头。
- 未认证访问其他受保护请求应返回 HTTP 401。
- 前端状态页可手动调用后端健康检查。

## 数据库账号边界

| 账号 | 用途 | 权限边界 |
|---|---|---|
| `postgres` | 本地容器初始化 | 数据库初始化超级用户，不用于应用连接 |
| `app_migrator` | Flyway 迁移 | 拥有 `app` schema 的结构变更权限 |
| `app_runtime` | Spring Boot 运行 | 仅获得业务表 DML 和序列使用权限，不授予 DDL |

## 当前阶段明确边界

D0 不包含真实登录、用户表、角色表、固定管理员账号或业务工单接口。Session 空闲超时默认 30 分钟；登录后的会话轮换、绝对有效期、账号禁用时的会话撤销，以及完整认证与授权逻辑在 D1 实现。

## Git 分支约定

- `main`：稳定版本。
- `develop`：集成分支。
- `feature/*`：功能开发分支。
- `fix/*`：缺陷修复分支。

功能通过 PR 合并。数据库迁移、API、角色权限和区域范围变更必须在 PR 中说明。

更多工程规则见 `CONTRIBUTING.md`、`SECURITY.md` 和 `docs/engineering/`。
