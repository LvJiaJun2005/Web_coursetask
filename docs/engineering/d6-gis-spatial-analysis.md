# D6 GIS 空间地图与区域热力分析

## 1. 目标与边界

D6 在 D2 设施档案、D3 工单、D4 维修执行和 D5 验收返修的既有数据之上，提供服务端授权的 GIS 空间查询、校园矢量地图、区域故障热力分析、附近设施搜索和坐标数据质量台账。

- 坐标统一采用 WGS84 / EPSG:4326。
- 空间关系、距离和范围判断由 PostgreSQL + PostGIS 执行，前端不自行决定授权范围。
- 地图仅绘制数据库中已发布的区域边界及真实业务空间要素；没有边界或有效坐标时显示空状态，不拼接虚构校园底图。
- 当前前端使用 Leaflet 1.9.4 渲染服务端返回的本地 GeoJSON 矢量图层，使用 ECharts 5.6.0 展示故障趋势和分类分布；不请求第三方地图瓦片，不将外部地图服务作为系统可用性的前置依赖。
- 工单空间快照在创建时固定，后续设施移动或边界版本更新不能改写历史工单的位置事实。

## 2. V20 数据库迁移

V1–V19 保持不变，D6 仅新增 V20。

### 2.1 工单空间快照

app.work_orders 新增：

| 字段 | 含义 |
|---|---|
| facility_location_history_id | 工单创建时使用的设施位置历史记录 |
| facility_point_snapshot | 创建时的 WGS84 Point 快照 |
| region_boundary_version_id | 创建时适用的区域边界版本 |
| campus_boundary_version_id | 创建时适用的校园边界版本 |
| coordinate_verification_snapshot | MISSING / UNVERIFIED / VERIFIED |
| spatial_snapshot_recorded_at | 空间快照记录时间，与工单创建时间一致 |

work_order_spatial_snapshot_capture 在 INSERT 时根据工单创建时间选择当时有效的位置与边界版本；work_order_spatial_snapshot_update_guard 禁止后续修改这些空间快照字段。Point 字段的不可变比较采用 ST_AsEWKB 转为二进制后比较，避免 PostGIS geometry 的等值运算符重载歧义影响普通工单更新。D4 优先级变更回归测试覆盖了这一保护触发器与既有业务更新的共存。

V20 对存量工单按 created_at 回填位置历史和边界版本。缺失或未核验数据保留为明确状态，不将其伪装成有效坐标。回填期间仅临时禁用既有 `work_order_update_guard` 触发器，空间快照回填完成后在同一迁移事务内立即重新启用；若迁移失败，事务回滚会恢复原触发器状态。存量升级测试明确断言该触发器迁移后处于启用状态。

### 2.2 空间索引与数据质量台账

- 为工单空间点建立 GiST 索引，并为区域与时间查询建立组合索引。
- 为设施位置的 geography 距离搜索建立 GiST 表达式索引。
- 新增 app.gis_data_quality_issues，记录缺失坐标、未核验坐标、边界版本过期、越界和区域重叠等问题。
- V20 对已有设施最新位置执行一次数据质量回填；之后由位置历史与区域边界版本触发器维护问题记录。
- 新位置经过核验后，旧的开放问题转为已解决，并保留问题记录及解决原因。
- app_runtime 仅有质量台账 SELECT 权限，不能直接 INSERT、UPDATE、DELETE 或 TRUNCATE；写入由受控数据库触发器完成。

新增 GIS_READ 权限，并将其赋予业务管理员角色。实际可见区域仍由区域权限与对象权限交集决定。

## 3. API

所有端点均要求已认证会话。后端再次校验当前账号状态、角色、权限和区域范围；前端路由隐藏不构成安全边界。

### 3.1 GET /api/gis/map-data（兼容别名 `/api/gis/map`）

返回 GeoJSON FeatureCollection：

