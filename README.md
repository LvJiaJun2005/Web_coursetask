# 智慧校园公共设施协同治理平台

本仓库用于建设单校区试点的公共设施报修、工单协同、维修验收、GIS 分析与预测预警平台。

> 当前阶段（2026-12-15）：D0、D1、D2-1 至 D2-4、D3 已进入 develop。D4 派单与维修位于 Draft PR #13（Run #432 3/3 通过）；D5 专业验收与返修位于 Draft PR #14（Run #509 3/3 通过）；D6 GIS 位于 Draft PR #15（Run #552 3/3 通过）。D4→D5→D6→D7 仍按依赖顺序集成，PR #13–#16 均保持 Draft。D7 Draft PR #16 最新功能验证 Run #620（提交 `593805f8`）Backend、Frontend、Database Integration 3/3 通过：Backend 57 项测试、Frontend 13 项 Playwright 测试，D7 规则 API 16 项、预测批次 API 29 项、预警集成 87 项 HTTP 检查，V3→V22 存量升级和调度恢复全部通过。前端完成路由懒加载、移除未使用的 Element Plus 全量运行时并拆分 Vue/Leaflet/ECharts，最大 JS 分块 482.98 KB；ESLint 仍有 3,534 条警告、0 错误，作为非阻断清理项保留。P01–P25 自动化证据已逐项映射；脱敏真实数据抽样、业务管理员浏览器人工验收、并发/权限边界专项复核和最终代码审查仍待完成。当前不合并、不部署公网、不修改 `main`。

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

