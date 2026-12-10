# 总体工程架构基线

## 系统定位
单校区试点，前后端分离，模块化单体。业务角色为师生用户、业务管理员、维修人员、验收人员四类；一个账号只允许一个角色。

## 技术分层
- 前端：Vue 3 + TypeScript + Element Plus；Leaflet、ECharts 后续接入。
- 接入：Nginx + HTTPS + 同源 REST API。
- 后端：Java 21 + Spring Boot 3.5 + Spring Security。
- 数据访问：Spring JDBC；空间查询使用 PostGIS SQL。
- 数据库：PostgreSQL 17 + PostGIS；结构变更使用 Flyway。
- 文件：文件与元数据分离；上传先隔离，下载时重新检查父对象权限。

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

## 阶段边界
D0 建立工程骨架、数据库连接、PostGIS、Flyway、Session/CSRF、健康检查和 CI。D1 才实现真实账号、登录、四角色权限及对象/区域/字段授权。