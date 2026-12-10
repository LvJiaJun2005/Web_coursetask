# D1-3 用户管理与角色生命周期

## 用户管理 API
- GET /api/users：分页查询；业务管理员仅能看到校园全域或自身当前授权区域内关联的用户。
- POST /api/users：创建账号，密码至少 12 位并使用 BCrypt 存储。
- PATCH /api/users/{id}：仅允许修改显示名称、邮箱和手机号；必须携带 If-Match 行版本，返回 ETag。
- POST /api/users/{id}/status-changes：显式确认后启用或停用账号。
- POST /api/users/{id}/role-changes：显式确认后替换账号唯一角色，写入 user_role_history。

## 权限规则
- 一个账号在 users.role_code 中只保存一个角色；角色变更是替换，不是叠加。
- CAMPUS_USER 账号只能由拥有 CAMPUS 全校范围的业务管理员创建或转换。
- TECHNICIAN / ACCEPTOR 账号创建时必须指定一个或多个当前授权区域，记录在 user_region_memberships。
- BUSINESS_ADMIN 账号创建时必须指定授权区域及 permissionCodes；委托权限必须是创建者当前有效权限的子集。
- 区域管理员只能管理其有效授权区域内关联的用户；校园全域管理员可管理全校用户。
- 管理员不能停用自己或自行变更自己的角色。
- 角色变化、账号停用/启用都会递增 credential_version，使旧会话在下一次请求时失效。
- 账号状态、角色、区域范围等安全字段不接受普通 PATCH 修改。

## 并发与审计
- 用户资料更新使用 If-Match / row_version 乐观并发控制；版本冲突返回 409，缺少 If-Match 返回 428。
- 角色变更保留旧角色、新角色、操作者、原因和时间。
- 状态变化、资料修改、账号创建和角色变化写入 append-only audit_events。
- API 不返回 password_hash、Session ID 或凭据版本内部信息。

## 验收范围
- 四角色账号创建及单角色替换。
- 区域管理员对授权范围外用户的查询/修改被拒绝。
- 用户资料并发更新冲突。
- 账号停用和角色替换后旧 Session 失效。
- 角色变化产生历史与审计记录。