- boundaries：当前授权区域已发布边界。
- facilities：当前授权范围内设施。
- workOrders：当前角色可读取的工单空间标记。
- dataQualityIssues：业务管理员可读取的开放坐标质量问题。
- 业务管理员各图层按对应权限独立裁剪：边界为 GIS_READ ∩ REGION_READ，设施与质量问题为 GIS_READ ∩ FACILITY_READ，工单为 GIS_READ ∩ WORK_ORDER_READ_SCOPED。区域筛选只要求目标区域至少属于一个授权图层范围；其他未授权图层返回空集合，不会因缺少该图层权限而拒绝整个地图请求。
- summary：边界、设施和工单数量；仅业务管理员额外返回坐标核验数、未核验数和开放质量问题数。普通用户、维修人员和验收人员不接收内部坐标质量汇总。

支持区域、设施分类、设施状态、故障分类、工单状态、时间区间和 WGS84 bbox 筛选。bbox 与时间参数经过服务端校验。

### 3.2 GET /api/gis/heatmap

仅业务管理员与普通用户可访问。支持：

- EVENT_COUNT：统计区间内故障事件数，按工单编号去重，返修轮次不重复计为新事件。
- EVENT_RATE_PER_100：每百台在用设施故障事件率，分母按筛选条件及统计时点的设施历史快照计算。
- OPEN_WORK_ORDERS：当前未完成工单数。

统计周期支持 7d、30d、90d 和自定义区间；自定义区间必须同时提供 from/to，最长 366 天，采用 [from,to) 语义。时间趋势按配置时区分桶，默认 Asia/Shanghai。

普通用户视图执行小样本抑制：区域故障事件少于 3 起时不返回精确值；受影响设施数少于 3 台时隐藏该指标；未完成工单数少于 3 张时独立隐藏该指标；公开分类分布隐藏不足 3 起的分类；趋势中不足 3 起的时间桶以 null 表示。坐标有效率、核验坐标数和坐标设施总数属于内部质量指标，仅业务管理员的热力图响应包含这些字段；普通用户响应不返回坐标质量指标。各指标分别计算抑制状态，不能因所选主指标达到阈值而泄露其他次级指标的小样本精确值；若区域、分类或趋势任一分组存在被抑制数据，则事件总量和单位设施故障率汇总一并隐藏，避免通过总量减去可见分类/时间桶进行差分反推。选择未完成工单指标时，少于 3 起故障或少于 3 张未完成工单的区域也执行抑制。若存在被抑制区域，公开汇总值不返回可反推的精确总数。

### 3.3 GET /api/gis/regions/{id}/statistics

按指定区域及其授权子区域返回区域统计，复用热力图的时间范围、分类过滤和小样本抑制规则。越权区域返回 404，不泄露区域是否存在。

### 3.4 GET /api/gis/nearby

业务管理员和维修人员可用 PostGIS geography 距离查询附近设施。坐标必须是有效 WGS84，经核验且与当前区域/校园边界版本一致；半径限制为 100–10000 米。普通用户和验收人员不可调用该接口。

### 3.5 GET /api/gis/data-quality

仅业务管理员可查看授权区域内开放的数据质量问题。查询范围与 GIS、设施读取权限交集一致。

## 4. 角色数据范围

| 角色 | 地图数据 | 区域热力 | 附近设施 | 数据质量 |
|---|---|---|---|---|
| 普通用户 | 仅公开在用设施和已核验坐标；不返回工单及质量问题 | 公开统计并执行小样本抑制 | 不允许 | 不允许 |
| 业务管理员 | 边界：GIS_READ ∩ REGION_READ；设施：GIS_READ ∩ FACILITY_READ；工单：GIS_READ ∩ WORK_ORDER_READ_SCOPED | 按授权边界展示；事件与设施分母分别受工单/设施读取权限约束 | GIS_READ ∩ FACILITY_READ | GIS_READ ∩ FACILITY_READ |
| 维修人员 | 当前有效派单及其关联设施、已核验空间点 | 不允许 | 当前有效服务工单区域内 | 不允许 |
| 验收人员 | 当前有效验收指派及其关联设施、已核验空间点 | 不允许 | 不允许 | 不允许 |

