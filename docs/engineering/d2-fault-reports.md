# D2-3 故障分类与故障报告 — 开发准备基线

状态：D2-3 开发基线。V1–V6 已合入 develop，D2-2 完整 CI 已通过；本文件用于约束本阶段实现，不表示 D2-3 已完成。

## 来源与边界
依据可读取的 V1.5 计划书 4.1.2、4.2.1–4.2.3、BR-27/29/31–36，V2.1 对象级、功能及字段权限矩阵、API 17–21 和页面清单；本轮明确要求全局/区域分类版本映射。完整 V2.0 及独立字段级数据字典原件未重新定位。原全平台 D04 中已确认的全局一级/二级、区域三级和唯一全局映射约定只取本阶段所需部分，不整体搬入城市版规则系统。以下新增字段名、阈值和接口是课程版工程落实方案，而非声称原文逐字一致。
不创建附件、重复候选、合并、工单、派单、验收、区域拆并、数据清理；不修改 V1–V6、认证核心或 main。

## 数据字典与不变量
- 全局故障分类身份：id、code、parent_id、level（1–2）、current_version；编码和层级身份长期不变，不物理删除。全局版本记录名称、严重程度参考、启停、操作者、原因、生效时间；发布只追加。
- 区域故障分类身份：id、region_id、code、parent_id、level（1–3）、current_version；同一区域编码唯一，父节点不得跨区，禁止循环及重挂。区域版本引用确切的一个全局一级/二级分类版本；多对一允许，旧映射不可覆盖。新版本只能映射当前启用的全局版本。分类启停不改写历史，禁用全局或区域父节点前须处理仍启用的依赖节点。课程版不引入通用规则发布平台。
- 分类选择：有效区域三级树提供可用叶子；未配置区域分类的区域可使用全局分类，作为课程版低风险默认，不伪造区域映射。若区域已配置可用分类，选择区域分类并固定其映射版本。分类启停、区域目录变更后重新验证新报告，旧报告仍保留原始分类/映射版本。
- 报告身份：id、report_no（数据库序列唯一）、reporter_user_id、submitted_at、observed_at、原始区域、设施/设施类型（可空组合）、原始故障分类版本、对应全局版本、文字位置、具体部件（可选）、description。原始内容仅插入，不覆盖；当前设施、当前区域、核实分类、状态及 row_version 单独维护。报告初始状态由服务端确定。
- 报告状态：PENDING_FACILITY_VERIFICATION、PENDING_REVIEW、UNDER_REVIEW、REJECTED；已关联工单为未来 D3 状态，D2-3 无入口或伪造成功。正常报告仅选择公开且在用设施，所属区域由设施档案推导；设施缺失或坐标未核实仍允许业务上报。无法选择设施时提供公开末级区域、设施类型、文字位置、分类、描述与发现时间。未实现附件时文字事实足以暂存，不能声称证据上传已完成。
- 补充表：report_id、actor_id、content、created_at；本人仅在待审核、审核中（及待设施核实时补充文字事实）追加，不编辑原始记录。
- 审核记录：report_id、actor_id、decision、old_status、new_status、reason、internal_note、公开驳回原因、before/after 当前核实字段及 created_at；追加、不可覆盖。开始审核、同区域设施核实、驳回为本阶段动作。核实必须校验目标设施在用及区域、类别；跨区纠正、完成工单关联、审核通过即处置均留后续。不存在 D2-3 可直接“结单”的入口。

## 权限及响应
- 仅 CAMPUS_USER 可提交，reporter_user_id 从 Session 获得；不允许客户端指定编号、状态、提交时间、操作者或任意授权范围。
- 用户仅读取本人报告与公开审核进度、驳回原因、本人补充记录；不返回内部意见、其他用户资料、管理员联系方式。管理员 REPORT_READ / REPORT_REVIEW 按具体权限及原始/当前区域校验；查询、总数、详情、历史一致，跨区统一 404。审核每次重新校验权限和状态；不能因前端菜单可见就授予权限。维修、验收角色在关联任务出现前不开放任何报告对象。
- 全局分类维护须全校 FAULT_CATEGORY_MANAGE，区域维护须目标区域 FAULT_CATEGORY_MANAGE；公开字典只显示用于上报的有效编码、名称和版本，不含操作者或内部原因。公共区域选择仅末级公开名称和 ID，不返回边界或管理授权。
- 使用现有 D1-5 的服务端 Session/CSRF、具体动作与区域联合授权、事务锁、最小 DTO、参数绑定、审计；新区域权限不自动扩张。写操作 If-Match 与 Idempotency-Key 绑定请求摘要，版本冲突 409、缺版本 428、角色拒绝 403、对象不可见 404。文字限制与 Vue 文本渲染，不插入 HTML。附件相关安全验收在 D2-4，不宣称此阶段完成。

