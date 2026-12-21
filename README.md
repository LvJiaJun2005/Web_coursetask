# 智慧校园公共设施协同治理平台

面向四校区的设施档案、故障报告、派单维修、验收返修、GIS 和预测预警系统。main 收录当前部署对应的应用源码，包含 V1 至 V25 的 Flyway 迁移。下文 D0 至 D8 为历史开发记录，以当前源码、构建清单及迁移文件为准。

## 构建与配置

- Java 21 和 Maven，根目录执行 `mvn package`。生产数据库使用 PostgreSQL 16 与 PostGIS，本地开发版本见 compose.yaml。
- Node.js 22.12+（22.x）和 npm 10+，在 frontend 执行 `npm ci` 和 `npm run build`。静态入口为 dist/index.html，反向代理同源 /api 请求。
- 复制 .env.example 并自行生成独立凭据。运行前设置环境变量，附件存储目录必须在站点静态目录外。仓库不包含部署密钥、生产数据、账号清单或附件。
- [本地演示说明](docs/d8/README.md) 与 [初始化工具](scripts/seed/README.md) 仅用于隔离的本地环境。请勿向生产数据库执行演示初始化或重置。

## 技术基线

| 层次 | 技术 |
|---|---|
| 后端 | Java 21、Spring Boot 3.5.16、Spring Security、Spring JDBC |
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
- 历史 Run #432 已通过；当前 D4 代码提交 `2488936cdeca` 对应 [Run #719](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49588478994)，Backend、Frontend、Database Integration 3/3 成功。D4-2 40 项、D4-3 49 项 HTTP 检查和真实浏览器流程通过，V3→V17 存量升级通过；PR #13 后续 docs-only 提交 `be1e5e56` 的新 CI 需单独核验。
- 真实业务人工验收仍待完成；CI 通过不等于 D4 已完成发布。

## D5 专业验收、返修与特殊终止

见 [D5 专业验收、返修闭环与特殊终止说明](docs/engineering/d5-acceptance-rework.md)。D5 使用 V18–V19 增量迁移，提供追加式验收指派历史、验收结论与检查项、拒绝验收后的返修闭环，以及双业务管理员审批的特殊终止。返修沿用原工单编号并调用 D4 维修流程创建下一维修轮次。

