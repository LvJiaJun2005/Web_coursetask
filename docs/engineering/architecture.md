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
D0 建立工程骨架、数据库连接、PostGIS、Flyway、Session/CSRF、健康检查和 CI。D1 实现真实账号、登录、四类业务角色、账号启停，以及对象/区域/字段授权和越权测试。

## 2026-12-16 D4 CI 队列治理

- D4 工作流此前未配置 concurrency，而 D5–D7 已按 PR 编号隔离同一 PR 的运行并取消过时运行。现为 D4 增加相同的 concurrency group：同一 PR 只保留最新运行，不同 PR 仍可排队；避免重复提交在唯一自托管 Runner 上堆积。此项只调整 CI 调度，不跳过任何 Job 或测试。
- 新工作流提交后的完整 Backend、Frontend、Database Integration 结果仍待 GitHub Actions 执行确认。


## 当前交付状态（2026-12-16）

- D0–D3 已进入 `develop`。
- D4 位于 `feature/d4-dispatch-repair`，PR #13 为 Draft，目标分支 `develop`，尚未合并。代码提交 `2488936cdeca` 对应 Run #719，Backend、Frontend、Database Integration 3/3 通过；D4-2 40 项、D4-3 49 项 HTTP 检查和真实浏览器流程通过，V3→V17 存量升级链通过。
- D4 真实业务人工验收和 PR 代码审查仍待完成；当前不合并、不部署、不修改 `main` 或 `develop`。
- D5–D7 依赖 D4 基线，必须按 D4 → D5 → D6 → D7 顺序集成；每次上游合并后重新核对下游 PR 差异和完整 CI。