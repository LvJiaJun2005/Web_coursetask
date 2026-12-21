# D1-4 前端身份认证与管理界面

基线为 develop 的 D1-1、D1-2、D1-3；本增量不修改后端、数据库迁移或权限规则。

- Vue Router 提供四种角色工作台，以及业务管理员的用户管理与区域授权入口。菜单、路由只是 UI 引导，不是权限认证。
- 统一同源 /api 请求；服务端 HttpOnly Session Cookie 管理身份，写请求使用 XSRF-TOKEN Cookie 对应请求头。不在 localStorage/sessionStorage 存储认证信息；密码提交后清除。
- 页面初始化读取 /auth/session，受保护 API 的 401 清除客户端身份并跳转登录；403 不等同于注销；网络故障或退出未获确认时明确提示，不虚报退出。
- 用户管理调用已合入的 /users API，支持分页、区域 ID 筛选、创建、资料修改（If-Match）、角色替换和启停；角色/状态变更需要原因及明确确认。
- 区域授权调用 /admin/region-grants，支持列表、新增、撤销、有效期及原因。无区域目录查询接口，使用明确 ID；权限代码必须显式输入，避免后端空数组默认委托全部权限。系统初始全校授权不提供前端撤销入口。
- 后端返回 403/404/409/428/429 分别提示；不以客户端判断代替授权。
- 后端尚无普通用户本人资料查询接口、区域目录/权限目录查询接口；联系方式清空亦无后端支持，暂不伪造。D1-5 和 D2 不属于本轮。
- 安全审查保留项：现有后端可能存在区域与权限分别聚合、派生授权撤销、跨区域账号管理等边界问题，未在 D1-4 改动；不以本轮 UI 通过证明 D1-5 已验收。

## 验证
frontend: npm install; npx playwright install chromium; npm test; npm run lint; npm run typecheck; npm run build.
真实联调由 CI 的 database-integration job 启动临时 PostgreSQL/PostGIS、Flyway、Spring Boot，随后以浏览器访问 Vite 同源代理。npm run test:integration 需 CI 临时账号和 REGION_ID、OUTSIDER_ID 环境变量。不用于生产环境。