- PR [#14](https://github.com/LvJiaJun2005/Web_coursetask/pull/14) 仍为 Draft，当前目标分支为 `develop`，开发基线包含 D4，尚未合并。
- 历史问题 Run #457–#506 已逐项修复；当前 D5 head `18d7d75104fc` 对应 Run #691，完整验证以该运行的 3/3 结果为准。
- 当前 D5 head 的 [Run #691](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49564871542) 完成 3/3：Database Integration 通过 D4-1、D4-2（40 项 HTTP）、D4-3（49 项 HTTP）回归，D5 50 项 HTTP/真实浏览器验收返修测试，以及 V3→V17、V17→V19 存量升级链；迁移前后工单、指派、维修轮次、验收决定、事件和通知历史保持一致。Backend、Frontend、Database Integration 均成功。
- D5 自动化验收已通过；仍待 D4/D5 真实业务人工验收和 PR 代码审查。PR #13 必须先于 PR #14 合并；PR #14 当前已经以 `develop` 为目标，D4 合并后需确认差异仅剩 D5 增量并再次核验完整 CI。当前不合并、不部署、不修改 `main`。
- 特殊终止审批保留申请时工单快照，并记录决策时的当前状态与版本；过期申请仍可由另一名管理员拒绝，审批通过则必须重新验证当前工单状态。CI 按 PR 分组并发，同一 PR 新提交会取消过时运行。


## D6 GIS 空间地图与区域热力分析

见 [D6 GIS 空间地图与区域热力分析说明](docs/engineering/d6-gis-spatial-analysis.md)。D6 新增 V20 空间快照、坐标质量台账和 GIS_READ 权限；提供按角色裁剪的 GeoJSON 地图（规范入口 `/api/gis/map-data`，兼容 `/api/gis/map`）、区域热力、`/api/gis/regions/{id}/statistics` 区域统计、PostGIS 附近设施搜索及数据质量查询。前端使用 Leaflet 1.9.4 渲染本地 GeoJSON 矢量图层，并使用 ECharts 5.6.0 展示趋势与分类图表；不请求第三方地图瓦片。地图和热力图共享区域 ID、设施/故障分类、工单状态及日期范围筛选；没有已发布边界或核验坐标时显示空状态。 业务管理员各图层按对应权限独立裁剪：边界使用 GIS_READ + REGION_READ，设施/质量使用 GIS_READ + FACILITY_READ，工单使用 GIS_READ + WORK_ORDER_READ_SCOPED。

- PR [#15](https://github.com/LvJiaJun2005/Web_coursetask/pull/15) 为 D6 Draft PR，基于 D5 最新提交，依赖 D4 PR #13 与 D5 PR #14 的既有业务基线；当前仍未合并。
- D6 初始 CI [Run #510](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49284694009) 暴露 GIS Service Java 文本块语法错误，后续已修复。
- [Run #541](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49358860828)：Backend、Frontend 通过；D3/D4/D5 回归和 V3→V20 存量升级链继续执行。D6 测试在调用区域统计后未重新请求地图数据，误将上一响应用于 GeoJSON 断言；该运行在 D6 阶段提前失败，未执行 V19→V20 升级。已在同一测试脚本中恢复地图响应，并补充维修人员工单空间元数据脱敏断言。
- 历史 [Run #542](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49359860869) 通过；当前 D6 head `e65062449228` 对应 [Run #712](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49573916044)，Backend、Frontend、Database Integration 3/3 成功，D6 GIS 56 项 HTTP 检查通过；D3/D4/D5 回归、V3→V20 存量升级、V19→V20 空间快照回填、历史数据保持、不可变触发器和 GIS 质量台账只读权限均通过。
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
- 当前 D6 地图已接入 Leaflet 1.9.4，本地图层使用数据库返回的 GeoJSON；趋势和分类图表使用 ECharts 5.6.0。未接入第三方在线瓦片、地理编码或导航服务。Run #712 已验证当前 D6 代码及 G12 回归；真实校园边界导入、四角色浏览器人工验收和坐标质量问题业务复核仍待完成。
- 目前不合并、不部署、不修改 main/develop。真实校园边界导入、不同角色浏览器人工验收及代码审查仍需单独完成。


## 2026-12-15 G12 历史边界版本热力图

- D6 热力图按工单创建时的 region_boundary_version_id 分组并使用该版本几何；快照 ID 优先于 effective_from 时间推断，避免边界发布与工单创建并发时历史事件丢失。跨版本区间分开展示旧/新边界，当前未结工单与坐标覆盖率仍标记为当前快照。
- D6 前端区域排行以“区域+边界版本”为唯一键，历史边界使用虚线显示，避免不同版本共用同一 GeoJSON Feature ID。
- D6 集成测试新增 G12：创建工单后发布新边界，分别查询新边界生效前后的热力图，并确认历史工单边界快照不变。新提交 CI 尚待自托管 Runner 执行。


## 2026-12-15 G12 后附近设施查询测试数据校正

- G12 发布新区域边界后，D2 原有设施 FAC-6 的历史位置仍引用旧边界版本，且坐标 (120.5, 30.5) 已落在新边界之外；附近设施查询按当前区域/校园边界版本 ID 与空间包含关系双重校验，因此正确返回空结果，不应放宽服务端过滤条件。
- D6 集成测试此前仍以该旧设施作为附近查询预期，导致累计 D7 Database Integration 在 D6 GIS 用例失败。现改为在新边界发布后创建一个位于当前边界内、使用当前边界版本完成核验的新设施，并以其坐标 (120.6, 30.6) 验证 300 米 PostGIS 查询。
- 同时增加反向断言：旧 FAC-6 不得出现在附近结果中；公众角色仍无权调用附近设施接口。此改动只校正测试夹具，不降低边界版本匹配、坐标核验或角色授权要求。
- D6 和累计 D7 分支均已同步该测试修复；新提交的完整 CI 尚待执行。真实校园边界导入和四角色浏览器人工验收仍未完成。


## 2026-12-15 累计 CI：D6 附近设施测试夹具回归

- 累计 D7 Database Integration Run #49565217911 已成功应用当前 V1–V22 Flyway 迁移，并通过 D2-3/D2-4 schema、D4 dispatch/qualification/repair schema、D2-2 API/浏览器、D3 54 项 HTTP、D4-1、D4-2（40 项 HTTP）、D4-3（49 项 HTTP）及 D5（50 项 HTTP + 真实浏览器）集成检查。
- 该运行在 D6 GIS 附近设施断言失败：G12 已发布新区域边界，旧 FAC-6 的位置记录仍引用旧边界版本，旧坐标 (120.5,30.5) 已不属于当前边界，服务端正确返回空结果；测试仍错误地要求返回旧设施。D7 规则、预测批次、预警及调度恢复测试因此尚未执行；V20→V22 存量升级专项也未到达。
- 已修正 D6 测试夹具：在新边界发布后创建当前边界内的新核验设施，以 (120.6,30.6) 验证 300 米附近查询；另在旧坐标 (120.5,30.5) 查询并明确断言旧 FAC-6 不得返回。未放宽服务端边界版本匹配或坐标核验规则。
- 修复已同步到 D6 PR #15 与累计 D7 PR #16，分支继承关系保持 D4→D5→D6→D7。新 CI Run #49572423431（D6）与 #49572478228（D7）已创建，但目前 Job 仍排队；尚无修复通过结论。
- D4、D5、D6、D7 PR 仍为 Draft，目标分支 develop；未合并、未部署、未修改 main。


## 2026-12-15 D6 热力图小样本抑制字段类型修复

- PR #15 Frontend Job 的 vue-tsc 检查发现 GisDashboard.vue 使用 eventCountSuppressed 与 openWorkOrderCountSuppressed，但 GisHeatmapRegion 接口未声明这两个后端响应字段（TS2339）。
- 已核对 GisService：每个区域响应均写入 eventCountSuppressed、affectedFacilityCountSuppressed、openWorkOrderCountSuppressed 三个布尔字段；这属于前端 API 类型定义遗漏，不是后端接口缺字段。
- 已在 frontend/src/api.ts 的 GisHeatmapRegion 中补齐三个必需 boolean 字段，并同步到累计 D7 分支。未改动小样本抑制逻辑或后端响应行为。
- 修复提交后需以新 CI 的 Frontend Lint、vue-tsc、Build、Playwright 结果为准；旧失败 Run 不能作为修复通过证据。

## 2026-12-16 D7 CI 缺陷修复记录

- 最新 D7 Workflow Run #49574036206 的 Backend Job 通过；Database Integration 与 Frontend Job 失败。Frontend 的 vue-tsc 报告 D7 页面引用的 `predictionRuns`、`predictionRules`、`faultAlerts` 及相关类型未在 `frontend/src/api.ts` 导出，且消息资源类型未包含 `FAULT_ALERT`。
- 已在 `frontend/src/api.ts` 补齐预测批次、预测规则、模拟预警预览、故障预警列表/详情/动作/快照的响应类型和请求方法；将 `NotificationItem.resourceType` 扩展为包含 `FAULT_ALERT`。接口路径、请求字段和响应结构按 D7 Controller/Service 实际契约定义。
- Database Integration 的 D7 runs 集成测试预期区域重叠请求返回 HTTP 409，但测试 JSON 使用了 `scopeRegionId`；后端 `CreateRunRequest` 实际绑定字段为 `regionId`，导致请求先触发 400 参数校验。已修正 `scripts/tests/d7-runs.sh` 的测试请求字段为 `regionId`，并补充注释，保持后端验证逻辑不变。
- 上述修复已提交到 D7 分支；本次代码修复尚待新的完整 CI（Frontend type-check/build、Backend、Database Integration）验证。D5 PR #14 与 D6 PR #15 的当前最新 CI 均为 3/3 成功；D4 PR #13 当前仍排队。


## 2026-12-16 D4–D7 累计 CI 复核

| 阶段 | PR / 当前代码 head | 最新已完成代码 CI | Database Integration 关键结果 |
|---|---|---|---|
| D4 | #13 / `2488936cdeca` | [Run #719](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49588478994)，3/3 | D4-1 派单、D4-2 40 项资质 HTTP、D4-3 49 项维修 HTTP、V3→V17 升级 |
| D5 | #14 / `18d7d75104fc` | [Run #691](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49564871542)，3/3 | D5 50 项 HTTP/真实浏览器验收返修、V17→V19 升级 |
| D6 | #15 / `e65062449228` | [Run #712](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49573916044)，3/3 | D6 56 项 GIS HTTP、PostGIS、G12 历史边界、V19→V20 升级 |
| D7 | #16 / `288810bb67f6` | [Run #717](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49587884324)，3/3 | D7 规则 16 项、预测 30 项、预警 87 项 HTTP；V20→V22、调度/重试/重启恢复 |

- Run #717 的 Backend 57 项测试、Frontend 13 项 Playwright 测试、Database Integration 34 个步骤全部通过。
- 四个 PR 均仍为 Draft，目标分支均为 `develop`；目前没有合并、没有部署、没有修改 `main`。PR Review 与 inline review thread 均尚无记录。
- D4 PR #13 随后新增 docs-only 提交 `be1e5e56`；D7 本次文档同步也会形成新的 docs-only head。以上新 head 均需以其自身后续完整 CI 结果复核，不能把本表旧代码 head 的 CI 直接视为新 head 的验证。
- 真实业务人工验收仍须单独完成：D4/D5 业务流程、D6 真实校园边界和四角色浏览器验收、D7 脱敏真实数据抽样及业务管理员验收。合并顺序保持 D4 → D5 → D6 → D7。

## 2026-12-16 派单幂等与返修回归补强

- 本次修改前的 [Run #721](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49610221845) 三个 Job 全部通过，数据库任务日志确认实际业务 HTTP、浏览器流程及迁移测试已执行。
- 强制派单的请求摘要不再包含服务端动态生成的默认截止时间；新建与幂等回放分别校验，过期后的同键合法回放不会重复指派。补充默认截止时间、冲突请求以及显式截止时间过期后的回放测试。
- 管理员工单详情已接入 `REWORKING` 返修派单，支持原维修人员重新指派、必填原因和既有资质约束；D5 增加真实浏览器返修派单联调。
- 历史 CI 通过仅适用于旧提交，本次新增回归测试须等待当前提交 CI；人工验收与最终审查继续待完成，不提前合并。

### 返修派单 UI 回归（2026-12-16）

- Run #723（D4）3/3 通过；Run #724（D5）、#725（D6）、#722（D7）在 D5 原维修人员选择的真实浏览器测试失败（2/3），不能视为完整验收。
- 已为维修人员选择器补充稳定的无障碍名称；集成测试增加实际候选接口状态及原维修人员在工单 V2 资质要求快照下可指派（NOT_REQUIRED，必需项为 0）的断言，保留真实页面派单及后续数据库状态核验。最新修复待 CI 复验，仍不提前合并。
