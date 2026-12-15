# D7 设施风险预测与故障预警

## 1. 目标与依赖

D7 在 D2 设施档案、D3 故障报告/工单、D4 维修、D5 验收返修和 D6 GIS 数据之上，建立可解释的设施风险评分、区域故障趋势预测、故障预警及可审计的处置生命周期。

D7 是累计式功能分支，依赖顺序为 D4 → D5 → D6 → D7。当前 Draft PR #16 不得早于 PR #13、#14、#15 完成集成而合并；不修改 main，不部署公网。

## 2. 已确认的风险模型基线

设施风险模型由五项特征构成：

| 特征 | 含义 | 权重 | 基线窗口/规则 |
|---|---|---:|---|
| F | 近期故障频率 | 30% | 90 天窗口 |
| R | 同设施、同故障分类重复发生 | 25% | 30 天窗口 |
| W | 维修与验收质量 | 20% | 驳回比例权重 70%，返修次数权重 30% |
| T | 故障趋势增长 | 15% | 使用完整周/月周期及增长分段 |
| A | 设施使用年限与分类风险 | 10% | 使用年限权重 70%，分类风险权重 30% |

- 至少需要 4 项有效特征；权重仅在有效特征之间重新归一化。
- 最低观察期为 90 天。观察期不足或有效特征不足时，输出 OBSERVING / 数据不足，不得把缺失特征当作 0 分。
- 风险阈值基线：MEDIUM 40、HIGH 60、CRITICAL 80；低于 MEDIUM 为 LOW。
- A 特征依赖分类寿命档案；没有对应分类配置时，A 应标记缺失，不得伪造默认寿命。
- 每条设施风险快照应保留原始特征、特征分数、权重、规则版本、数据截止时间、观察期和缺失特征。

以上是已确认的规则配置基线。当前已实现真实业务数据提取与设施风险快照：F 使用故障工单窗口计数，R 使用同设施/同分类重复故障，W 使用维修轮次与验收决定，T 使用完整周期趋势，A 使用设施安装年限和已配置的分类寿命档案。缺失分类寿命或观察期不足时保留缺失特征并按有效特征重新归一化，不把缺失当作零风险。每个快照保存数据截止时间、区域范围、规则版本、原始特征、特征分数、权重、缺失特征和演示标记。

## 3. 区域预测与异常

区域预测按周或月形成完整周期序列，采用 MA(3) 计算下一周期预测值，并同时保存：

- 各周期实际故障工单数；
- 周期末在用设施数；
- 每百设施故障率；
- 滚动 MAE；
- 与上一周期基线的误差比较；
- 周期范围、数据截止时间和样本充分性。

趋势异常基线为：当前完整周期故障数高于此前三个周期均值加 2 倍标准差，并满足最低样本量保护。区域高故障率还需结合每百设施故障率与历史基线比较，不能只按绝对工单数判断。

当前已实现 `RegionForecastCalculator` 与 `REGION_FORECAST` 批次类型：按完整周/月周期读取工单数、周期末在用设施数及已核验坐标数；历史设施分母取 `facility_history`，坐标覆盖取 `facility_location_history`，不使用当前状态倒推历史。计算 MA(3)、滚动 MAE、上一周期基线 MAE、每百设施故障率、数据覆盖率和趋势异常；样本不足时仍保存区域快照并标记 `INSUFFICIENT`，预测值为空，不编造数值。预测批次支持规则版本绑定、数据截止时间、区域范围、模拟标记、幂等键和运行状态查询。

## 4. 预警生命周期

预警状态：

PENDING_CONFIRMATION → CONFIRMED → PROCESSING → RESOLVED

待确认预警允许转为 IGNORED。每次人工动作必须追加操作者、原因、备注、前后状态和幂等信息；不得覆盖历史动作。

- 同一目标、同一预警类型的重复触发应更新既有未关闭预警，不得无限创建重复预警。
- 风险分数下降不得自动关闭预警。
- 连续低于配置解除阈值时，只生成复核提示，由有权限的管理员人工决定是否解除。
- 已关闭预警再次触发时，应创建新的预警记录，并关联上一条历史预警。

### 4.1 当前自动触发与去重规则