仅业务管理员可读取设施坐标 verification 状态、核验/未核验数量和质量问题数量。普通用户、维修人员和验收人员的地图响应均不返回 verification 状态或坐标质量汇总；未核验点不提供精确坐标，公众也不通过 bbox 查询、工单标记或质量字段间接暴露未核验位置。公开设施仅以是否存在可绘制的已核验坐标决定是否显示地图点。

## 5. 前端入口

GisDashboard.vue 提供统一 GIS 页面：

- /admin/gis：业务管理员 GIS 地图、区域热力、质量问题。
- /campus/gis：普通用户公开地图和脱敏统计。
- /technician/gis：维修人员当前任务地图。
- /acceptor/gis：验收人员当前任务地图。

地图支持边界、热力、设施、工单和坐标质量图层；点击空间要素显示属性，并可定位到当前可见图层范围。筛选包括区域 ID、设施分类 ID、故障分类 ID、工单状态、管理员设施状态和统计日期；区域 ID 与日期等公共筛选条件同步作用于地图和热力图请求。区域排行、事件趋势和故障分类分布与筛选条件同步刷新。

## 6. 自动化验收

CI 新增两项：

1. scripts/tests/d6-gis.sh：在 D5 集成测试之后运行，覆盖快照不可变、坐标移动后的数据质量问题、管理员/普通用户数据裁剪、公众小样本抑制、三种热力指标、附近设施 PostGIS 查询、区域授权及无效参数。
2. scripts/tests/d6-v20-upgrade.sh：在 V17→V19 存量升级后运行，验证 V19→V20 存量迁移，比较升级前后的工单、设施、维修、验收、事件、通知和位置历史摘要，并验证快照保护触发器及运行账号只读权限。

CI 通过仅代表自动化检查通过；真实校园边界数据核验、不同角色浏览器人工验收和地图业务验收仍须单独记录。

当前 CI 记录（更新至 2026-12-15）：