## REST 与页面
GET /api/fault-categories?regionId=（公开有效选项）；管理员全局/区域分类查询、新建及版本发布接口；GET /api/report-options/regions（公开末级区域选项）。
POST /api/fault-reports；GET /api/fault-reports 分页；GET /api/fault-reports/{id}；POST /api/fault-reports/{id}/supplements；POST /api/fault-reports/{id}/reviews。审核记录与响应 DTO 依据不同角色裁剪。
Vue /user/reports/new、/user/reports、/user/reports/:id、/admin/reports、/admin/fault-categories。先文本流程及受权目录；地图选点、图片上传、工单公开进度后续接入。

## 待执行验收用例（不是通过记录）
| ID | 场景 | 预期 |
|---|---|---|
| D23-01 | 全局两级、区域三级分类创建与合法映射 | 新版本固定一个全局版本；历史映射保留 |
| D23-02 | 多个区域分类映射同一个全局版本 | 正常，独立历史 |
| D23-03 | 跨区域父节点、错误层级、无效/已停用映射 | 拒绝且不写入 |
| D23-04 | 区域管理员在区内维护/跨区维护/全局维护 | 区内允许，其余拒绝 |
| D23-05 | 发布新分类版本后查历史报告 | 原始版本未改写 |
| D23-06 | 正常设施报告、缺失坐标设施报告 | 均可上报；区域由服务端确定 |
| D23-07 | 待核实报告提交与同区域核实 | 保留原始字段，追加审核 |
| D23-08 | 私有、停用、退役设施或伪造归属 | 拒绝；不透露不可见档案 |
| D23-09 | 同一请求并发重试/不同请求复用键 | 单一报告/409 |
| D23-10 | 本人列表、详情、补充与他人对象 | 本人允许、他人404 |
| D23-11 | 管理员区内查询、开始审核、驳回 | 允许；完整历史 |
| D23-12 | 跨区审核、撤销授权后再次访问 | 404或403；无写入 |
| D23-13 | 驳回后本人查看 | 仅公开原因，不含内部意见 |
| D23-14 | 维修、验收人员猜测报告ID或发起审核 | 拒绝；无对应任务授权 |
| D23-15 | 审核版本冲突、重复审核、缺CSRF | 409/403/428；历史无重复 |
| D23-16 | 未实现工单接口或直接设置已关联 | 拒绝；无虚假状态 |
| D23-17 | 普通账号尝试修改/删除原始报告与分类历史 | API拒绝；数据库运行权限限制 |
| D23-18 | Vue 真实登录、提交、本人查询、管理员审核与驳回展示 | 端到端通过后才记录验收 |
| D23-19 | V6模拟存量升级到下一迁移 | 已有账号、授权、设施与导入历史保留 |

## 字段级设计补充（待开发）
为保留已确认的父分类版本链，分类身份的 parent_id 只承担稳定树关系，分类版本另保存 parent_category_version_id（根版本为空）；父版本所属身份必须等于该分类的稳定父节点。历史展示按父版本链，不按当前名称拼接。区域版本的 global_category_version_id 固定全局版本；同时可由该版本反查稳定全局分类 ID，禁止多个映射及将区域版本当作全局映射目标。

| 实体/字段 | 类型与约束 | 业务含义 |
|---|---|---|
| 全局分类身份 code / parent_id | varchar(64) UNIQUE / FK；根 level=1；子 level=2 | 稳定分类；不复用编码 |
| 全局分类版本 category_id / version_no | FK / 正整数；联合唯一 | 新版本追加，当前指针不改变历史 |
| 区域分类身份 region_id / code / parent_id | FK / varchar(64) / 同区域父 FK；区域+编码唯一 | 稳定区域分类 |
| 区域分类版本 category_id / version_no / global_category_version_id | 联合唯一；全局版本非空 FK | 每个有效区域版本唯一映射全局一级或二级 |
| 分类版本 parent_category_version_id | 同身份父链 FK | 固定历史树路径；禁止跨区及循环 |
| fault_reports id / report_no / reporter_user_id | PK / UNIQUE / FK | 只由后端生成、不可覆盖 |
| fault_reports submitted_at / observed_at | timestamptz；observed_at 不晚于提交时间允许的时钟误差 | 原始时间事实 |
| 原始 facility_id / facility_type_id / region_id | 可空设施、有效区域 FK；未知设施时类型与文字位置必填 | 原始上报快照 |
| 原始 fault_category_version_id / global_category_version_id | 固定引用确切版本，含全局映射 | 不随分类调整重写 |
| 当前 verified_facility_id / region_id / category_version_id | 受控核实值，另存原始字段 | 仅通过审核动作变化 |
| report status / row_version | 枚举 / 非负版本 | 状态机与并发检查 |
| supplement report_id / actor_id / content / created_at | FK / FK / 受限非空文本 / timestamptz | 追加本人补充 |
| review report_id / actor_id / decision / before / after | FK / FK / 枚举 / JSON或明确前后字段 | 审核证据；公开驳回原因与内部意见分别保存 |

建议数据库约束与服务层双重检查：全局/区域分类分别维护版本和当前版本外键；版本表只授予运行账号 INSERT/SELECT；禁止物理删除稳定身份和报告；原始报告列不可被普通 UPDATE 改写（拆为事实表与当前状态表或列级限制）。所有新增字段通过V7 Flyway 增量实现，编号以已合并 develop 为准。

