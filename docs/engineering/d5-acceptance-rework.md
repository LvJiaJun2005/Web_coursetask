# D5 专业验收、返修闭环与特殊终止

## 1. 基线与交付边界

- D4 分支基线：`bb482956f9472d583917f918f4530416990c045f058f23c31302f85ceae8fb58`
- D4 PR：[#13](https://github.com/LvJiaJun2005/Web_coursetask/pull/13)，目标 `develop`，仍需按 D4 自身验收流程处理。
- D5 分支：`feature/d5-acceptance-rework`
- D5 PR：[#14](https://github.com/LvJiaJun2005/Web_coursetask/pull/14)，Draft，堆叠在 D4 之上。
- D5 新增迁移：V18、V19。V1–V18 保持不变；V19 只替换既有 D4 派单触发函数，不改写历史迁移。
- 不修改 `main`，不部署；PR #14 不得先于 D4 PR #13 合并。

## 2. 数据模型

### 2.1 验收指派历史

`app.work_order_acceptance_assignments` 保存严格追加式的验收指派历史；`app.work_order_acceptance_current` 是每张工单唯一的当前指针。

- 指派历史行不可更新或删除；每次替换都追加新行，并通过 `supersedes_assignment_id` 串联前后关系。
- 当前指针表以 `work_order_id` 为主键，每张工单只有一个当前指针；其状态为 ACTIVE、RESOLVED、CANCELLED 或 INACTIVE。
- 指派变更只移动当前指针，不改写旧历史行；历史查询根据 supersedes 关系推导旧指派为 REPLACED。
- D3 的 `work_orders.current_acceptance_user_id` 保持原样，不被 D5 更新。
- V18 为既有工单回填原验收用户；如果历史账号已不是有效区域验收人员，保留为 INACTIVE 历史，不伪造为有效指派。
- 新工单通过数据库 AFTER INSERT 触发器自动建立初始指派和当前指针。

### 2.2 验收决定

`app.work_order_acceptance_decisions`：

- 每个维修轮次最多一条最终决定。
- 决定、检查项、意见、返修原因及幂等摘要均不可修改或删除。
- 检查表包括故障排除、结果证据、安全记录和现场恢复四项。
- 关键项不得标记不适用；不通过/不适用必须说明；拒绝验收必须至少有一项 FAIL。

### 2.3 特殊终止

`app.work_order_termination_requests`：

- 申请人必须是有区域派单权限的业务管理员。
- 审批人必须是另一名有相同区域权限的业务管理员。
- 申请内容不可修改，只允许 PENDING 单向变为 APPROVED 或 REJECTED。
- 申请时记录工单状态和版本；审批时另行记录审批时的当前状态和版本。
- 工单在申请后发生状态/版本变化时，审批人必须基于最新版本作出决定；当前状态不允许终止时不能批准，但仍可拒绝过期申请，避免待审批记录永久锁死。
- 审批通过时，同事务关闭活动派单、验收指派并将工单置为 TERMINATED。

## 3. 状态机

```text
PENDING_ACCEPTANCE
  ├─ ACCEPT ───────────────> CLOSED
  └─ REJECT ───────────────> REWORKING
                               │
                               └─ D4 重新派单
                                    ↓
                                 DISPATCHED
                                    ↓
                                 IN_PROGRESS
                                    ↓
                              PENDING_ACCEPTANCE
```

特殊终止允许的当前状态：PENDING_DISPATCH、DISPATCHED、PENDING_ACCEPTANCE、REWORKING。

**IN_PROGRESS 不允许直接申请或批准终止。** 当前 D4 没有经过定义和验证的安全中止流程，因此 D5 明确拒绝该操作，不通过绕过派单或维修状态机来终止。

## 4. 服务端接口

| 方法 | 路径 | 用途 |
|---|---|---|
| GET | `/api/acceptor/work-orders` | 当前验收人员待验收任务 |
| GET | `/api/work-orders/{id}/acceptance` | 验收详情、当前指派、维修轮次和检查项 |
| POST | `/api/work-orders/{id}/acceptance-decisions` | 验收通过或拒绝 |
| GET | `/api/work-orders/{id}/acceptance-eligible-users` | 区域内可指派验收人员 |
| GET | `/api/work-orders/{id}/acceptance-assignments` | 验收指派历史 |
| POST | `/api/work-orders/{id}/acceptance-assignments` | 变更验收责任人 |
| GET | `/api/work-orders/{id}/acceptance-decisions` | 验收决定历史 |
| POST | `/api/work-orders/{id}/termination-requests` | 发起特殊终止申请 |
| GET | `/api/work-orders/{id}/termination-requests` | 特殊终止申请历史 |
| POST | `/api/work-order-termination-requests/{id}/decisions` | 独立管理员审批 |

写操作使用 If-Match 和 Idempotency-Key；版本冲突为 409，缺少 If-Match 为 428。重复请求必须具有相同摘要。特殊终止审批使用当前工单版本，而不是申请时的历史版本；审批记录保存本次决定所依据的状态和版本。

## 5. D4 集成点

- D4 维修结果提交后，通知对象从不可变的 D3 原始验收用户字段切换为 D5 当前 ACTIVE 指派。
- 当前验收人员可以读取待验收工单的维修时间轴、安全检查记录和附件，但不能调用维修写接口。
- 拒绝验收后工单进入 REWORKING；D4 派单服务允许从 REWORKING 创建下一次派单，并按 D4 的派单撤销、接收、资质核验、安全检查、证据上传和提交流程执行。
- 返修不创建新工单；D4 维修轮次编号递增。
- 最终验收通过后工单关闭，当前验收指派转为 RESOLVED。

## 6. 测试安排

- `scripts/tests/d5-acceptance.sh`：在 D4 真实维修集成数据上运行真实浏览器验收拒绝、指派变更、第二轮派单/维修、最终验收、幂等重放、申请后工单版本变化、终止申请过期后拒绝，以及独立终止审批。
- `scripts/tests/d5-v18-upgrade.sh`：在已升级至 V17 的隔离数据库验证 V17→V18→V19；核对历史数据保持、旧的无效验收账号回填为 INACTIVE、V18 触发器/最小权限，以及 V19 的受限返修派单触发器。
- CI 工作流在 D4 真实维修集成之后显式调用一次 `D5_ACCEPTANCE_CI=1 bash scripts/tests/d5-acceptance.sh`；D4 维修 fixture 脚本只负责准备数据，不再重复调用 D5。V7→V17 存量升级链完成后，再调用 `D1_SECURITY_CI=1 bash scripts/tests/d5-v18-upgrade.sh` 验证 V17→V18→V19。
- 真实人工验收尚未执行；CI 自动化不能替代人工验收。

## 7. 当前待完成事项（更新于 2026-12-14）

1. **自动化 CI 已完成。** PR #14 最新 Run [#508](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49224709799) 的 Backend、Frontend、Database Integration 全部成功（3/3）；Run #507 的功能提交同样 3/3 通过。D5 48 项 HTTP/真实浏览器验收返修流程，以及 V17→V19 存量升级和历史数据一致性均已实际执行通过。
2. **D4 人工验收待完成。** 按 [D4 人工验收清单](d4-dispatch-repair.md#12-当前-pr-与人工验收状态2026-12-14) 核验区域授权、候选人员资质/任务量、派单历史、15 分钟强制派单确认、三次失败提醒、人工到场照片、追加式时间轴、附件对象授权和待验收状态。
3. **D5 人工验收待完成。** 核验维修人与验收人的利益冲突隔离、旧验收指派撤销后的拒绝、跨区域越权、不同管理员独立审批、审批时最新工单版本、通知失败事务回滚和浏览器证据预览。
4. **PR 代码审查待完成。** PR #13 与 PR #14 当前均为 Draft，尚无 Review 提交或 inline review thread；在人工验收和审查完成前不标记 Ready、不合并。
5. **按依赖顺序合并。** 先合并 D4 PR #13 至 `develop` 并核验合并后 CI；PR #14 当前已经以 `develop` 为目标分支，D4 合并后确认差异仅剩 D5 增量并核验完整 CI，再评估合并 D5。
6. **后续安全边界。** `IN_PROGRESS` 仍不允许特殊终止；只有建立并验证正式安全中止流程后才可扩展，不通过绕过派单/维修状态机实现。

不得将自动化 CI 通过表述为真实业务人工验收完成；不得提前合并或部署。

## 8. 本轮修复与最新验证记录（2026-12-13）

### 8.1 特殊终止审批的版本竞争处理

- 申请时的 `requested_work_order_status` 与 `requested_work_order_row_version` 保持不可变，作为申请快照。
- 审批时另存 `decided_work_order_status` 与 `decided_work_order_row_version`，记录审批事务实际锁定并检查的工单状态和版本。
- 审批接口必须使用当前工单版本（If-Match），不能要求工单仍停留在申请时的版本。
- 工单在申请后发生版本变化时，旧版本审批请求返回冲突；管理员可刷新详情后基于最新版本作出决定。
- 若当前状态已不允许终止，批准被拒绝，但独立审批人仍可拒绝过期申请，避免申请永久停留在 PENDING。
- 批准仍要求当前状态属于允许终止状态、没有进行中的维修轮次，并由不同于申请人的有效区域业务管理员审批。

### 8.2 回归测试补充

`scripts/tests/d5-acceptance.sh` 已补充以下断言：

- 特殊终止申请后，工单版本发生变化时，使用申请时版本审批应返回 409。
- 过期申请在工单完成验收后仍可由另一名管理员拒绝。
- 审批记录同时保留申请时快照与决策时状态/版本。
- 特殊终止历史 API 返回申请时状态、申请时版本、审批时状态和审批时版本。
- 管理员页面同时展示申请时与审批时工单状态/版本，便于追溯申请依据和实际审批依据。
- 相同幂等键和请求摘要可安全重放，不同决定不得复用同一幂等键。
- V18 存量升级测试检查决策快照字段的最小列级更新权限。

### 8.3 最新 PR 与 CI（更新于 2026-12-14）

- D4 PR #13：Run #432 的 Backend、Frontend、Database Integration 全部成功（3/3）；PR 仍为 Draft，人工验收待完成。
- D5 PR #14：Run #507 与最新 Run #508 的 Backend、Frontend、Database Integration 全部成功（3/3）；D5 48 项 HTTP/真实浏览器验收返修、V17→V19 存量升级和历史一致性检查通过。
- PR #13、#14 均仍为 Draft，尚无代码 Review 提交或 inline review thread；人工验收待完成。PR #14 当前目标分支已经是 `develop`，D4 合并后需检查差异并核验完整 CI。
- 当前没有合并 PR、没有部署，也没有修改 `main` 或 `develop`。Run #457–#506 是修复过程中的历史记录，不代表当前 head 的结果；合并前以 PR #14 最新 Checks 为准。

## 9. 本轮 CI 根因修复与工作流补齐（2026-12-13）

### 9.1 Backend 编译错误

- 历史 Run #457 的 Maven 编译器在 `AcceptanceService.java` 第 488 行报告 `')' expected`。
- 原因是特殊终止审批的状态保护条件中，`if`、逻辑分组、`Boolean.TRUE.equals` 与 JDBC 查询的右括号少一个。
- 已补齐括号；没有放宽特殊终止状态约束。

### 9.2 V18 对 D4 状态触发函数的回归

- V18 必须保留 D4 的维修轮次校验。原函数使用 `v_repair_round_id`，V18 重写时改成 `repair_round_id`，并出现 `s.repair_round_id=repair_round_id`，与表列同名，重新引入 PL/pgSQL 变量/列歧义。
- 同一函数还把变量命名为 `acceptance_assignment_id`，并在 `d.acceptance_assignment_id=acceptance_assignment_id` 中使用，存在相同歧义。
- 已分别改为 `v_repair_round_id` 与 `v_acceptance_assignment_id`，保持原有状态分支与条件不变；D4-3 schema 检查和 D5 V17→V18 升级测试均增加对应断言，防止回归。

### 9.3 CI 工作流补齐

- 在 D4 维修集成之后增加 `D5_ACCEPTANCE_CI=1 bash scripts/tests/d5-acceptance.sh`，执行真实 API 与 Playwright 浏览器验收/返修/独立终止审批。
- 在 V7→V17 存量升级链之后增加 `D1_SECURITY_CI=1 bash scripts/tests/d5-v18-upgrade.sh`，验证已有业务数据从 V17 升级到 V18 时保持不变，并检查历史指派回填、触发器和运行账号最小权限。
- 历史 Run #457：Backend 编译失败、Database Integration 的 D4-3 schema 检查失败、Frontend 通过。修复后完整 CI 尚待执行。

CI 增加了并发组 `CI-PR-14`，同一 PR 有新提交时会取消旧运行，避免唯一 self-hosted Runner 被历史提交的排队任务占满。

本轮未合并 PR、未部署，也未修改 `main` 或 `develop`.

## 10. 本轮补充修复与验收边界（2026-12-14）

### 10.1 D5 集成测试只执行一次

- D4 维修集成负责建立一条真实的 `PENDING_ACCEPTANCE` 维修 fixture。
- GitHub Actions 在 D4 维修集成步骤结束后单独调用 `d5-acceptance.sh`。
- 已从 `d4-repair.sh` 移除对 D5 脚本的隐式调用，避免工作流随后再次执行 D5，造成同一组幂等键、工单状态和审批数据被重复使用。
- V17→V18 存量升级仍在独立隔离数据库步骤执行，不与 D5 API/浏览器测试混为一谈。

### 10.2 特殊终止历史快照完整性

- 特殊终止申请历史 API 现在同时返回 `requestedStatus`、`requestedWorkOrderRowVersion`、`decidedWorkOrderStatus` 和 `decidedWorkOrderRowVersion`。
- 管理员界面展示申请时与审批时的状态/版本，便于追溯申请依据和实际审批依据。
- 数据库仍保留申请时快照和审批时快照的不可变约束；接口与界面仅补充读取和展示，不改变审批状态机。

### 10.3 最新验证状态

- 历史 Run #457 的 Java 编译错误、V18 D4 状态触发函数变量名回归，以及 Run #490 的 requestTermination 多余右括号均已修复。Run #495 的 Backend/Frontend 通过，但 Database Integration 在 D5 权限预检处失败；D5 浏览器/API 与 V17→V18 存量升级测试尚未执行。
- 当前提交修正 D5 权限预检中的列级 INSERT 断言；新的完整 CI 尚待结果。必须等待 Backend、Frontend、Database Integration 全部成功，再进行人工验收和合并评估。
- PR #13 仍须先于 PR #14 合并；本轮没有合并 PR、没有部署，也没有修改 `main` 或 `develop`。


### 10.4 第二处 Java 语法问题

- Run #490 的 Backend 在 `AcceptanceService.java` 第 423 行报告 `illegal start of expression`。
- 原因是 `requestTermination()` 的 `Boolean.TRUE.equals(jdbc.query(...))` 条件比所需多一个右括号。
- 已删除多余右括号，保留“存在进行中的维修轮次时拒绝特殊终止申请”的业务约束。
- 本次修复提交后的 Backend、Frontend、Database Integration 必须重新完整执行；Run #490 不作为修复后通过证据。


### 10.5 验收决策的最小权限行锁修复（2026-12-14）

- Run #494 的后端日志确认，验收决定接口返回 HTTP 500 的根因是 PostgreSQL 报告 `permission denied for table work_order_acceptance_assignments`，调用位置为 `AcceptanceService.activeAssignment()`。
- D5 有意只向 `app_runtime` 授予验收指派历史表的 SELECT/INSERT 权限，禁止 UPDATE/DELETE，以维持追加式历史。
- `activeAssignment()` 与 `currentAssignment()` 原先使用 `FOR UPDATE OF c,a`，同时尝试锁定可变的当前指针和不可变的历史指派行；PostgreSQL 对被 `FOR UPDATE` 锁定的历史表还要求 UPDATE 权限，与最小权限设计冲突。
- 已将两个查询调整为只锁定当前指针 `c`。历史指派行保持不可修改，通过当前指针行锁串行化验收决策与人员变更，不授予历史表 UPDATE 权限。
- D5 专项脚本增加运行账号 SELECT、指定列 INSERT 可用且 UPDATE/DELETE 不可用的显式权限断言；`activeAssignment()` 与 `currentAssignment()` 仅锁定可变当前指针 `c`，不锁定追加式历史表 `a`。Run #495 的 D5 预检因使用表级 `has_table_privilege(..., 'INSERT')` 误检列级授权而退出，业务浏览器测试尚未开始。当前提交将断言改为 `has_any_column_privilege` 和逐列 `has_column_privilege`，并让断言失败输出具体说明。


### 10.6 D5 列级 INSERT 权限断言修正（2026-12-14）

- Run #495 的 Backend 24 项单元测试、Frontend 以及 D1/D2/D3/D4 集成测试均通过；Database Integration 在 D5 脚本最初的权限预检处以退出码 1 结束，尚未运行 D5 浏览器/API 测试，也未运行 V17→V18 存量升级测试。
- V18 对 `work_order_acceptance_assignments` 的 INSERT 是列级授权，不是整表 INSERT。PostgreSQL 的 `has_table_privilege` 检查表级 ACL；列级授权应使用 `has_column_privilege`，检查至少一个列授权可用可用 `has_any_column_privilege`。参见 PostgreSQL 官方文档：https://www.postgresql.org/docs/current/functions-info.html。
- 已将 D5 预检改为：验证 SELECT 表级权限；验证八个服务写入列均有 INSERT 权限；验证存在列级 INSERT；验证不存在表级 INSERT、UPDATE 和 DELETE 权限。
- 新增 `assert_sql` 辅助函数，权限断言失败时会输出预期值、实际值和具体检查说明，避免 `set -e` 使失败表现为无诊断的退出码 1。
- 本轮只修正测试表达，不扩大数据库授权、不修改 V18 迁移权限，不放宽追加式历史表的不可变约束。下一轮 CI 必须继续验证 D5 拒绝验收、指派变更、第二轮维修、最终验收、双管理员特殊终止以及 V17→V18 存量升级。


## 10. V19：受限返修派单状态转换修复（2026-12-14）

### 10.1 Run #502 根因

- Run #502 的 Backend、Frontend 通过；Database Integration 中 D1/D2/D3/D4 全部通过，D5 首轮浏览器拒绝验收也通过。
- 第二轮返修派单调用 `POST /api/work-orders/{id}/assignments` 时，D5 工单已处于 `REWORKING`。现有 V10 `app.protect_work_order_assignment()` 只允许在 `DISPATCHED` 状态解决指派；V10 `app.validate_work_order_assignment_insert()` 也只允许 `PENDING_DISPATCH/DISPATCHED`。因此 D5 服务在撤销上一轮已接单维修人员并创建下一轮指派时被数据库拒绝。
- 这是数据库状态机与 D5 返修业务状态之间的缺口，不是应当通过把测试期望改为 500 来规避的问题。

### 10.2 V19 修复边界

- 不修改 V10 或 V18；新增 V19 替换两个既有触发函数。
- 在 `REWORKING` 状态下，仅允许撤销上一轮已接单（`ACCEPTED`）的当前维修人员指派，并要求最新维修轮次状态为 `REWORK_REQUIRED`、维修人员与工单当前维修人员一致。
- 在 `REWORKING` 状态下创建下一轮指派，必须同时满足：最新轮次为 `REWORK_REQUIRED`；上一轮当前维修人员指派已由同一管理员在当前事务撤销；存在同事务 `ASSIGNMENT_REVOKED` 追加事件且 `reworkDispatch=true`。
- 既有管理员区域权限、维修人员区域/资质校验、唯一有效指派、指派编号顺序、事件审计和事务原子性均保留。普通 D4 拒绝、超时、撤销和 DISPATCHED 改派规则不放宽。

### 10.3 回归测试

- D5 集成脚本检查两个触发函数的窄化条件，并通过负向事务探针验证：没有匹配撤销事件时，即使尝试在同一事务撤销旧指派，也不能插入下一轮指派。
- 存量升级脚本验证 V17→V18→V19，比较 V19 前后工单、维修指派、维修轮次、验收决定、事件和通知历史摘要不变，并检查两个触发函数定义。
- 最新 Run #502 不作为 V19 修复通过证据；必须以新提交的 Backend、Frontend、Database Integration 全部成功为准。人工验收仍单独待办。


## 11. Run #503：存量升级测试脚本修正（2026-12-14）

- Run #503 的 Backend、Frontend 通过；Database Integration 的 D1/D2/D3/D4 与 D5 完整浏览器/API返修流程通过，说明 V19 受限返修派单路径已通过真实集成测试。
- 失败发生在 V7→V17 存量升级链的 `scripts/tests/d4-v13-upgrade.sh` 快照函数：`fault_category_qualification_requirements` 使用复合主键 `(set_id, qualification_id)`，没有 `id` 列，脚本却使用 `ORDER BY id`。相同快照在迁移前后执行，因此日志出现两次 `column "id" does not exist`。
- 此前 `snapshot()` 在命令替换中执行，Bash 未继承 `errexit`，导致查询错误未终止快照，形成不可靠的升级验证。已启用 `shopt -s inherit_errexit`，使快照查询失败立即终止测试；并将排序键改为复合主键 `set_id, qualification_id`。
- V17→V19 存量升级步骤因前置链失败而被跳过；新提交必须重新跑完整 CI，不能将 Run #503 记为 3/3 通过。


## 12. Run #504：Flyway 宿主机连接诊断与预检（2026-12-14）

- Run #504 的 Backend、Frontend 通过；Database Integration 在初始 Flyway 迁移阶段失败，错误为 SQL State `08001`、`EOFException`，连接 URL 为 `jdbc:postgresql://localhost:55432/campus_ops_db`。
- PostgreSQL 容器启动成功，容器内部 `pg_isready` 返回 accepting connections；但原 CI 只验证了容器内部健康，没有验证宿主机通过 Compose 发布端口的 TCP 和认证 SQL 连接。
- CI 新增宿主机侧预检：通过 `127.0.0.1:$POSTGRES_PORT` 执行 `pg_isready` 和带密码的 `SELECT 1`；失败时输出 Compose 端口映射、容器状态和最近 100 行数据库日志。
- 新增 `MIGRATION_DB_HOST=127.0.0.1`，`scripts/db/migrate.sh` 和 V17→V19 存量升级脚本的 Flyway JDBC URL 优先使用该变量。应用数据源仍使用 `DB_HOST=localhost`，不改变应用运行配置；psql 仍按原配置执行。
- 这是一项连接路径诊断与确定性改进，不把 Run #504 的 EOF 直接断言为 IPv6 根因。修复后的 Backend、Frontend、Database Integration 仍需完整重跑；人工验收继续单独待办。


## 13. Run #505：V17→V19 存量升级版本判断修正（2026-12-14）

- Run #505 的 Backend、Frontend 通过；宿主机 PostgreSQL IPv4 连接预检、Flyway 初始迁移、Spring Boot 认证/会话生命周期、D1/D2/D3/D4 集成以及 D5 真实浏览器/API 验收返修均通过。D5 脚本报告 48 项 HTTP 检查通过，覆盖拒绝验收、追加式指派/决定历史、第二轮派单维修、最终验收和双管理员特殊终止。
- V7→V17 存量升级链的 Flyway 迁移和每一阶段断言均执行成功，包括 V14→V15、V15→V16、V16→V17；D4 V16→V17 脚本最后输出 populated upgrade passed。
- 随后 D4 V17 脚本调用 D5 V17→V19 存量升级脚本。该脚本在执行 V18 迁移之前，以 `SELECT max(version)` 检查当前版本。Flyway `version` 字段是文本类型，`max(version)` 按字符串排序，不能可靠表示数值最高版本；因此 V17 前置断言错误退出，V18/V19 未执行。
- 已将前置与后置检查分别改为 `max(version::integer)`，并在版本不匹配时输出期望/实际版本。未放宽迁移目标或数据历史校验。
- Run #505 整体仍为 2/3 Job 通过；本次修复提交后的 CI 必须实际执行并通过 V17→V18→V19、迁移前后业务历史摘要一致性、触发器与最小权限检查。人工验收仍单独待办。


## 14. Run #506：V17→V19 存量升级步骤重复调用修正（2026-12-14）

- Run #506 的 Backend、Frontend 均通过。Database Integration 已通过认证/Session 生命周期、D1/D2/D3/D4 集成，以及 D5 48 项 HTTP/真实浏览器验收返修测试；D5 覆盖拒绝验收、追加式指派与决定历史、第二轮派单和维修、最终验收及双管理员特殊终止。
- V7→V17 存量升级链及各版本断言通过；随后 D5 V17→V19 脚本第一次执行成功，V18、V19 迁移均应用成功，工单、指派、维修轮次、验收决定、事件和通知历史摘要保持不变。
- 失败发生在同一个 Database Integration Job 随后的第二次 D5 脚本调用：前一次已经将同一隔离数据库升级至 V19，第二次仍要求当前版本必须为 V17，因此正确地以“found V19”退出。这不是 V18/V19 迁移失败，也不是业务数据校验失败。
- 根因是调用链重复：`scripts/tests/d4-v17-upgrade.sh` 在验证 D4 V16→V17 后又调用 `d5-v18-upgrade.sh`，而 `.github/workflows/ci.yml` 已有独立的“Verify populated V17 to V19 upgrade chain”步骤。
- 已移除 D4 脚本中的嵌套 D5 调用，并增加 D4 脚本结束时的 V17 版本断言；工作流仍保留独立 D5 step，使完整存量升级顺序明确为：D4 链止于 V17 → D5 链从 V17 升至 V19。
- 修复后的完整 CI 尚待执行；PR #14 仍为 Draft，不合并、不部署。人工验收仍单独待办。


## 15. Run #507：D5 完整 CI 验收通过（2026-12-14）

- CI [Run #507](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49223143354) 对提交 `baf77c9285dd30681bb09cf361164d869feb8bb1fd36cd0e7565f3dd2d5a7c4c` 完成全部 3 个 Job：Backend、Frontend、Database Integration 均成功。
- Backend：`mvn -B -pl backend verify` 成功，24 项测试无失败、无错误。
- Frontend：依赖安装、ESLint、TypeScript 类型检查、Vite 构建、Chromium 安装和 Playwright 浏览器 UI 测试全部通过。
- Database Integration：PostGIS 启动、宿主机连接预检、Flyway 初始迁移、运行账号最小权限、D2-3/D4-1/D4-2/D4-3 schema 检查、认证与 Session 生命周期全部通过。
- D5 真实集成测试通过：48 项 HTTP 检查及真实浏览器验收拒绝、追加式指派/决定历史、第二轮派单和维修、最终验收、独立双管理员特殊终止审批。
- 存量升级链通过：V3→V4、V4→V5、V5→V6、V6→V7、V7→V17，以及独立 V17→V18→V19；D5 迁移后工单、维修指派、维修轮次、验收决定、事件和通知历史摘要保持一致。D4 升级脚本停在 V17，D5 升级脚本只执行一次。
- 当前自动化 CI 已达到 3/3 通过，但 PR #14 仍为 Draft 并堆叠在 PR #13 之上；PR #13 仍未合并。真实业务人工验收、PR 代码审查和按 D4→D5 顺序合并仍未完成。本次不修改 `main`、不合并 PR、不部署。


## 16. Run #508：最新提交的完整 CI 复核（2026-12-14）

- CI [Run #508](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49224709799) 对当前 PR #14 head `5afcc629a3bfc36402734a8a7eb296f34c4ca774e842a7ba5f12b5eb5b177f94` 完成 Backend、Frontend、Database Integration 3/3 成功。
- Database Integration 的实际步骤包含：PostGIS 启动与宿主机连接预检、Flyway 迁移、运行账号权限、D2/D4 schema、认证/Session 生命周期、V3→V17 存量升级链、V17→V19 存量升级链。
- D5 专项脚本实际执行并通过：48 项 HTTP 检查、浏览器验收拒绝、追加式验收指派/决定历史、第二轮返修派单和维修、最终验收、独立双管理员特殊终止审批。
- V17→V19 迁移后，既有工单、指派、维修轮次、验收决定、事件和通知历史摘要保持一致；V18/V19 触发器与最小权限检查通过。
- Run #508 是当前 PR head 的完整 CI 证据；PR #14 仍为 Draft，D4/D5 人工业务验收和 PR 代码审查仍待完成。没有合并 PR、没有部署、没有修改 `main`。


## 17. Run #509：D5 最新 head 自动化复核（2026-12-14）

- D5 PR #14 当前 head 对应 CI [Run #509](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49236569349)，Backend、Frontend、Database Integration 全部成功（3/3）。
- 该运行再次确认 D5 24 项后端测试、前端 Lint/TypeScript/Build/Playwright、D1–D4 回归、D5 验收返修真实浏览器/API流程，以及 V17→V19 存量升级链通过。
- PR #14 仍为 Draft，尚未合并；人工业务验收和 PR 代码审查仍待完成。D6 PR #15 以该 D5 head 为堆叠基线，不应先于 D4/D5 合并。


## 17. 2026-12-15 D3/D5 当前验收指针同步

- D5 更换验收人员后，work_order_acceptance_current 与追加式指派历史是当前验收人的唯一权威来源；D3 的 work_orders.current_acceptance_user_id 仅保留原始验收人员快照，不应继续作为当前展示值。
- 已修复 WorkOrderService.list 和工单详情查询：通过当前指针关联验收指派记录，列表与详情均返回当前验收人员 ID/姓名；原始 D3 字段保持不变，未修改历史迁移。
- scripts/tests/d5-acceptance.sh 在更换验收人员后新增跨阶段断言，检查工单列表和详情均显示第二位验收人员。
- 该修复已同步到 D5、D6、D7 累计分支；D5 当前 head 已由 Run #691 完成 3/3 CI 复核，人工验收仍单独待办。


## 18. 2026-12-16 最新 D5 head 自动化复核

- D5 PR #14 当前代码 head `18d7d75104fc5fbd268e3ed6a117395a98c53cb614117438ca215db86e0dbaea` 对应 [Run #691](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49564871542)，Backend、Frontend、Database Integration 3/3 全部成功。
- Database Integration 通过 D4-1、D4-2（40 项 HTTP）、D4-3（49 项 HTTP）回归；D5 50 项 HTTP/真实浏览器流程通过，覆盖拒绝验收、追加式指派/决定历史、第二轮派单维修、最终验收及独立双管理员特殊终止审批。
- V3→V17 与 V17→V19 存量升级链通过，迁移前后工单、派单、维修轮次、验收决定、事件和通知历史保持一致。
- PR #14 仍为 Draft，尚未合并；D4/D5 真实业务人工验收和 PR 代码审查仍待完成。

### 后续修正：管理员返修派单 UI
- 工单进入 `REWORKING` 后，工单详情显示派单面板，要求返修派单原因，允许重新选择原维修人员，但仍校验服务区域及必需资质。
- D5 真实浏览器集成测试在验收拒绝后、数据库防绕过和验收指派检查完成后，从管理员工单页面提交同一维修人员的返修派单；后续继续验证旧派单撤销、第二轮维修、最终验收。新测试尚需最新 CI 运行。

### 2026-12-16 返修派单浏览器回归定位与修正

- 当前 D4 Run #723 已通过 Backend、Frontend、Database Integration；D5 Run #724、D6 Run #725、D7 Run #722 均为 2/3，同样在 D5 返修派单浏览器场景失败：验收拒绝已经成功，但精确标签定位不到原维修人员选项，后续测试未完成。
- 原下拉框的隐式 HTML 标签同时包含选项文本，Playwright 精确 `getByLabel('维修人员')` 会受动态候选文本影响。因此为下拉框增加稳定且与可见标签一致的无障碍名称。
- 增强真实浏览器测试：进入工单详情时捕获实际候选接口响应，要求返回 200、工单状态为 REWORKING、原维修人员在该工单绑定的 V2 资质要求快照下为 NOT_REQUIRED（必需项为 0）；随后仍通过可见下拉框选择原维修人员、填写返修原因、提交派单，要求 HTTP 201。D4 独立资格测试仍验证 MATCHED 与 MISSING；现有数据库历史、旧派单撤销、第二轮维修、最终验收等断言保持不变。
- 本次不调整任何业务权限、资质约束、数据库迁移或测试通过条件；当前修复尚待新的完整 CI，人工验收继续单独待办。
