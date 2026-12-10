# D1-1 身份认证与会话基线

## 已实现范围
- 四种且仅四种业务角色：CAMPUS_USER（师生用户）、BUSINESS_ADMIN（业务管理员）、TECHNICIAN（维修人员）、ACCEPTOR（验收人员）。
- 用户表采用单一 role_code 外键，不使用多角色叠加。
- BCrypt 密码哈希；不保存明文密码。
- 服务端 HttpSession + HttpOnly JSESSIONID Cookie。
- 登录成功后轮换 Session ID；不向 JSON 返回 Session ID。
- CSRF 保护；登录、退出等写请求必须携带 X-XSRF-TOKEN。
- 登录失败统一提示；按账号标识和来源 IP 哈希计数，15 分钟窗口内连续 5 次失败后暂时限制 15 分钟。
- 账号停用或 credential_version 变化后，旧会话在下一次受保护请求时被清除并返回 401。
- 审计事件记录认证动作与结果，不记录密码、Cookie、Session ID 或原始 IP。
- 提供一次性初始业务管理员引导：仅在用户表为空时允许启用；密码至少 12 位。初始化成功后必须关闭 bootstrap.admin.enabled 并移除环境变量。

## API
- POST /api/auth/login
- POST /api/auth/logout
- GET /api/auth/session
- GET /api/auth/csrf

## 初始业务管理员
在本地 .env 或运行环境中设置：
BOOTSTRAP_ADMIN_ENABLED=true
BOOTSTRAP_ADMIN_USERNAME=campus-admin
BOOTSTRAP_ADMIN_PASSWORD=<至少12位强随机密码>
BOOTSTRAP_ADMIN_DISPLAY_NAME=校园业务管理员

首次启动成功后立即将 BOOTSTRAP_ADMIN_ENABLED 设为 false 并删除密码环境变量。初始账号仍是 BUSINESS_ADMIN，不增加第五种角色。区域授权能力将在 D1-2 接入区域目录后完成。

## 尚未完成的 D1-2
用户管理 CRUD、受控角色变更与历史、账号启停管理 API、区域授权创建/撤销 API、对象级授权服务、字段级 DTO 裁剪，以及 S01-S10 完整安全验收。此 PR 不宣称 D1 整体完成。
