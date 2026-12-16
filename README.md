# 智慧校园公共设施协同治理平台

本仓库用于建设单校区试点的公共设施报修、工单协同、维修验收、GIS 分析与预测预警平台。

> 当前阶段（2026-12-16）：D0、D1、D2-1 至 D2-4、D3 已进入 `develop`。D4 派单与维修位于 PR [#13](https://github.com/LvJiaJun2005/Web_coursetask/pull/13)，保持 Draft、目标分支为 `develop`、尚未合并。被最新完整 CI Run [#719](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49588478994) 验证的 D4 代码提交，其 Backend、Frontend、Database Integration 3/3 全部通过；D4-2 40 项、D4-3 49 项 HTTP 检查及真实浏览器流程通过，V3→V17 存量升级链通过。D4 真实业务人工验收和 PR 代码审查仍待完成；不合并、不部署公网、不修改 `main`/`develop`。后续阶段按 D4 → D5 → D6 → D7 顺序集成。

## 技术基线

| 层次 | 技术 |
|---|---|
| 后端 | Java 21、Spring Boot 3.5.7、Spring Security、Spring JDBC |
| 前端 | Vue 3、TypeScript、Vite、Vue Router、Pinia、同源 Fetch |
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

修改 `.env` 中三个不同的强随机数据库密码：

- `POSTGRES_PASSWORD`：本地数据库超级用户密码。
- `MIGRATOR_PASSWORD`：Flyway 数据库迁移账号密码。
- `DB_PASSWORD`：应用运行账号密码。

不要提交 `.env`。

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

### 4. 首次创建业务管理员（仅空用户表）

D1-1 不创建固定默认账号。首次运行前，在本地 `.env` 中设置：

```dotenv
BOOTSTRAP_ADMIN_ENABLED=true
BOOTSTRAP_ADMIN_USERNAME=campus-admin
BOOTSTRAP_ADMIN_PASSWORD=替换为至少12位强随机密码
BOOTSTRAP_ADMIN_DISPLAY_NAME=校园业务管理员
```

首次启动后，系统仅在 `app.users` 为空时创建一个 `BUSINESS_ADMIN` 账号，密码使用 BCrypt 哈希。初始化成功后，立即将 `BOOTSTRAP_ADMIN_ENABLED=false`，并删除 `BOOTSTRAP_ADMIN_PASSWORD` 环境变量。若用户表非空但仍开启引导，应用会拒绝启动，避免误用引导配置。

### 5. 启动后端

在仓库根目录执行：

```bash
mvn -pl backend spring-boot:run
```

后端默认地址：`http://localhost:8080`。

### 6. 启动前端

新开一个终端：

```bash
cd frontend
npm install
npm run dev
```

前端默认地址：`http://localhost:5173`。Vite 将 `/api` 请求代理到本机 Spring Boot 服务。

## D0 / D1-1 API 验收入口

- `GET /api/health`：检查应用、数据库连接、PostGIS 版本和当前 schema。
- `GET /api/auth/csrf`：初始化 CSRF Token Cookie。
- `POST /api/auth/login`：账号密码登录，必须携带 CSRF 请求头。
- `GET /api/auth/session`：读取最小会话信息，不返回 Session ID。
- `POST /api/auth/logout`：撤销当前服务端会话，必须携带 CSRF 请求头。
- 未认证访问其他受保护 API 应返回 HTTP 401。

## 数据库账号边界

| 账号 | 用途 | 权限边界 |
|---|---|---|
| `postgres` | 本地容器初始化 | 数据库初始化超级用户，不用于应用连接 |
| `app_migrator` | Flyway 迁移 | 拥有 `app` schema 的结构变更权限 |
| `app_runtime` | Spring Boot 运行 | 仅获得业务表 DML 和序列使用权限；审计表禁止 UPDATE / DELETE |

## 当前阶段边界

D1-1 至 D1-3 已提供四角色认证、服务端 Session、CSRF、区域授权与用户管理 API；D1-4 对接真实前端登录、会话恢复、角色导航及管理界面。D1-5 对当前账号、授权记录及会话实施具体动作与区域联合鉴权、来源链、字段投影。完整安全验收及未落地业务对象的授权仍待各模块实施，详见 [D1-5 工程说明](docs/engineering/d1-object-field-authorization.md)。

## Git 分支约定

- `main`：稳定版本。
- `develop`：集成分支。
- `feature/*`：功能开发分支。
- `fix/*`：缺陷修复分支。

功能通过 PR 合并。数据库迁移、API、角色权限和区域范围变更必须在 PR 中说明。

更多工程规则见 `CONTRIBUTING.md`、`SECURITY.md` 和 `docs/engineering/`。

## D1-4 前端验收

前端通过同源 `/api` 代理访问真实后端，不保存客户端身份令牌。运行 `cd frontend && npm install`、`npx playwright install chromium`、`npm test`、`npm run lint`、`npm run typecheck`、`npm run build`。真实前后端浏览器联调由 CI 在临时数据库执行。区域及权限代码暂按明确 ID/代码输入，详见 [D1-4 工程说明](docs/engineering/d1-frontend-auth.md)。

## D2-1 目录与设施

见 [工程设计与验收说明](docs/engineering/d2-facility-catalog.md)。V5 新增目录及档案历史；运行前执行既有 Flyway 迁移。管理员需按授权区域和具体操作权限管理，四角色可浏览公开在用设施。未公开设施及未核实坐标不向普通角色披露。

## D2-2 设施档案批量导入

见 [D2-2 工程设计与验收说明](docs/engineering/d2-facility-import.md)。管理员进入 `/admin/facilities/imports` 下载模板、上传暂存、逐行预校验及确认整批导入；V6 新增独立权限和导入批次历史。编号和设施历史复用 D2-1。

## D2-3 故障分类与报告

见 [D2-3 工程设计与验收说明](docs/engineering/d2-fault-reports.md)。提供全局/区域故障分类版本映射、普通用户上报、本人报告和补充、管理员设施核实/审核/驳回；V7 为增量迁移。

## D2-4 故障报告附件

见 [D2-4 附件安全设计与验收说明](docs/engineering/d2-fault-report-attachments.md)。仅允许 JPEG/PNG 图片，服务端进行签名校验、解码和重新编码，文件存储于私有目录；下载时重新校验父报告权限。V8 为增量迁移。当前未接入专业恶意软件扫描引擎，不应将图片重新编码等同于杀毒。


## D3 重复故障关联与工单管理

见 [D3 工单关联与管理工程说明](docs/engineering/d3-work-order-linking.md)。V9 新增工单、报告关联、纠正历史、优先级历史和工单事件；支持管理员人工决定关联已有工单或创建独立工单，不自动合并。工单保存设施、区域及分类快照，所有写操作执行角色与区域权限校验。D3 自动化 API、真实浏览器联调和 V8→V9 存量升级 CI 已通过；人工业务验收仍待完成。D4 派单与维修已在 PR #13 的功能分支实现并完成 Run #719 自动化复核；D5 验收与返修由后续 PR #14 继续开发。

## 2026-12-16 D4 CI 队列治理

- D4 工作流此前未配置 concurrency，而 D5–D7 已按 PR 编号隔离同一 PR 的运行并取消过时运行。现为 D4 增加相同的 concurrency group：同一 PR 只保留最新运行，不同 PR 仍可排队；避免重复提交在唯一自托管 Runner 上堆积。此项只调整 CI 调度，不跳过任何 Job 或测试。
- Run #719 已对包含队列治理的代码提交完成 Backend、Frontend、Database Integration 3/3 验证。当前文档同步为 docs-only 变更，新提交仍需由 GitHub Actions 重新执行完整 CI。


## D4 派单与维修（PR #13）

- PR #13 保持 Draft，目标分支为 `develop`，尚未合并。
- 最新已完成的完整代码 CI 为 Run #719：Backend、Frontend、Database Integration 3/3 成功。
- D4-1 验证普通/强制派单、拒绝、幂等、重新指派、超时、数据库归属约束及真实浏览器流程；D4-2 通过 40 项 HTTP 检查，覆盖资质提交/审核、区域隔离、派单资格控制和规则快照；D4-3 通过 49 项 HTTP 检查及真实浏览器维修流程，覆盖到场照片、安全检查、维修时间轴、用途绑定附件和结果提交。
- V3→V17 存量升级链已在 Database Integration 中执行通过。
- 真实业务人工验收与 PR 代码审查仍未完成。CI 通过不代表人工验收完成；不得提前标记 Ready 或合并。
- 本次 README/架构/工程说明同步不改变业务代码；新提交仍需重新取得完整 CI 结果。

## 2026-12-16 派单幂等与返修回归补强

- 本次修改前的 [Run #720](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49609942051) 三个 Job 全部通过，数据库任务日志确认实际业务 HTTP、浏览器流程及迁移测试已执行。
- 强制派单的请求摘要不再包含服务端动态生成的默认截止时间；新建与幂等回放分别校验，过期后的同键合法回放不会重复指派。补充默认截止时间、冲突请求以及显式截止时间过期后的回放测试。
- 历史 CI 通过仅适用于旧提交，本次新增回归测试须等待当前提交 CI；人工验收与最终审查继续待完成，不提前合并。