- PR [#14](https://github.com/LvJiaJun2005/Web_coursetask/pull/14) 仍为 Draft，当前目标分支为 `develop`，开发基线包含 D4，尚未合并。
- 历史问题 Run #457–#506 已逐项修复；完整验证以当前 head 对应的 Run #508 为准。
- CI [Run #507](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49223143354)、[Run #508](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49224709799) 与最新 [Run #509](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49236569349) 均完成 3/3：Backend 24 项测试通过；Frontend Lint、TypeScript、Build、Playwright 通过；Database Integration 通过 D1–D4 回归、D5 48 项 HTTP/真实浏览器验收返修测试，以及 V3→V17、V17→V19 存量升级链。V17→V19 迁移前后工单、指派、维修轮次、验收决定、事件和通知历史保持一致。
- D5 自动化验收已通过；仍待 D4/D5 真实业务人工验收和 PR 代码审查。PR #13 必须先于 PR #14 合并；PR #14 当前已经以 `develop` 为目标，D4 合并后需确认差异仅剩 D5 增量并再次核验完整 CI。当前不合并、不部署、不修改 `main`。
- 特殊终止审批保留申请时工单快照，并记录决策时的当前状态与版本；过期申请仍可由另一名管理员拒绝，审批通过则必须重新验证当前工单状态。CI 按 PR 分组并发，同一 PR 新提交会取消过时运行。


## D6 GIS 空间地图与区域热力分析

见 [D6 GIS 空间地图与区域热力分析说明](docs/engineering/d6-gis-spatial-analysis.md)。D6 新增 V20 空间快照、坐标质量台账和 GIS_READ 权限；提供按角色裁剪的 GeoJSON 地图（规范入口 `/api/gis/map-data`，兼容 `/api/gis/map`）、区域热力、`/api/gis/regions/{id}/statistics` 区域统计、PostGIS 附近设施搜索及数据质量查询。前端使用 Leaflet 1.9.4 渲染本地 GeoJSON 矢量图层，并使用 ECharts 5.6.0 展示趋势与分类图表；不请求第三方地图瓦片。地图和热力图共享区域 ID、设施/故障分类、工单状态及日期范围筛选；没有已发布边界或核验坐标时显示空状态。 业务管理员各图层按对应权限独立裁剪：边界使用 GIS_READ + REGION_READ，设施/质量使用 GIS_READ + FACILITY_READ，工单使用 GIS_READ + WORK_ORDER_READ_SCOPED。

- PR [#15](https://github.com/LvJiaJun2005/Web_coursetask/pull/15) 为 D6 Draft PR，基于 D5 最新提交，依赖 D4 PR #13 与 D5 PR #14 的既有业务基线；当前仍未合并。
- D6 初始 CI [Run #510](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49284694009) 暴露 GIS Service Java 文本块语法错误，后续已修复。
- [Run #541](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49358860828)：Backend、Frontend 通过；D3/D4/D5 回归和 V3→V20 存量升级链继续执行。D6 测试在调用区域统计后未重新请求地图数据，误将上一响应用于 GeoJSON 断言；该运行在 D6 阶段提前失败，未执行 V19→V20 升级。已在同一测试脚本中恢复地图响应，并补充维修人员工单空间元数据脱敏断言。
- [Run #542](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49359860869)：Backend、Frontend、Database Integration 3/3 全部通过。Frontend Lint、TypeScript、Build、Playwright 全部通过；D3/D4/D5 回归通过；D6 GIS 40 项 HTTP 检查通过；V3→V20 完整存量升级链通过，特别验证 V19→V20 的工单空间快照回填、既有工单/设施/维修/验收/事件/通知/位置历史不变、不可变触发器和 GIS 质量台账运行账号只读权限。
- Run #544 文档复核同样 3/3 通过，但发生在 Leaflet/ECharts 前端重构之前。Run #545 因真实后端浏览器登录停留在 `/login` 被取消，不计为成功验收。Run #546 针对 Leaflet/ECharts 重构排队中；本次区域 ID 筛选及回归测试提交必须重新取得完整 CI 结果，不能沿用此前通过记录。
- [Run #514](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49301783984) 的 Backend Verify 通过；Database Integration 发现 V20 快照保护触发器对 geometry 使用等值比较，导致既有 D4 优先级更新返回 500。已改为比较 EWKB。该运行的 Frontend Job 在下载 setup-node action 时因本机 runner 代理访问 codeload 超时，未进入前端构建。
- [Run #516](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49307110364) 的 Backend 和 Frontend 均通过；D4-1、D4-2、D4-3 与 D5 集成测试通过。D6 集成测试发现它引用了 D2 已被重命名并替换的旧设施名称，导致 fixture 查询为空。现已改为引用有效替换设施，并进一步独立抑制公开热力图的事件数、受影响设施数和未完成工单数，避免次级指标泄露小样本数据；下一轮 CI 待验证。
- [Run #517](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49309091338) 的 Backend 与 Frontend 通过；D4、D5 集成测试仍全部通过。D6 测试执行到公开热力图汇总断言时失败，原因是测试脚本访问了 `.summary`，而接口响应结构实际为 `.data.summary`。已修正公众与管理员两处汇总断言的 JSON 路径。
- [Run #521](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49312660501)：D6 GIS 集成测试通过（28 项 HTTP 检查）；D4/D5 回归通过，V3→V19 存量升级链通过。V19→V20 测试准备阶段未找到带坐标的历史位置样本，尚未执行迁移。隔离升级测试随后改为预置合成 WGS84 未核验坐标。
- [Run #522](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49314781665)：Backend、Frontend、D6 GIS 28 项 HTTP 检查及 V3→V19 存量升级链通过；V19→V20 实际迁移发现 V9 的既有工单审计更新保护阻止空间快照回填。V20 现仅在回填期间临时禁用该单一触发器，并在同一迁移事务内立即恢复；升级测试增加触发器恢复状态断言。
- Run #524：Frontend 的 lint、type-check、build 和 Playwright UI 测试通过；Database Integration 未启动 PostGIS，因固定宿主机端口 55432 已被占用，尚未执行数据库测试。随后先改为 run-ID 端口分配并区分 Frontend/Database Integration 端口段；Run #529 又发现计算出的端口仍可能被遗留进程占用，现改为按 Job 分段并动态探测空闲 TCP 端口。
- [Run #526](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49319707048)：按 run ID 隔离端口后，Frontend 与 Backend 均通过；Database Integration 在 D3 工单管理浏览器测试登录阶段失败，Playwright 的账号 label 定位超时，D6 尚未执行。现将 D3 登录测试改用 autocomplete 稳定选择器；若已有管理员会话导致重定向到 /admin，则明确记录并复用，否则输出当前 URL 与页面文本供诊断。
- [Run #527](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49324303761)：Backend、Frontend、D3 浏览器登录、D4/D5 回归及 V3→V19 存量升级链通过；V19→V20 迁移成功执行，但原不可变快照探针未命中历史工单，因为测试位置记录时间晚于工单创建时间。后续将质量问题回填探针与快照探针分离：前者验证最新位置问题入账，后者为既有工单设施预置在工单创建时有效的未核验位置，并先断言对应快照确实回填。
- [Run #529](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49327319732)：数据库集成在 D3 浏览器测试启动时遇到本轮 Playwright 端口 49732 已被占用，未到达 D6 和 V19→V20；Frontend/Backend Job 结果待本轮结束。CI 现改为动态探测空闲端口，后续需重新验证。
- [Run #530](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49328854452)：Backend、Frontend、Database Integration 3/3 全部通过。D3 54 项 HTTP 检查及真实浏览器工单流程通过；D4-1 派单集成通过，D4-2 40 项、D4-3 49 项 HTTP 检查通过；D5 48 项 HTTP 检查通过；D6 GIS 28 项 HTTP 检查通过。V3→V20 全部存量升级链通过，V19→V20 验证空间快照历史回填、不可变触发器、旧业务历史不变及运行账号只读权限。CI 端口改为按 Job 分段动态探测空闲端口，解决 49732 被占用问题。
- Run #531：仅 README、D6 工程说明和 PR 描述同步后的文档复核；Backend、Frontend、Database Integration 3/3 通过，确认文档提交未引入构建或集成回归。
- [Run #532](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49332026326)：首次 Backend Job 在下载 `actions/setup-java` 时遇到 codeload 网络超时，未进入构建；重试失败 Job 后 Backend、Frontend、Database Integration 均通过（3/3），确认最新 README 与架构路线图提交没有引入代码回归。
- [Run #533](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49340753125)：Backend、Frontend、Database Integration 3/3 全部通过；D6 28 项 HTTP 检查通过，D3/D4/D5 回归通过，V3→V20 存量升级链全部通过，特别验证 V19→V20 空间快照回填、历史记录保留、不可变触发器及 GIS 质量台账运行账户只读权限。当前代码审查又发现公开地图返回了 `verification` 状态及未核验数量汇总，与“公众不接触内部质量元数据”的权限边界不一致；已修正为公开 DTO 不返回该字段和内部汇总，并补充自动化断言，等待下一轮 CI。
- [Run #536](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49348495012) 第 2 次尝试最终 3/3 通过：Backend Maven Verify、Frontend Lint/TypeScript/Build/Playwright、Database Integration 均成功。数据库集成通过 D3/D4/D5 回归、D6 GIS 28 项 HTTP 检查及 V3→V20 完整存量升级链；V19→V20 验证工单空间快照回填、历史数据不变、触发器恢复和 GIS 质量台账运行账号只读权限。首次尝试仅因自托管 runner 下载 setup-node action 超时，单独重跑 Frontend Job 后成功。公开地图 DTO 已移除 verification 状态及内部质量汇总，新增断言已通过。
- D6 公开地图不返回工单和坐标质量问题；未核验坐标不提供精确位置，公开 DTO 不暴露 verification 状态及内部质量汇总。公众热力图执行小样本抑制；业务管理员的可见范围取 GIS、区域、设施和工单权限交集。
- 当前 D6 地图已接入 Leaflet 1.9.4，本地图层使用数据库返回的 GeoJSON；趋势和分类图表使用 ECharts 5.6.0。未接入第三方在线瓦片、地理编码或导航服务。D6 独立 PR #15 的 Run #552 已 3/3 通过，D7 累计 Run #617 也完成 D6 回归；真实校园边界导入和四角色浏览器人工验收仍待完成。
- D6 独立 PR #15 保持 Draft，不合并、不部署、不修改 main/develop。真实校园边界导入、不同角色浏览器人工验收及代码审查仍需单独完成。


## D7 设施风险预测与故障预警

见 [D7 设施风险预测与故障预警工程说明](docs/engineering/d7-prediction-alerts.md)。D7 使用 V21–V22 增量迁移，提供规则版本/激活历史、设施风险与区域趋势预测、预警生命周期、每日自动调度、有限重试及进程重启恢复。

- Draft PR [#16](https://github.com/LvJiaJun2005/Web_coursetask/pull/16) 目标为 `develop`，基于 D6；仍需按 D4 → D5 → D6 → D7 的依赖顺序集成，不提前合并。
- 已实现：F/R/W/T/A 可解释设施风险评分、周/月区域 MA(3) 预测、滚动 MAE/基线 MAE、规则版本管理、设施/区域快照及风险数据充分性标记。
- 已实现：设施高风险、同设施同分类重复故障、区域趋势异常和区域高故障率预警；支持预警去重、追加式动作、人工确认/处置、幂等和 SYSTEM 消息通知。
- 前端已新增 `/admin/alerts` 故障预警中心，消息中心支持定位到具体预警。
- D7 Run #590（提交 `5a57097d`）Backend、Frontend、Database Integration 3/3 通过；D7 专项 30 项 HTTP 检查通过，覆盖重复故障预警、去重、通知、人工处置幂等、终态历史和两轮人工复核；V20→V21 存量升级通过。
- D7 Run #595（提交 `1ca6b065161e`）Backend、Frontend、Database Integration 3/3 通过；V21→V22 存量升级、运行账号最小权限、每日设施/区域调度、独立心跳、重启后 QUEUED 恢复、过期 RUNNING 失败判定、第二次尝试成功及失败历史保留均通过。
- D7 Run #604（提交 `2c1b1182`）Backend、Frontend、Database Integration 3/3 通过；11 项 Playwright UI 测试通过，Database Integration 34 步通过，覆盖 D1–D7 回归、V3→V22 存量升级和调度恢复。
- 前一轮基线 [Run #617](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49526467504)（提交 `97cb485b`）Backend、Frontend、Database Integration 3/3 全部通过：Backend 57 项测试、Frontend 13 项 Playwright 测试；D7 规则 API 16 项、预测批次 API 29 项、预警集成 87 项 HTTP 检查通过，覆盖 P04/P10 区域预警持久化和 P14 同工单多报告计数；V3→V22 存量升级、D7 每日调度、失败重试和重启恢复全部通过。
- [Run #620](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49529352294)（提交 `593805f8`）在 Run #617 的完整 D1–D7 基线上完成前端性能整改；Backend、Frontend、Database Integration 3/3 全部通过，13 项 Playwright 测试通过。路由视图改为按需加载，移除未使用的 Element Plus 运行时/CSS，并拆分 Vue、Leaflet、ECharts；入口 JS `index` 为 24.24 KB（gzip 8.48 KB），Vue 公共块 91.75 KB（gzip 36.14 KB），最大 ECharts 块 482.98 KB（gzip 162.55 KB），不再出现超过 500 KB 的分块警告。
- V22 正式计划：设施风险每日 02:00、区域预测每日 02:15（Asia/Shanghai）；每次计划最多 3 次尝试，失败后间隔 5 分钟；每次尝试保留独立预测批次和追加式关联。生产默认 15 分钟无心跳标记失败并进入重试；应用重启后恢复 QUEUED 批次。
- D7 OpenAPI 3.1 契约已新增：[docs/api/d7-openapi.yaml](docs/api/d7-openapi.yaml)，覆盖规则、预测批次/快照、设施风险历史、预警和处置动作；规则列表分页、处置动作 AlertAction 返回体与 201/200 幂等状态已按原始 API 目录对齐。
- 前端已新增 `/admin/predictions` 预测中心，与 `/admin/alerts` 故障预警中心形成 D7 业务入口。
- P01–P25 自动化验收证据已逐项映射，并在 Run #620 的累计回归中再次通过对应单元、API 和数据库集成测试；仍需脱敏真实业务数据抽样、业务管理员浏览器人工验收、并发/权限边界专项复核及最终代码审查。ESLint 目前仍有 3,534 条格式/模板警告、0 错误，不阻断构建，后续单独清理。自动化 CI 不代替人工验收。
- PR #16 仍为 Draft，不合并、不部署公网；不修改 `main`。



## 2026-12-15 D4–D7 累计分支质量加固

- D4：既有派单在服务区域授权撤销后，历史/超时响应重放返回 HTTP 409 且不泄露详情；新候选人跨区域仍返回 HTTP 422。T43/T44 分别覆盖两种语义。
- D5：工单列表/详情读取当前验收指派记录，确保重新指派后展示正确的验收人员。
- D7：同一预测类型的重叠区域/分类批次互斥，防止全校与区域批次并发刷新相同预警。
- 修复已同步到累计功能分支；最新提交的 GitHub Actions 尚待 Runner 执行。PR #13–#16 均保持 Draft，按 D4 → D5 → D6 → D7 顺序集成；不修改 main、不部署。


## 2026-12-15 D6 G12 历史边界版本热力图

- 原实现的热力图区域查询只读取当前有效边界版本，未按工单创建时保存的 region_boundary_version_id 分组；当区域发布新边界后，历史故障事件可能被画到新边界上，不能满足 G12/BR-58。
- 现按区域边界版本的 effective_from 时间区间选择热力图几何，并按 work_orders.region_boundary_version_id 分组统计故障事件；同时将工单保存的边界版本 ID 作为权威引用，即使边界发布与工单创建并发，也不会因 effective_from 与提交可见性时序差异而丢失历史事件。跨版本统计区间会分别返回历史版本与当前版本。当前未结工单和坐标覆盖率仍按当前快照呈现。
- 热力图区域返回 boundaryVersionId、boundaryVersion、boundaryEffectiveFrom 和 currentBoundaryVersion；前端地图用区域+版本作为 Feature ID，历史边界采用虚线区分，排行表显示版本状态。没有历史边界快照的旧工单仍保留为无几何版本行，不会被强行绘制到当前边界。
- scripts/tests/d6-gis.sh 新增 G12：先创建带旧边界快照的工单，再发布新边界；查询新边界生效前后的热力图，验证事件仍落在旧边界版本、新版本只承载生效后的事件，且工单空间快照不变。
- 本轮 D6 修复已同步到 D7 累计分支。最新 CI 尚未完成，G12 自动化结果待新提交验证；真实校园边界导入和四角色浏览器人工验收仍未完成。


## 2026-12-15 D7 历史坐标覆盖率边界版本校验

- D7 区域预测的历史设施覆盖率此前仅检查 location.verification 与 region_id，未核对 facility_location_history 保存的 region_boundary_id / campus_boundary_id 是否仍对应该历史周期末生效的边界版本，可能把边界更新前的旧坐标继续计为有效。
- 现按每个历史周期的半开结束时点分别读取设施档案、位置记录、区域边界版本和校园边界版本；只有位置记录的两个边界版本 ID 均匹配该周期有效版本，且点位仍被两级边界包含，才计入已核验设施数。
- 此修复不修改历史位置记录，不把旧坐标自动标记为新边界下有效；边界更新后的设施覆盖率会等待新的位置核验记录。最新 D7 CI 尚待自托管 Runner 执行，自动化与真实业务抽样仍待复核。
