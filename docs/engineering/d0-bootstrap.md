# D0 工程底座实施与验收

## 环境
JDK 21、Maven 3.9+、Node.js 22.12+、npm 10+、Docker。

## 启动顺序
1. 复制 .env.example 为 .env，设置三个不同的强随机密码。
2. docker compose up -d db。
3. 确认容器健康。
4. Git Bash 执行 bash scripts/db/migrate.sh；PowerShell 执行 .\scripts\db\migrate.ps1。
5. 根目录执行 mvn -pl backend spring-boot:run。
6. frontend 目录执行 npm install 和 npm run dev。

## 数据库账号
postgres 仅用于本地容器初始化；app_migrator 用于 Flyway DDL；app_runtime 为应用运行账号，不授予 DDL 权限。初始化脚本只在数据卷首次创建时执行。

## 验收清单
- [ ] PostGIS 容器健康且版本查询成功。
- [ ] app_migrator 与 app_runtime 角色存在。
- [ ] Flyway V1 成功，flyway_schema_history 存在。
- [ ] app_runtime 不能创建表或执行 DDL。
- [ ] GET /api/health 返回数据库和 PostGIS 版本。
- [ ] GET /api/auth/csrf 下发 XSRF-TOKEN Cookie。
- [ ] 未认证访问受保护 API 返回 401。
- [ ] 前端页面可联调后端。
- [ ] Maven verify、前端 lint、typecheck、build 通过。

## 已知边界
D0 不含真实登录、用户表、角色表或固定管理员账号。Session 空闲超时为 30 分钟；绝对有效期、登录成功后会话轮换和账号禁用时会话撤销在 D1 完整实现。当前执行环境未预装 Maven/Docker，实际构建与容器验收需在开发机或 GitHub Actions 完成。