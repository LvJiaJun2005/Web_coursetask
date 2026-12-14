# 总体工程架构基线

## 系统定位
单校区试点，前后端分离，模块化单体。本期严格采用四类业务角色：师生用户、业务管理员、维修人员、验收人员；一个账号只绑定一种角色，角色变更采用替换而非叠加，并记录变更前后角色、操作者和时间。核心系统管理员不作为本期业务角色，平台部署维护由项目开发/运维人员通过受控方式完成。

## 技术分层
- 前端：Vue 3 + TypeScript + Element Plus；D6 地图采用本地 SVG 矢量渲染，当前未接入第三方地图瓦片，统计图表使用本地组件。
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

## 当前交付状态（2026-12-15）

- D0–D3 已进入 `develop`。
- D4 位于功能分支，PR #13 仍为 Draft；自动化 CI Run #432 的 Backend、Frontend、Database Integration 3/3 通过。真实业务人工验收与最终代码审查尚未完成。
- D5 位于 `feature/d5-acceptance-rework`，PR #14 仍为 Draft，目标分支为 `develop`；最新记录的 CI Run #509 为 3/3 通过。D5 48 项 HTTP/真实浏览器验收返修测试及 V3→V19 存量升级链通过；真实业务人工验收与最终代码审查尚未完成。
- D6 位于 `feature/d6-gis-spatial-analysis`，PR #15 仍为 Draft，目标分支为 `develop`。CI [Run #536](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49348495012) 第 2 次尝试最终 3/3 通过：Backend Maven Verify、Frontend Lint/TypeScript/Build/Playwright、Database Integration 均成功；D6 GIS 28 项 HTTP 检查、D3/D4/D5 回归及 V3→V20 完整存量升级链通过。V19→V20 验证空间快照回填、不可变保护触发器恢复、历史数据保留和 GIS 质量台账运行账户只读权限。公开地图 DTO 已修正为不返回 verification 状态及内部质量汇总，新增隐私断言通过。首次尝试仅因自托管 runner 下载 setup-node action 超时，单独重跑 Frontend Job 后成功。真实校园边界导入、四角色人工浏览器验收和最终代码审查仍待完成。
- D4、D5、D6 均尚未合并至 `develop`，也未部署。合并顺序必须为 D4 → D5 → D6；每次合并后都需重新检查后续 PR 的差异基线和目标分支 CI。真实校园边界 GeoJSON 导入、四类角色浏览器人工验收和最终代码审查仍待完成。