## DTO 与状态转换细化
- CreateReport：facilityId（正常报告）、regionId 和 facilityCategoryId（待核实报告）、faultCategoryVersionId、observedAt、description、locationText、componentText。正常报告不信任客户端区域，其他原始值由 Session/服务端目录推导；用户不可赋值 reportNo/reporterId/status/rowVersion/internalNote。
- Review：decision、reason、internalNote、publicRejectReason、verifiedFacilityId（仅设施核实动作）；If-Match + Idempotency-Key。BEGIN_REVIEW：PENDING_REVIEW→UNDER_REVIEW；VERIFY_FACILITY：PENDING_FACILITY_VERIFICATION→PENDING_REVIEW；REJECT：允许三个未结状态→REJECTED，公开原因必填。驳回终态不重开；新提交产生新报告。D3 才接入原子工单关联。
- Supplement：content；仅本人及未结状态追加，采用幂等键，禁止用补充修改原始事实或改变状态。
- 公共读取响应不含内部意见、审核人账号、授权范围、设施内部备注等；管理员响应仅在当前授权范围内提供业务所需历史。公开分类选项不得返回内部审计字段。
- 正常报告的设施有效性在提交事务中检查；故障报告所引用设施以后停用、退役或移动不影响原始历史。后续工单创建时须再次检查有效设施及区域（D3 验收）。


## 11. D2-3 实现对齐记录（2026-12-11）

本节将已落地代码与本设计基线对齐；CI 全部通过前，不代表 D2-3 已完成或允许合并。

### 11.1 已实现的 API 路由

| 用途 | 方法 | 路由 |
|---|---|---|
| 获取分类选项（区域优先，无区域分类时使用全局分类） | GET | `/api/fault-categories?regionId={id}` |
| 获取可上报末级区域 | GET | `/api/report-options/regions` |
| 全局分类列表 | GET | `/api/admin/fault-categories/global` |
| 新建全局分类 | POST | `/api/admin/fault-categories/global` |
| 发布全局分类新版本 | POST | `/api/admin/fault-categories/global/{id}/versions` |
| 区域分类列表 | GET | `/api/admin/regions/{regionId}/fault-categories` |
| 新建区域分类 | POST | `/api/admin/regions/{regionId}/fault-categories` |
| 发布区域分类新版本 | POST | `/api/admin/regions/{regionId}/fault-categories/{id}/versions` |
| 提交故障报告 | POST | `/api/fault-reports` |
| 查询本人报告 / 授权区域报告 | GET | `/api/fault-reports` |
| 查询报告详情 | GET | `/api/fault-reports/{id}` |
| 追加报告补充 | POST | `/api/fault-reports/{id}/supplements` |
| 执行审核状态迁移 | POST | `/api/fault-reports/{id}/reviews` |

创建分类与报告、追加补充、执行审核均使用 `Idempotency-Key`；发布分类版本和审核状态迁移使用 `If-Match`。版本不匹配返回冲突，缺少必要版本前置条件返回预条件错误。

### 11.2 DTO 与数据库快照字段

- 全局分类创建显式传入 `root`；子分类传入 `parentId`。
- 区域分类创建显式传入 `root`，并传入唯一的 `globalCategoryVersionId`；多个区域分类允许映射同一个全局版本。
- 故障报告使用 `globalCategoryVersionId` 或 `regionCategoryVersionId` 二选一；服务端根据所选设施或区域核验映射关系。
- 数据库保存 `original_global_category_version_id` 与 `original_region_category_version_id`，提交后不随分类目录更新而改写。
- `fault_report_idempotency`、`fault_report_supplements` 与 `fault_report_reviews` 保存幂等摘要和追加式记录。

全局分类管理要求全校范围的 `FAULT_CATEGORY_MANAGE` 授权；区域分类管理要求目标区域的同一权限。仅持有区域授权的业务管理员不能读取或修改全局分类。该边界由服务端授权查询执行，不以页面菜单或客户端传入的区域 ID 作为授权依据。

### 11.3 状态机与数据库防护

报告状态迁移为：

`PENDING_FACILITY_VERIFICATION → PENDING_REVIEW → UNDER_REVIEW → REJECTED`

允许在待核实、待审核或审核中阶段按规则驳回；不允许从终态恢复。数据库触发器校验初始状态、状态迁移、版本递增、设施核实范围，并要求每次状态变化在同一事务中写入审核历史。分类当前版本指针只能递增到已存在且状态一致的新版本；父分类存在有效子分类时不能直接停用。

### 11.4 页面入口

- 普通用户：`/user/reports`，支持选择公开设施或填写区域、设施类型和文字位置，提交报告及追加补充。
- 业务管理员：`/admin/fault-categories`，维护全局与授权区域分类。
- 业务管理员：`/admin/fault-reports`，核实设施、开始审核、驳回报告并查看内部审核记录。

### 11.5 当前验收边界

本阶段不包含附件上传、维修工单、派单、维修过程、公众验收或积分。自动化数据库与真实浏览器测试通过后，仍需人工检查普通用户、区域业务管理员和核心管理员的页面展示与实际权限边界。
