# D1 账号与权限增量

## 依据与角色

D1 按本项目 V1.5 开发计划、V2.1 工程设计矩阵和 OpenAPI 契约实现。本期只有四类业务角色：

| roleCode | 角色 |
|---|---|
| CAMPUS_USER | 师生用户 |
| BUSINESS_ADMIN | 业务管理员 |
| TECHNICIAN | 维修人员 |
| ACCEPTOR | 验收人员 |

一个账号只绑定一种角色；角色变更采用替换而非叠加，记录变更前后角色、操作者、时间和原因。本期不设置独立的核心系统管理员业务角色。

## 数据模型

- sys_user：唯一账号、BCrypt 密码哈希、显示名称、单一 role_id、启停状态、home_region_id、session_version。
- sys_role / sys_permission / sys_role_permission：功能级 RBAC。
- campus_region：区域树；D1 先建立全校根区域，D2 增加实际区域和边界。
- admin_region_grant：业务管理员区域授权，记录授权者、被授权者、区域、有效期、原因、父授权和撤销信息。
- sys_user_role_history：角色替换历史。
- audit_log：账号、角色和区域授权关键操作的追加式审计。

区域授权只能沿授权链向下委派：授权者必须在目标区域及有效期内拥有覆盖范围；父授权撤销后，所有后代授权立即失效。授权撤销会递增受影响账号的 session_version，使旧会话在下一次请求时失效。

## 认证与会话

- Spring Security + BCrypt + 服务端 Session。
- Session Cookie：HttpOnly；生产环境 Secure=true；SameSite=Lax。
- 空闲超时默认 30 分钟；绝对有效期默认 8 小时，均可通过环境变量调整。
- 登录成功调用 ChangeSessionIdAuthenticationStrategy 轮换 Session ID。
- 账号停用、角色变更、区域授权撤销通过 session_version 使旧会话失效。
- 登录失败按账号和客户端直连 IP 限流；不信任客户端自行提供的 X-Forwarded-For。
- 登录错误统一提示，不暴露账号是否存在。
- CSRF 使用 CookieCsrfTokenRepository，SPA 从 XSRF-TOKEN Cookie 读取并通过 X-XSRF-TOKEN 请求头提交。

## 区域、对象和字段权限

- 业务管理员有效区域由服务端递归解析授权链，客户端不能提交 regionScope。
- 师生用户仅可读取本人报告；关联工单仅返回公开进度。
- 维修人员仅能读取当前有效派单所需对象和字段。
- 验收人员仅能读取当前有效指定验收任务；不得验收本人参与维修的轮次。
- 附件下载必须先检查所属报告、工单或维修轮次的访问权限；存储键永不返回给客户端。
- role、status、ownerId、regionScope 等受保护字段由服务端维护。

## D1 验收重点

- 四角色正向与越权访问测试。
- 未登录请求 401；角色/功能权限不足 403。
- 账号启停、角色变更后旧 Session 失效。
- 登录成功前后 Session ID 轮换。
- 缺少有效 CSRF Token 的写请求被拒绝。
- 管理员不能超出自身授权链创建区域授权；撤销后旧授权立即失效。
- 师生、维修、验收角色的对象级和字段级访问矩阵测试。