- 仅成功的非模拟预测批次生成预警；simulation 批次不触发真实通知。
- 设施快照风险等级为 HIGH / CRITICAL 时生成 FACILITY_HIGH_RISK。
- 同一设施在 R 特征 30 天窗口内，同一故障分类出现至少 2 个有效新工单时生成 FACILITY_REPEAT_FAULT；预警键包含设施 ID 与故障分类 ID。
- 区域预测快照的 trendAnomaly=true 时生成 REGION_TREND_ANOMALY；regionHighRate=true 时生成 REGION_HIGH_RATE。区域预警的 risk_score 保持 NULL，不把预测指标伪装成设施风险分数；趋势异常等级为 HIGH，高故障率等级为 MEDIUM。
- 同一 deduplication_key 只允许存在一条未关闭预警。重复触发刷新当前预警的最新分数、等级、依据快照、最近触发时间和发生次数，并追加 SYSTEM_REFRESH。
- 风险等级上升时额外追加 ESCALATE 动作并发送 FAULT_ALERT_ESCALATED；风险下降不自动关闭预警。
- 连续 2 个成功预测批次不再满足触发条件时追加 RESOLUTION_REVIEW_REQUIRED，并发送 FAULT_ALERT_REVIEW_REQUIRED。该规则只要求人工复核，不自动把状态改为 RESOLVED 或 IGNORED。
- 已 RESOLVED / IGNORED 的预警再次触发时创建新的预警主记录，previous_alert_id 指向最近一条同键关闭记录。

### 4.2 人工处置 API 与权限

- GET /api/fault-alerts：分页列表，可按 status、targetType、alertType、regionId 过滤。
- GET /api/fault-alerts/{id}：预警详情。
- GET /api/fault-alerts/{id}/actions：追加式动作时间轴。
- GET /api/fault-alerts/{id}/snapshots：历次预测依据快照。
- POST /api/fault-alerts/{id}/actions：提交人工动作，必须携带 Idempotency-Key，且填写非空 reason。
- 前端 `/admin/alerts`：提供预警筛选、详情、风险依据、快照历史、动作时间轴和人工处置；消息中心的 FAULT_ALERT 通知可直接跳转到对应预警。

状态流转：PENDING_CONFIRMATION → CONFIRMED → PROCESSING → RESOLVED；PENDING_CONFIRMATION 也可转为 IGNORED。ESCALATE 和 COMMENT 只追加动作，不改变状态。所有人工动作写入 fault_alert_actions 和 audit_events；相同幂等键与相同请求返回原结果，键相同但请求内容不同返回 409。

读取需要 BUSINESS_ADMIN + ALERT_READ；处置还需要 ALERT_MANAGE，并且操作者必须同时具有目标区域的读取和管理权限。对象越权按不可见资源处理。系统通知使用 category_code=SYSTEM、resource_type=FAULT_ALERT，仅向目标区域当前有效的 ALERT_READ 用户投递，并以收件人和通知去重键防止重复。

## 5. 规则版本管理

规则版本不可变；激活记录采用追加式历史。规则创建和激活与预测执行分离：

- 创建新规则版本仅生成草稿，不立即改变当前生效规则。
- 规则配置必须通过参数校验。
- 激活需要校园级 PREDICTION_RULE_MANAGE 权限、明确原因、显式二次确认和预期当前规则版本。
- 预期当前版本不匹配时返回冲突，要求重新读取后操作。
- 每次创建/激活写入审计记录；不提供规则原地修改接口。

## 6. V21 数据库基础

V21 新增以下主要数据对象：

- prediction_rule_versions、prediction_rule_activations：规则版本及激活历史；
- prediction_runs、prediction_snapshots：预测批次及设施/区域快照；
- fault_alerts、fault_alert_snapshots、fault_alert_actions：预警主记录、触发快照和追加动作历史。

迁移还增加演示数据标记、预测相关索引、权限和通知类型，并为 app_runtime 配置列级最小权限。D7 必须保留 D4 的 REPAIR_SUBMITTED 通知兼容性。演示数据必须显式标记并排除在生产预测批次之外。

## 7. 当前已实现

- V21 数据库迁移及 V20→V21 有数据升级验证。
- PredictionMath：权重归一化、分段评分、维修质量评分、趋势评分、MA(3)、MAE、基线误差和趋势异常等纯计算方法。
- PredictionRuleValidator：验证 F/R/W/T/A 权重、最少有效特征、观察期、风险阈值、单调评分区间、维修质量子权重、周期设置、分类寿命配置及预测保护参数。
- PredictionRunService / PredictionRunController：
  - POST /api/fault-predictions/runs（`FACILITY_RISK` / `REGION_FORECAST`，要求 `Idempotency-Key`）
  - GET /api/fault-predictions/runs、GET /api/fault-predictions/runs/{runId}
  - GET /api/fault-predictions/runs/{runId}/snapshots
  - GET /api/fault-predictions/facilities/{facilityId}