- Run #514：Backend Verify 通过；数据库集成暴露 PostGIS geometry 等值运算符歧义，已将快照不可变检查改为 EWKB 比较。Frontend Job 当时遇到自托管 runner 下载 actions/setup-node 超时。
- Run #516：Backend、Frontend 通过；D4-1、D4-2、D4-3、D5 集成测试通过。D6 fixture 原引用的设施已被 D2 替换流程退役，现改为引用有效替换设施。
- Run #517：Backend、Frontend 通过；D4/D5 集成测试通过。D6 公开热力图汇总测试的 JSON 路径漏写响应包装层 `.data`，现已修正公众与管理员汇总断言。
- Run #521：D6 GIS 集成测试 28 项 HTTP 检查通过；D4/D5 回归和 V3→V19 存量升级链通过。V19→V20 测试准备阶段未找到带坐标的历史位置样本，随后在隔离升级库中补充合成 WGS84 未核验位置。
- Run #522：Backend、Frontend、D6 GIS 28 项 HTTP 检查及 V3→V19 存量升级链通过；V19→V20 迁移触发了 V9 的既有工单审计更新保护。V20 现只在空间快照回填期间临时禁用 `work_order_update_guard`，完成后立即恢复；隔离升级测试增加触发器启用状态断言。
- Run #524：Frontend lint、type-check、build 和 Playwright UI 测试通过；Database Integration 因固定宿主机端口 55432 被占用而未能启动 PostGIS。
- Run #526：Backend、Frontend 通过；Database Integration 在 D3 浏览器登录阶段因账号 label 定位超时而失败。登录测试改用 autocomplete 稳定选择器并补充诊断。
- Run #527：Backend、Frontend、D3 登录、D4/D5 回归及 V3→V19 存量升级链通过；V19→V20 迁移成功，但原不可变快照探针未命中历史工单，因为测试位置记录时间晚于工单创建时间。
- Run #529：D3 认证与会话检查通过；数据库集成在 Playwright WebServer 启动时发现端口 49732 已被占用，D6 未执行。CI 随后改为按 Job 分段动态探测空闲 TCP 端口。
- Run #530：Backend、Frontend、Database Integration 3/3 全部通过。D3、D4、D5 集成回归通过；D6 GIS 28 项 HTTP 检查通过。V3→V20 全部存量升级链通过；V19→V20 验证空间快照回填、不可变触发器、既有业务历史不变和运行账号只读权限。
- Run #531：文档同步后的 Backend、Frontend、Database Integration 3/3 通过。
- Run #532：最新 README 与总体架构文档提交的首次 Backend Job 在下载 `actions/setup-java` 时发生 codeload 网络超时；重试失败 Job 后 Backend、Frontend、Database Integration 3/3 全部通过。
- [Run #533](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49340753125)：Backend、Frontend、Database Integration 3/3 全部通过；D6 28 项 HTTP 检查通过，D3/D4/D5 回归通过，V3→V20 存量升级链全部通过，特别验证 V19→V20 空间快照回填、历史记录保留、不可变触发器及 GIS 质量台账运行账户只读权限。当前代码审查又发现公开地图返回了 `verification` 状态及未核验数量汇总，与“公众不接触内部质量元数据”的权限边界不一致；已修正为公开 DTO 不返回该字段和内部汇总，并补充自动化断言，等待下一轮 CI。
- [Run #536](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49348495012) 第 2 次尝试最终 3/3 通过。Backend Maven Verify、Frontend lint/type-check/build/Playwright 和 Database Integration 均成功；D6 GIS 28 项 HTTP 检查、D3/D4/D5 回归及 V3→V20 完整存量升级链全部通过。V19→V20 已验证空间快照回填、既有业务历史摘要不变、不可变保护触发器恢复，以及 GIS 质量台账运行账户只读权限。首次尝试的 Frontend Job 因下载 setup-node action 网络超时失败，单独重跑该 Job 后通过。公开地图 DTO 不再返回 verification 状态、未核验设施数量或质量问题数量；新增隐私断言通过。
- [Run #541](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49358860828)：Backend、Frontend 通过；D3/D4/D5 回归通过；D6 地图数据断言使用了区域统计请求留下的上一份响应，属于测试顺序错误，并非 GIS API 数据错误，该运行未执行后续 V3→V20 存量升级链。已在区域统计断言后重新请求地图，并增加维修人员工单空间元数据脱敏断言。
- [Run #542](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49359860869)：Backend、Frontend、Database Integration 3/3 全部通过。Frontend Lint、TypeScript、Build、Playwright 成功；D6 GIS 40 项 HTTP 检查通过；D3/D4/D5 回归通过；V3→V20 存量升级链全部通过。V19→V20 重点验证历史空间快照回填、既有业务历史保持不变、不可变触发器恢复和 GIS 质量台账运行账号只读权限。
- Run #544 文档复核同样 3/3 通过，但早于 Leaflet/ECharts 前端重构。Run #545 因真实后端浏览器登录停留在 `/login` 被取消，不计为成功验收。Run #546 针对 Leaflet/ECharts 重构曾处于排队状态；本次区域 ID 筛选和回归测试提交必须取得新的完整 CI 结果，不得沿用此前通过记录。

## 7. 当前限制与后续工作

- 当前没有引入第三方在线底图、地理编码或导航服务；边界未发布时地图会显示空状态。
- 真实校园边界应由管理员导入并审核 GeoJSON，不能使用 CI 合成边界代替生产边界。
- 设施坐标须有来源、采集时间、精度说明和核验结果；定位仅作为辅助信息，不能以浏览器定位自动覆盖已核验档案。
- 数据质量问题当前提供列表与地图展示；后续可增加受权限保护的逐条复核/解决工作流，并保留完整处理历史。
- Leaflet/ECharts 已接入；区域 ID 共享筛选、G12 历史边界及附近设施回归已由当前 head 对应 Run #712 完整验证。真实校园边界导入、四角色真实浏览器人工验收和坐标质量问题的业务复核仍未完成。
- D6 不改变 D0–D5 的业务状态机，不修改 main，不部署。


## 2026-12-15 G12 历史边界版本热力图补强

- 原实现的热力图区域查询只读取当前有效边界版本，未按工单创建时保存的 region_boundary_version_id 分组；当区域发布新边界后，历史故障事件可能被画到新边界上，不能满足 G12/BR-58。
- 现按区域边界版本的 effective_from 时间区间选择热力图几何，并按 work_orders.region_boundary_version_id 分组统计故障事件；同时将工单保存的边界版本 ID 作为权威引用，即使边界发布与工单创建并发，也不会因 effective_from 与提交可见性时序差异而丢失历史事件。跨版本统计区间会分别返回历史版本与当前版本。当前未结工单和坐标覆盖率仍按当前快照呈现。
- 热力图区域返回 boundaryVersionId、boundaryVersion、boundaryEffectiveFrom 和 currentBoundaryVersion；前端地图用区域+版本作为 Feature ID，历史边界采用虚线区分，排行表显示版本状态。
- scripts/tests/d6-gis.sh 新增 G12：先创建带旧边界快照的工单，再发布新边界；查询新边界生效前的历史区间，验证旧工单仍落在旧边界版本；查询新版本生效后的区间，验证新版本被选中。并再次确认工单的边界版本快照未改变。
- 本轮代码、前端和专项测试已提交到 D6；G12 自动化结果现由 Run #712 验证通过。真实校园边界导入和四角色浏览器人工验收仍未完成。


## 2026-12-15 G12 后附近设施查询测试数据校正

- G12 发布新区域边界后，D2 原有设施 FAC-6 的历史位置仍引用旧边界版本，且坐标 (120.5, 30.5) 已落在新边界之外；附近设施查询按当前区域/校园边界版本 ID 与空间包含关系双重校验，因此正确返回空结果，不应放宽服务端过滤条件。
- D6 集成测试此前仍以该旧设施作为附近查询预期，导致累计 D7 Database Integration 在 D6 GIS 用例失败。现改为在新边界发布后创建一个位于当前边界内、使用当前边界版本完成核验的新设施，并以其坐标 (120.6, 30.6) 验证 300 米 PostGIS 查询。
- 同时增加反向断言：旧 FAC-6 不得出现在附近结果中；公众角色仍无权调用附近设施接口。此改动只校正测试夹具，不降低边界版本匹配、坐标核验或角色授权要求。
- D6 和累计 D7 分支均已同步该测试修复；D6 当前 head 的 Run #712、累计 D7 当前 head 的 Run #717 均已通过完整 3/3 CI。真实校园边界导入和四角色浏览器人工验收仍未完成。


## 9. 2026-12-16 最新 D6 head 自动化复核

- D6 PR #15 当前代码 head `e65062449228dae53c40cca650c2f0a7ee30bfa220d97f0a8e8a08d17a6d5202` 对应 [Run #712](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49573916044)，Backend、Frontend、Database Integration 3/3 全部成功。
- D6 GIS 集成通过 56 项 HTTP 检查，覆盖角色范围 GeoJSON、PostGIS 附近设施查询、公开小样本抑制、坐标质量台账和不可变工单空间快照；D4/D5 回归与 V3→V20 存量升级链通过。
- G12 历史边界版本热力图和新边界下附近设施测试夹具修复均已在该累计运行中执行通过；V19→V20 空间快照回填、历史业务数据保持、触发器恢复和 GIS 质量台账运行账号只读权限通过。
- 真实校园边界导入、四类角色真实浏览器人工验收及坐标质量问题业务复核仍未完成；PR #15 仍为 Draft，不合并、不部署。