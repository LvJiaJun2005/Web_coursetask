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
- D7：设施风险评分、区域趋势预测、规则版本、故障预警处置、每日自动调度、有限重试、运行心跳与进程重启恢复。

## 当前交付状态（2026-12-15）

- D0–D3 已进入 `develop`。
- D4 位于功能分支，PR #13 仍为 Draft；自动化 CI Run #432 的 Backend、Frontend、Database Integration 3/3 通过。真实业务人工验收与最终代码审查尚未完成。
- D5 位于 `feature/d5-acceptance-rework`，PR #14 仍为 Draft，目标分支为 `develop`；最新记录的 CI Run #509 为 3/3 通过。D5 48 项 HTTP/真实浏览器验收返修测试及 V3→V19 存量升级链通过；真实业务人工验收与最终代码审查尚未完成。
- D6 位于 `feature/d6-gis-spatial-analysis`，PR #15 仍为 Draft，目标分支为 `develop`。最新 Run #552 对应当前 PR head，Backend、Frontend、Database Integration 3/3 通过。D6 仍待真实校园边界导入、四类角色浏览器人工验收和最终代码审查。
- D7 位于 `feature/d7-prediction-alerts`，PR #16 仍为 Draft，目标分支为 `develop`。最新 Run #604（功能提交 `2c1b1182`）Backend、Frontend、Database Integration 3/3 通过；11 项 Playwright UI 测试通过，覆盖预测中心页面、预测批次提交/快照、设施风险历史、规则草稿和二次确认激活；Database Integration 34 步通过，包含 D1–D7 回归、V21→V22 存量升级、最小权限、每日设施/区域计划、心跳、重启恢复和失败重试。D7 OpenAPI 3.1 契约已新增；P01–P25、脱敏真实业务数据抽样、业务管理员浏览器人工验收和最终代码审查仍待完成。
- D4、D5、D6、D7 均尚未合并至 `develop`，也未部署。合并顺序必须为 D4 → D5 → D6 → D7；每次合并后都需重新检查后续 PR 的差异基线和目标分支 CI。真实校园边界 GeoJSON 导入、四类角色浏览器人工验收、D7 业务验收和各阶段最终代码审查仍待完成。


## D7 预测预警模块边界

prediction-alert 模块在 D2–D6 已验证的设施、故障报告、工单、维修、验收与 GIS 数据之上运行。规则版本不可变，规则激活记录追加式管理；预测批次必须保存数据截止时间、适用区域、规则版本和模拟标记；预测快照保留原始特征、标准化特征分数、权重及数据充分性，不能把缺失特征当作零风险。预警动作必须追加记录操作者、原因和前后状态，分区管理员只能操作当前授权区域。

当前 D7 已完成 V21 数据库基础、规则版本管理 API、F/R/W/T/A 设施风险批次计算与快照、区域 MA(3) 预测批次与历史快照、预警生成/去重、追加式处置生命周期、SYSTEM 通知、故障预警工作台和预测中心。Run #590 的 Backend、Frontend、Database Integration 3/3 通过，D7 30 项 HTTP 专项检查通过。V22 新增每日调度、最多 3 次有限重试、独立运行心跳、15 分钟无心跳失败判定和重启后 QUEUED 批次恢复；Run #595 首次通过真实调度/恢复集成，最新 Run #604 再次通过 Backend、Frontend、Database Integration 3/3，并通过 11 项 Playwright UI 测试及完整 D1–D7 数据库回归。OpenAPI 与 P01–P25 完整验收、脱敏真实业务数据抽样、业务管理员浏览器人工验收和最终代码审查仍待完成；具体状态以 docs/engineering/d7-prediction-alerts.md 为准。