- 设施风险批次已读取设施、工单、维修轮次、验收决定和分类寿命配置，生成可解释 F/R/W/T/A 快照；演示数据默认排除，显式 simulation 才纳入。
- 区域预测批次已读取历史工单、历史在用设施分母和历史核验坐标覆盖，生成区域 MA(3) 预测快照及滚动误差指标；历史不足时标记 INSUFFICIENT。
- `scripts/tests/d7-runs.sh` 已覆盖两种批次类型、22 项 HTTP 检查、幂等重放/冲突、快照类型与字段、运行列表及维修人员拒绝访问。
- FaultAlertService 在设施风险/区域预测成功后自动刷新对应预警；simulation 批次不会创建真实预警。
- FaultAlertController 提供预警列表、详情、动作历史、快照历史和人工动作 API；区域权限按 ALERT_READ / ALERT_MANAGE 交集裁剪。
- NotificationService 新增 SYSTEM 类预警通知，支持创建、升级和连续低风险复核提醒。
- `scripts/tests/d7-alerts.sh` 新增端到端场景：真实创建同设施同分类重复工单、预测触发、通知、幂等人工确认/处置、关闭后重触发关联、连续两次低于阈值仍不自动关闭，以及维修人员拒绝访问；当前提交的 CI 结果待核验。
- PredictionRuleService / PredictionRuleController：
  - GET /api/prediction-rule-versions
  - GET /api/prediction-rule-versions/active
  - POST /api/prediction-rule-versions
  - POST /api/prediction-rule-versions/{id}/activations
- 规则读取要求 PREDICTION_READ；规则创建/激活要求校园级 PREDICTION_RULE_MANAGE。激活必须二次确认、填写原因并提交预期当前版本。
- 创建和激活均写入审计事件；规则配置参数错误返回 422，激活版本过期返回 409，缺少二次确认返回 428。
- scripts/tests/d7-rules.sh 已接入 Database Integration，覆盖规则列表、当前版本、草稿创建、非法权重拒绝、二次确认、激活、旧版本冲突及维修人员访问拒绝。

## 8. 尚待实现

1. 每日自动预测调度、失败恢复、卡住批次超时回收和批次可观测性；
2. OpenAPI 文档与 P01–P25 全量端到端验收；
3. 预警工作台仍需进行真实业务数据抽样与业务管理员浏览器人工验收。

## 9. CI 与验收状态

- D6 Run #552：Backend、Frontend、Database Integration 3/3 通过。
- D7 Run #558：V20→V21 数据库迁移、权限与通知兼容性验证 3/3 通过。
- D7 Run #559：同步 D6 最新代码后的累计分支验证 3/3 通过。
- 本轮预警闭环 Run #586：Backend Verify 通过；Database Integration 暴露预警 INSERT 的 JSONB 参数类型问题。修复已提交，并补充有效快照范围判断；前端预警工作台、消息跳转与专项集成测试随本轮代码一并进入后续 CI。
- D7 Run #561：规则校验单元测试及完整回归 3/3 通过。
- D7 Run #564：规则版本 API HTTP 集成、D4–D6 回归和 V20→V21 存量升级 3/3 通过。
- D7 Run #581：设施风险批次 API、F/R/W/T/A 业务数据提取及风险快照验证 3/3 通过。
- D7 Run #584：设施风险与区域 MA(3) 批次 API 验证 3/3 通过；22 项 D7 HTTP 检查通过，包含区域预测快照、幂等重放/冲突、运行列表和维修人员访问拒绝；V20→V21 存量升级通过。
- D7 Run #589：Backend Maven Verify 通过；Frontend Lint 因 Alerts.vue 未使用的 FaultAlertStatus 类型导入失败（已在后续提交中删除）；Database Integration 在 Set up job 阶段下载 actions/setup-java 时连续超时，数据库专项测试尚未执行。

CI 通过只证明已覆盖的代码和测试通过，不代表 D7 全部业务功能完成。Run #586 曾发现预警主记录 INSERT 的 JSONB 参数类型问题，已通过显式 JSONB 转换修复；Run #589 的 Backend Verify 随后通过。Run #589 的 Frontend Lint 发现 Alerts.vue 存在一个未使用的 FaultAlertStatus 类型导入，已在后续提交中删除；Database Integration 则因本地 Runner 下载 actions/setup-java 时 codeload 超时，未进入数据库测试。修复提交后的完整 CI 仍待验证。每日调度、OpenAPI 和 P01–P25 完整验收尚未完成；预警工作台及消息跳转仍需浏览器人工验收。PR #16 仍为 Draft，不合并、不部署公网。
