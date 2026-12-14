# 总体工程架构基线

## 系统定位
单校区试点，前后端分离，模块化单体。本期严格采用四类业务角色：师生用户、业务管理员、维修人员、验收人员；一个账号只绑定一种角色，角色变更采用替换而非叠加，并记录变更前后角色、操作者和时间。核心系统管理员不作为本期业务角色，平台部署维护由项目开发/运维人员通过受控方式完成。

## 技术分层
- 前端：Vue 3 + TypeScript + Element Plus；Leaflet、ECharts 后续接入。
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

## 当前交付状态（2026-12-14）

- D0–D3 已进入 `develop`。
- D4 位于功能分支并通过 PR #13 的 CI Run #432（Backend、Frontend、Database Integration 3/3）；PR #13 仍为 Draft，人工验收未完成。
- D5 位于 `feature/d5-acceptance-rework`，以 D4 为基线堆叠开发；PR #14 仍为 Draft。Run #502 的 Backend/Frontend 通过，Database Integration 的 D1/D2/D3/D4 与 D5 首轮浏览器拒绝验收通过，但第二轮返修派单失败。根因是 V10 派单触发器只允许 `DISPATCHED`，未覆盖 D5 `REWORKING`。新增 V19 以最新 `REWORK_REQUIRED` 维修轮次、上一位已接单维修人员的同事务撤销和匹配追加事件作为严格门槛；普通 D4 派单状态规则不放宽。V17→V19 存量升级和 D5 完整返修/最终验收/特殊终止仍待新 CI 验证。特殊终止历史 API 返回申请时与审批时状态/版本，管理员界面展示两组快照。CI 使用同一 PR 并发组取消过时运行。
- D4/D5 尚未合并至 `develop`，也未部署。后续合并顺序必须先 D4、后 D5。
