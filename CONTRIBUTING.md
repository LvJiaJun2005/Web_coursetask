# 贡献约定

从 develop 创建 feature/<scope>-<name> 或 fix/<issue> 分支，禁止直接提交 main。建议使用 Conventional Commits。

PR 必须说明关联需求、业务规则/API/权限/数据库迁移影响、本地测试命令和结果、配置密钥影响、历史数据兼容性。

已发布 Flyway 迁移不得修改或删除；变更使用新版本文件。应用运行账号不得执行 DDL。禁止提交密码、Token、Cookie、私钥、生产数据和个人敏感信息。