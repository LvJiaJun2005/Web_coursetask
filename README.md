# 智慧校园公共设施协同治理平台

本仓库用于建设单校区试点的公共设施报修、工单协同、维修验收、GIS 分析与预测预警平台。

> 当前阶段（2026-12-14）：D0、D1、D2-1 至 D2-4、D3 已进入 `develop`。D4 派单与维修已在功能分支实现，PR [#13](https://github.com/LvJiaJun2005/Web_coursetask/pull/13) 仍为 Draft、尚未合并；其 CI Run [#432](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49108251007) 的 Backend、Frontend、Database Integration 三个 Job 均通过，人工业务验收仍待完成。D5 专业验收与返修在 `feature/d5-acceptance-rework` 上继续开发，PR [#14](https://github.com/LvJiaJun2005/Web_coursetask/pull/14) 仍为 Draft 并堆叠在 D4 之上。Run #503（head `d63352f`）已通过 D5 完整浏览器/API返修流程，V7→V17 存量升级快照排序问题已修正。Run #504（head `7da3e9b`）Backend、Frontend 通过，但 Flyway 初始连接失败；Run #505（head `f265450`）Backend、Frontend 通过，宿主机 PostgreSQL 连接预检、Flyway 初始迁移、认证会话生命周期、D1/D2/D3/D4 测试及 D5 48 项 HTTP/真实浏览器验收返修测试均通过。Run #505 的 V7→V17 存量升级链中 V4→V17 迁移和各版本断言均通过，但随后 D5 V17→V19 升级脚本在版本前置断言处退出；原因是对 Flyway 文本版本字段直接使用 `max(version)`，按字符串排序而非数值排序。现已改为 `max(version::integer)` 并增加明确诊断；修复后的完整 CI 尚待验证，V17→V19 仍未通过验收。自动化 CI 通过不代表人工验收完成；本项目仍处于课程开发阶段，不应直接部署公网。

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

见 [D3 工单关联与管理工程说明](docs/engineering/d3-work-order-linking.md)。V9 新增工单、报告关联、纠正历史、优先级历史和工单事件；支持管理员人工决定关联已有工单或创建独立工单，不自动合并。工单保存设施、区域及分类快照，所有写操作执行角色与区域权限校验。D3 自动化 API、真实浏览器联调和 V8→V9 存量升级 CI 已通过；人工业务验收仍待完成。D4 与 D5 的当前开发状态及验收边界见下文。


## D4 派单与维修

见 [D4 派单与维修工程说明](docs/engineering/d4-dispatch-repair.md)。功能分支已实现普通/强制派单、维修人员接收/拒绝、超时记录、维修资质校验、维修轮次、追加式维修时间轴、安全到场确认、维修证据和维修结果提交；提交后工单进入待验收，不允许 D4 绕过 D5 直接结单。D4 使用 V10–V17 增量迁移。

- PR [#13](https://github.com/LvJiaJun2005/Web_coursetask/pull/13) 仍为 Draft，目标为 `develop`，尚未合并。
- CI [Run #432](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49108251007) 的 Backend、Frontend、Database Integration 均通过（3/3）。
- 真实业务人工验收仍待完成；CI 通过不等于 D4 已完成发布。

## D5 专业验收、返修与特殊终止

见 [D5 专业验收、返修闭环与特殊终止说明](docs/engineering/d5-acceptance-rework.md)。D5 使用 V18–V19 增量迁移，提供追加式验收指派历史、验收结论与检查项、拒绝验收后的返修闭环，以及双业务管理员审批的特殊终止。返修沿用原工单编号并调用 D4 维修流程创建下一维修轮次。

- PR [#14](https://github.com/LvJiaJun2005/Web_coursetask/pull/14) 仍为 Draft，当前堆叠在 D4 分支之上，尚未合并。
- 历史 CI [Run #457](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49120674523) 未通过：Backend 在 `AcceptanceService.java` 第 488 行编译失败，Database Integration 在 D4-3 schema 断言处失败，Frontend 通过。根因是缺少 Java 右括号，以及 V18 重写 D4 工单状态触发函数时重新引入了 PL/pgSQL 变量与列名冲突。
- 已修复历史 Backend 编译错误、V18 中 D4 维修轮次/验收指派变量名回归、验收历史表锁定权限问题，以及 V10 派单触发器不支持 D5 `REWORKING` 状态的问题。CI [Run #507](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49223143354) 已完成 3/3：Backend、Frontend、Database Integration 全部通过。Frontend 的 Lint、TypeScript 类型检查、Build 和 Playwright 浏览器测试通过；Database Integration 通过 D1/D2/D3/D4、D5 48 项 HTTP/真实浏览器验收返修测试，以及 V3→V17、V17→V19 存量升级链。D5 验收拒绝、第二轮返修派单与维修、最终验收、双管理员特殊终止均通过；V17→V19 迁移前后工单、指派、维修轮次、验收决定、事件和通知历史保持不变。Run #506 的重复调用问题已通过将 D4 升级链限定在 V17、由独立 CI step 执行 D5 升级一次修复。PR #14 仍为 Draft，PR #13 尚未合并，人工业务验收仍待完成；不修改 main、不部署。特殊终止历史 API 保留申请时快照并记录审批时状态/版本。CI 按 PR 分组并发，同一 PR 新提交会取消过时运行，避免唯一 Runner 被旧提交占用。
- 特殊终止审批保留申请时的工单快照，并记录决策时的当前状态与版本；过期申请仍可由另一名管理员拒绝，审批通过则必须重新验证当前工单状态。
- D5 自动化与人工验收均未完成前，不得合并 PR #14 或宣称 D5 已完成。每次 PR head 更新都会触发新的 CI；合并前必须以 PR #14 Checks 页最新一次完整结果为准。
