# 总体工程架构基线

## 系统定位
单校区试点，前后端分离，模块化单体。本期严格采用四类业务角色：师生用户、业务管理员、维修人员、验收人员；一个账号只绑定一种角色，角色变更采用替换而非叠加，并记录变更前后角色、操作者和时间。核心系统管理员不作为本期业务角色，平台部署维护由项目开发/运维人员通过受控方式完成。

## 技术分层
- 前端：Vue 3 + TypeScript + Element Plus；D6 使用 Leaflet 1.9.4 渲染本地 GeoJSON 矢量图层，ECharts 5.6.0 绘制趋势与分类图表，不请求第三方地图瓦片。
- 接入：Nginx + HTTPS + 同源 REST API。
- 后端：Java 21 + Spring Boot 3.5 + Spring Security。
- 数据访问：Spring JDBC；空间查询使用 PostGIS SQL。
- 数据库：PostgreSQL 17 + PostGIS；结构变更使用 Flyway。
- 文件：文件与元数据分离；上传先隔离，下载时重新检查父业务对象权限。

## 后端模块边界
auth-user、facility-region、report、workorder-dispatch、repair、acceptance、gis-analytics、prediction-alert、notification-audit。

## 核心原则
- 一份实际故障可关联多份报告，工单事件统计按工单去重。
- 同一工单返修保留唯一编号，新增维修轮次。
- 维修记录采用追加式时间轴。
- 验收结论由当前有效指定验收任务提交。
- 验收通过与工单结单在同一事务内完成。
- 预测只辅助决策，不自动派单或结单。
- 新规则版本不追溯改变已有工单绑定的规则版本。
- 业务管理员的区域范围由服务端授权关系解析；创建和撤销区域授权必须校验授权者自身范围并保留审计记录。

## 阶段边界

- D0：工程骨架、数据库连接、PostGIS、Flyway、Session/CSRF、健康检查和 CI。
- D1：真实账号、登录、四类业务角色、账号启停，以及对象/区域/字段授权和越权测试。
- D2：区域/设施目录、批量导入、故障分类、故障报告和报告附件。
- D3：重复故障人工关联、工单创建/查询、优先级历史和关联纠正。
- D4：普通/强制派单、接收/拒绝/超时、维修资质、维修轮次、追加式维修记录、证据与维修结果提交。
- D5：验收指派历史、验收决定、返修新轮次、事务化结单和双管理员特殊终止审批。
- D6：GIS 空间地图、角色范围 GeoJSON、区域热力分析、PostGIS 附近设施查询、坐标质量台账和工单空间快照。
- D7：预测规则版本、设施风险与区域趋势预测、故障预警生命周期、每日调度/重试/恢复。

## 当前交付状态（2026-12-16）

- D0–D3 已进入 `develop`。
- D4：PR #13 为 Draft，目标 `develop`。代码提交 `2488936cdeca` 对应 Run #719，Backend、Frontend、Database Integration 3/3 成功；D4-2 40 项、D4-3 49 项 HTTP 检查、真实浏览器维修流程及 V3→V17 存量升级通过。D4 分支随后新增 docs-only 提交 `be1e5e56`，其新 CI 需单独核验。人工验收和 PR 代码审查仍待完成。
- D5：PR #14 为 Draft，目标 `develop`，head `18d7d75104fc` 对应 Run #691，3/3 成功；D5 50 项 HTTP/真实浏览器验收返修和 V17→V19 存量升级通过。人工验收和 PR 代码审查仍待完成。
- D6：PR #15 为 Draft，目标 `develop`，head `e65062449228` 对应 Run #712，3/3 成功；D6 GIS 56 项 HTTP 检查、D4/D5 回归及 V3→V20 存量升级通过。真实校园边界导入、四角色浏览器人工验收和坐标质量业务复核仍待完成。
- D7：PR #16 为 Draft，目标 `develop`，head `288810bb67f6` 对应 Run #717，3/3 成功；Backend 57 项、Frontend 13 项 Playwright、Database Integration 34 步全部通过，D7 规则 16 项、预测 30 项、预警 87 项 HTTP 检查及 V3→V22、每日调度/重启恢复均通过。脱敏真实数据抽样、业务管理员浏览器人工验收和最终代码审查仍待完成。
- PR #13–#16 均未合并，当前不部署。合并顺序必须为 D4 → D5 → D6 → D7；每次上游合并后重新检查下游 PR 差异基线和完整 CI。当前不修改 `main`。

## D6 GIS 历史边界版本补强

- 区域热力图按工单创建时的边界版本快照统计，快照 ID 是权威来源，effective_from 仅用于选择时间区间内可展示的版本；跨版本时间范围分别返回历史边界版本与当前边界版本，历史事件不迁移到新边界。
- 当前未结工单数和坐标覆盖率为查询时点快照；事件量/单位设施事件率使用历史边界版本对应的工单事件，且前端按区域+边界版本区分 Feature。
- G12 自动化回归已加入 D6 GIS 测试脚本；真实校园边界导入、四角色浏览器人工验收和新提交完整 CI 仍待完成。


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
