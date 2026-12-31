# D7 设施风险预测与故障预警

OpenAPI 3.1 契约：[`docs/api/d7-openapi.yaml`](../api/d7-openapi.yaml)。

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
- `scripts/tests/d7-alerts.sh` 端到端场景已由 Run #590 验证：真实创建同设施同分类重复工单、预测触发、通知、幂等人工确认/处置、关闭后重触发关联、连续两次低于阈值仍不自动关闭，以及维修人员拒绝访问；30 项 HTTP 检查通过。
- PredictionRuleService / PredictionRuleController：
  - GET /api/prediction-rule-versions
  - GET /api/prediction-rule-versions/active
  - POST /api/prediction-rule-versions
  - POST /api/prediction-rule-versions/{id}/activations
- 规则读取要求 PREDICTION_READ；规则创建/激活要求校园级 PREDICTION_RULE_MANAGE。激活必须二次确认、填写原因并提交预期当前版本。
- 创建和激活均写入审计事件；规则配置参数错误返回 422，激活版本过期返回 409，缺少二次确认返回 428。
- scripts/tests/d7-rules.sh 已接入 Database Integration，覆盖规则列表、当前版本、草稿创建、非法权重拒绝、二次确认、激活、旧版本冲突及维修人员访问拒绝。

前端已新增 `/admin/predictions` 预测中心和 `/admin/alerts` 故障预警中心；预测中心支持批次/快照查看、设施风险历史查询、规则草稿创建和二次确认激活。`frontend/tests/ui.spec.ts` 的 Playwright 测试覆盖预测任务提交、批次详情与风险快照、设施风险历史、规则草稿创建及二次确认激活；Run #617 与性能优化后的 Run #620 均有 13 项 Playwright UI 测试全部通过。路由视图已改为按需加载，GIS 的 Leaflet/ECharts 依赖不会进入登录页初始资源。

## 8. V22 每日调度、重试与运行恢复（Run #620 已复验通过）

V22 在 V21 基础上增量新增调度与恢复元数据，不修改 V1–V21 的既有业务记录：

- `prediction_schedules`：两条默认校园级计划。设施风险每日 02:00、区域预测每日 02:15，时区均为 Asia/Shanghai；默认最多 3 次尝试，失败重试间隔 300 秒。
- `prediction_schedule_executions`：每个计划日期唯一一条执行记录，保存 PENDING/RUNNING/SUCCEEDED/FAILED/SKIPPED 状态、当前尝试、最大尝试次数、下次重试时间和最近失败原因。
- `prediction_schedule_attempts`：追加式关联每次尝试与独立的 prediction_runs 批次；失败尝试不会被覆盖，重试创建新的批次并保留原失败批次。
- `prediction_run_heartbeats`：心跳写入独立事务；工作线程与过期扫描统一先锁心跳行，再读取/更新批次状态。预测快照和预警记录对批次行的外键锁不会与心跳锁互相等待；预警刷新在批次转为 `SUCCEEDED` 前完成，终态后不再刷新心跳。
- 调度器使用 PostgreSQL advisory lock 防止多实例重复调度；计划日期唯一约束、批次幂等键和 active-scope 锁共同防止重复运行。
- 应用启动及每 30 秒轮询时恢复 QUEUED 批次；15 分钟没有心跳的 RUNNING 批次会被标记 FAILED，计划执行记录随后按剩余尝试次数安排重试。
- 与手动预测共享同一预测计算、规则版本、区域快照和预警刷新流程；计划运行的 `run_source=SCHEDULED`、`requested_by=NULL`，审计事件保留系统触发来源。
- 如果相同范围已有手动/计划批次运行，计划执行延后 5 分钟，不并发重复计算；无活动区域时记录 SKIPPED；没有有效规则或规则校验失败时记录 FAILED，等待管理员修正。
- CI 数据库集成环境的常规 D1–D7 API 回归显式关闭自动调度，避免测试时钟触发真实计划；V21→V22 存量升级脚本在独立升级数据库验证新表、默认计划、运行账号最小权限和写入事务回滚。
- `scripts/tests/d7-scheduling.sh` 在隔离 CI 数据库临时启用快速 Cron，真实启动 Spring Boot 调度器，验证设施/区域每日计划生成、SCHEDULED 批次与心跳记录；随后停止并重启应用，验证 QUEUED 批次恢复、过期 RUNNING 批次失败判定、第二次尝试及追加式失败/成功历史。脚本退出时恢复每日 02:00/02:15 Asia/Shanghai 计划。
- Run #595（提交 `1ca6b065161e`）已通过真实调度集成：两条计划均创建成功的 SCHEDULED 批次，验证系统触发身份、独立心跳；应用重启后 QUEUED 批次恢复，过期 RUNNING 批次失败并通过第二次尝试成功，第一次失败批次和追加式尝试历史保留。CI 为缩短耗时临时使用每分钟 UTC Cron 与 2 分钟心跳超时，测试退出后恢复正式每日计划；生产默认仍为 02:00/02:15 Asia/Shanghai、15 分钟心跳超时。
- Run #604（提交 `2c1b1182`）在最新累计分支上再次通过同一真实调度集成，确认每日设施/区域计划、SCHEDULED 批次、独立心跳、QUEUED 重启恢复、过期 RUNNING 失败判定、第二次尝试成功及追加式尝试历史均未回归；V21→V22 存量升级和最小权限检查同步通过。

## 逐项验收矩阵（P01–P25）

本矩阵依据《智慧校园公共设施报修与工单协同平台项目开发计划书 V1.5》第 15.4 节整理。状态只表示当前自动化证据覆盖程度，不代表已经完成业务管理员人工验收。

| 编号 | 场景与通过标准 | 自动化证据 | 当前状态 |
|---|---|---|---|
| P01 | 低频故障设施保持相对低风险，并展示分项 | `FacilityRiskScorerTest.lowFrequencyHistoryRemainsLowRiskWhenObservationIsMature` | 自动化覆盖 |
| P02 | 短期同设施同分类重复故障提高重复故障分项 | `FacilityRiskScorerTest.countsIndependentSameFacilitySameFaultCategoryWorkOrdersInRepeatWindow` | 自动化覆盖 |
| P03 | 多次维修仍验收失败时，提高维修质量风险并说明原因 | `FacilityRiskScorerTest.repeatedRepairRejectionsRaiseRepairQualityRiskWithoutInflatingFaultFrequency` | 自动化覆盖 |
| P04 | 区域故障持续增长时识别趋势并生成区域预警 | `RegionForecastCalculatorTest.calculatesMa3BacktestRatesAndTrendSignalsFromCompletePeriods`；`FaultAlertServiceTest`；`scripts/tests/d7-alerts.sh` 真实 PostgreSQL 区域趋势预警生成及详情断言 | 自动化覆盖 |
| P05 | 同一设施同类型预警未关闭时不重复创建 | `scripts/tests/d7-alerts.sh`：重复批次刷新同一开放预警 | 自动化覆盖 |
| P06 | 管理员确认并处理预警，状态和动作历史正确 | `scripts/tests/d7-alerts.sh`：CONFIRM → START_PROCESSING → RESOLVE | 自动化覆盖 |
| P07 | 模拟数据按时间顺序回测，不使用未来特征 | `RegionForecastCalculatorTest.rollingBacktestUsesOnlyEarlierCompletePeriodsAndExcludesTheTargetPeriod`；模拟预览隔离由 D7 预警测试验证 | 自动化覆盖 |
| P08 | 历史样本不足时显示数据不足/观察中，不误判低风险 | `FacilityRiskScorerTest.insufficientValidFeaturesProduceObservingNotZeroRisk`；区域无有效历史测试 | 自动化覆盖 |
| P09 | 使用移动平均预测下一周期，展示周期、样本量和误差 | `RegionForecastCalculatorTest.calculatesMa3BacktestRatesAndTrendSignalsFromCompletePeriods`；D7 区域批次 API 集成 | 自动化覆盖 |
| P10 | 当前周期超过趋势异常阈值时生成候选区域预警并展示依据 | `RegionForecastCalculatorTest`；`FaultAlertServiceTest`；`scripts/tests/d7-alerts.sh` 真实 PostgreSQL 区域高发预警生成、阈值和详情断言 | 自动化覆盖 |
| P11 | 五项风险特征齐全时按固定权重计算并保存解释信息 | `FacilityRiskScorerTest.createsExplainableRiskFromAllFiveValidFeatures` | 自动化覆盖 |
| P12 | 仅四项特征有效时按有效项重新归一化权重 | `FacilityRiskScorerTest.renormalizesFourAvailableFeaturesInsteadOfTreatingMissingCategoryProfileAsZero` | 自动化覆盖 |
| P13 | 无历史工单或观察期不足时显示数据不足/观察中 | `FacilityRiskScorerTest.noHistoricalWorkOrdersAndShortObservationPeriodRemainObserving`；`observationPeriodBelowNinetyDaysAlwaysRemainsObserving` | 自动化覆盖 |
| P14 | 同一工单多份报告、多轮返修只计一次故障；维修质量仍可使用返修记录 | `scripts/tests/d7-alerts.sh` 将第二份报告关联到同一工单，并核对预测频次等于独立工单数；`FacilityRiskScorerTest.repeatedRepairRejectionsRaiseRepairQualityRiskWithoutInflatingFaultFrequency` 验证多轮返修不重复计故障 | 自动化覆盖 |
| P15 | 同设施同分类在观察窗口内出现两张独立工单，按两起事件计算 | `FacilityRiskScorerTest.countsIndependentSameFacilitySameFaultCategoryWorkOrdersInRepeatWindow`；`scripts/tests/d7-alerts.sh` 创建独立工单并触发重复故障预警 | 自动化覆盖 |
| P16 | 区域具备三个完整统计周期时输出 MA(3) 预测 | `RegionForecastCalculatorTest` MA(3) 计算及 D7 区域批次 API 集成 | 自动化覆盖 |
| P17 | 缺少完整周期或历史区域归属不可还原时不输出正式预测 | `RegionForecastCalculatorTest.doesNotForecastWhenAnEarlierPeriodHasNoReconstructableRegionHistory` | 自动化覆盖 |
| P18 | 历史回测拒绝使用预测时点之后的数据 | `FacilityRiskScorerTest.eventsAtOrAfterHistoricalCutoffNeverEnterPredictionFeatures`；`RegionForecastCalculatorTest.rejectsHistoricalPeriodsThatReachIntoTheForecastTarget` | 自动化覆盖 |
| P19 | 连续预测批次满足同一预警条件时只保留一条开放预警并追加变化记录 | `scripts/tests/d7-alerts.sh`：SYSTEM_REFRESH、occurrenceCount 和快照历史 | 自动化覆盖 |
| P20 | 重复提交或任务重试不产生重复批次、快照或开放预警 | `scripts/tests/d7-runs.sh` 幂等重放/冲突；`scripts/tests/d7-scheduling.sh` 追加式重试历史 | 自动化覆盖 |
| P21 | 忽略或解除预警必须填写原因，保存操作者、时间和不可覆盖的终态历史 | `scripts/tests/d7-alerts.sh`：解除、空原因拒绝、终态重放拒绝及动作历史核对 | 自动化覆盖 |
| P22 | 风险分值下降不自动关闭已确认预警；达到连续解除条件时仅提示复核 | `scripts/tests/d7-alerts.sh`：两次低于阈值后保持 CONFIRMED 并追加复核动作 | 自动化覆盖 |
| P23 | 新规则版本只影响新批次，历史快照保留原规则版本 | `scripts/tests/d7-runs.sh`：激活新版本前后批次及快照版本核对 | 自动化覆盖 |
| P24 | MAE 与简单历史基线误差同时输出，模型不优于基线时如实记录 | `RegionForecastCalculatorTest.rollingBacktestUsesOnlyEarlierCompletePeriodsAndExcludesTheTargetPeriod` | 自动化覆盖 |
| P25 | 模拟数据触发风险/趋势预警候选，但不创建正式预警或通知 | `scripts/tests/d7-alerts.sh` 模拟风险预览；`frontend/tests/ui.spec.ts` 模拟区域趋势预览及无正式预警请求 | 自动化覆盖 |

P04/P10 的区域预警持久化集成断言与 P14 的同工单多报告计数夹具已在 Run #617 通过真实 PostgreSQL 集成验证；P01–P25 自动化证据已逐项映射到 V1.5 第 15.4 节。自动化覆盖不替代脱敏真实数据抽样和业务管理员浏览器人工验收。

## 9. 前端按需加载与包体优化（Run #620 已验证）

本轮针对首屏 JS 过大问题完成了小范围性能整改，未改变业务接口或角色权限：

- `frontend/src/router.ts`：全部业务页面改为动态路由导入；登录页不再静态打包 GIS、预测、预警、工单等所有页面。
- `frontend/src/main.ts`：移除未使用的 Element Plus 全量插件注册及全局 CSS。全项目 Vue 页面未使用 Element Plus 组件，页面样式由项目自己的 `styles.css` 和各页面 scoped CSS 提供。
- `frontend/vite.config.ts`：将 Vue、Leaflet、ECharts 拆分为独立共享块，地图和图表库只在进入 GIS 页面时按需加载。

Run #620 的构建产物（未压缩大小 / gzip）：

| 分块 | 大小 |
|---|---:|
| 初始入口 `index` | 24.24 KB / 8.48 KB |
| Vue 公共依赖 | 91.75 KB / 36.14 KB |
| 登录页 | 1.40 KB / 0.94 KB |
| GIS 页面 | 18.55 KB / 7.45 KB |
| 预测中心页面 | 15.63 KB / 6.18 KB |
| Leaflet 公共块 | 149.57 KB / 43.34 KB |
| ECharts 公共块 | 482.98 KB / 162.55 KB |

所有 JS 分块均低于 500 KB，构建不再出现 Vite 大分块警告。初始登录页面所需 JS（入口、Vue 公共块和登录页）约 117 KB，GIS/预测/预警等业务页面在导航时再加载。

**仍保留的非阻断质量债务：** ESLint 报告 3,534 条警告、0 条错误；本轮没有降低规则级别、提高阈值或关闭 lint。警告主要集中在历史 Vue 页面模板缩进、换行和属性排版，后续宜在独立格式整理中处理，避免与 D4–D7 业务验收混杂。

## 10. 尚待实现

1. D7 OpenAPI 3.1 契约已建立并按原始 API 目录对齐：规则版本列表采用分页，预警动作返回 AlertAction（新动作 201、幂等重放 200）；仍需在验收中逐接口核对契约与实际响应。
2. 自动化 P01–P25 矩阵已具备逐项证据；仍需完成业务管理员浏览器人工验收、脱敏真实数据抽样，以及并发和权限边界专项复核。
3. 使用经脱敏的真实校园业务数据抽样，检查预测输入、风险解释、MA(3) 预测和预警阈值是否符合业务预期。
4. 由业务管理员进行浏览器人工验收，重点检查规则激活、预警工作台、处置时间轴、消息跳转及调度运行历史。
5. 完成 D7 最终代码审查，并在 D4 → D5 → D6 → D7 依赖顺序集成前重新核对 PR 基线。

## 11. CI 与验收状态

- D6 Run #552：Backend、Frontend、Database Integration 3/3 通过。
- D7 Run #558：V20→V21 数据库迁移、权限与通知兼容性验证 3/3 通过。
- D7 Run #559：同步 D6 最新代码后的累计分支验证 3/3 通过。
- 本轮预警闭环 Run #586：Backend Verify 通过；Database Integration 暴露预警 INSERT 的 JSONB 参数类型问题。修复已提交，并补充有效快照范围判断；前端预警工作台、消息跳转与专项集成测试随本轮代码一并进入后续 CI。
- D7 Run #561：规则校验单元测试及完整回归 3/3 通过。
- D7 Run #564：规则版本 API HTTP 集成、D4–D6 回归和 V20→V21 存量升级 3/3 通过。
- D7 Run #581：设施风险批次 API、F/R/W/T/A 业务数据提取及风险快照验证 3/3 通过。
- D7 Run #584：设施风险与区域 MA(3) 批次 API 验证 3/3 通过；22 项 D7 HTTP 检查通过，包含区域预测快照、幂等重放/冲突、运行列表和维修人员访问拒绝；V20→V21 存量升级通过。
- D7 Run #590（提交 5a57097d）：Backend Verify、Frontend Lint/TypeScript/Build/Playwright、Database Integration 3/3 通过；D7 fault-alert 集成脚本 30 项 HTTP 检查通过，覆盖重复故障预警、去重、SYSTEM 通知、追加式人工动作、幂等、终态历史和两轮低阈值人工复核；V20→V21 存量升级通过。
- D7 Run #595（提交 1ca6b065161e）：Backend、Frontend、Database Integration 3/3 通过；V21→V22 存量升级与最小权限检查通过；真实启动调度器验证设施/区域计划执行、SCHEDULED 批次、心跳记录、应用重启后 QUEUED 恢复、过期 RUNNING 失败判定、第二次尝试成功及失败历史保留。
- D7 Run #602（提交 `91564c8f`）：Backend、Frontend、Database Integration 3/3 通过，完成预测中心页面加载测试和完整 D1–D7 回归。
- D7 Run #604（提交 `2c1b1182`）：Backend、Frontend、Database Integration 3/3 通过；11 项 Playwright UI 测试全部通过；Database Integration 34 步全部成功，包含 D1–D7 业务回归、V3→V22 存量升级链、运行账号最小权限、调度执行、重启恢复和失败重试。
- D7 Run #617（提交 `97cb485b`）：Backend、Frontend、Database Integration 3/3 通过；Backend 57 项测试、Frontend 13 项 Playwright 测试全部通过；D7 规则 API 16 项、预测批次 API 29 项、预警集成 87 项 HTTP 检查通过，覆盖模拟隔离、设施预警生命周期、P04/P10 区域趋势/高故障率预警持久化及 P14 同工单多报告计数；D1–D7 综合回归、V3→V22 存量升级链和每日调度/重试/重启恢复全部通过。
- D7 Run #618（提交 `c5d61080`）：README 与 D7 工程状态文档同步提交后的 Backend、Frontend、Database Integration 3/3 复核全部通过。
- D7 Run #620（提交 `593805f8`）：前端按需加载与 vendor 分块优化后的 Backend、Frontend、Database Integration 3/3 全部通过；Backend 57 项测试、Frontend 13 项 Playwright 测试、Database Integration 34 步全部成功；V3→V22 存量升级、D7 调度/重试/重启恢复全部通过。构建最大 JS 分块 482.98 KB，不再有超过 500 KB 的分块警告；ESLint 仍有 3,534 条警告、0 错误。

Run #620 为历史完整 CI 记录；当前 D7 代码 head 的最新完整 3/3 CI 为 Run #717（详见第 13 节），已复验 V22 数据迁移、运行账号最小权限、每日调度、失败重试、心跳和应用重启恢复；Backend 57 项测试、13 项 Playwright UI 测试及 Database Integration 34 步全部通过。P01–P25 自动化证据已逐项映射并覆盖，但这不等于业务验收完成；仍需脱敏真实校园数据抽样、业务管理员浏览器人工验收、并发与权限边界专项复核及最终代码审查。ESLint 3,534 条警告仍作为非阻断整理项。PR #16 仍为 Draft，不合并、不部署公网，不修改 `main`。


## 12. 2026-12-15 预测批次重叠范围保护

- 仅按完整 active_scope_key 判断运行冲突，无法阻止同一 run_type 下的全校范围与区域范围批次同时运行；两者可能刷新相同区域/设施的预警状态。
- 现改为在批次预留阶段按预测类型获取事务级 advisory lock，并比较有效区域集合的数组交集；当区域范围重叠且分类范围也重叠时拒绝新批次。不同区域或互不相交的设施分类仍可并行；原有精确 active_scope_key 和唯一约束保留。
- scripts/tests/d7-runs.sh 新增并发范围回归：直接建立一个具有不同精确 scope key 的 RUNNING 区域批次，再请求同类型重叠区域批次，预期返回 409；随后清理测试批次状态。
- D7 累计分支同时包含 D4 T43 区域授权撤销回归，以及 D5 当前验收人员指针同步修复。
- 最新提交的 CI 尚待 Runner 实际执行；不得以旧 Run #620 替代本轮新提交验证。


## 2026-12-15 区域预测历史坐标覆盖率边界版本校验

- D7 区域预测的历史设施覆盖率此前仅检查 location.verification 与 region_id，未核对 facility_location_history 保存的 region_boundary_id / campus_boundary_id 是否仍对应该历史周期末生效的边界版本，可能把边界更新前的旧坐标继续计为有效。
- 现按每个历史周期的半开结束时点分别读取设施档案、位置记录、区域边界版本和校园边界版本；只有位置记录的两个边界版本 ID 均匹配该周期有效版本，且点位仍被两级边界包含，才计入已核验设施数。
- 此修复不修改历史位置记录，不把旧坐标自动标记为新边界下有效；边界更新后的设施覆盖率会等待新的位置核验记录。最新 D7 CI 尚待自托管 Runner 执行，自动化与真实业务抽样仍待复核。


## 2026-12-15 累计 CI：D6 附近设施测试夹具回归

- 累计 D7 Database Integration Run #49565217911 已成功应用当前 V1–V22 Flyway 迁移，并通过 D2-3/D2-4 schema、D4 dispatch/qualification/repair schema、D2-2 API/浏览器、D3 54 项 HTTP、D4-1、D4-2（40 项 HTTP）、D4-3（49 项 HTTP）及 D5（50 项 HTTP + 真实浏览器）集成检查。
- 该运行在 D6 GIS 附近设施断言失败：G12 已发布新区域边界，旧 FAC-6 的位置记录仍引用旧边界版本，旧坐标 (120.5,30.5) 已不属于当前边界，服务端正确返回空结果；测试仍错误地要求返回旧设施。D7 规则、预测批次、预警及调度恢复测试因此尚未执行；V20→V22 存量升级专项也未到达。
- 已修正 D6 测试夹具：在新边界发布后创建当前边界内的新核验设施，以 (120.6,30.6) 验证 300 米附近查询；另在旧坐标 (120.5,30.5) 查询并明确断言旧 FAC-6 不得返回。未放宽服务端边界版本匹配或坐标核验规则。
- 修复已同步到 D6 PR #15 与累计 D7 PR #16，分支继承关系保持 D4→D5→D6→D7。新 CI Run #49572423431（D6）与 #49572478228（D7）已创建，但目前 Job 仍排队；尚无修复通过结论。
- D4、D5、D6、D7 PR 仍为 Draft，目标分支 develop；未合并、未部署、未修改 main。


## 2026-12-15 D6 热力图小样本抑制字段类型修复

- PR #15 Frontend Job 的 vue-tsc 检查发现 GisDashboard.vue 使用 eventCountSuppressed 与 openWorkOrderCountSuppressed，但 GisHeatmapRegion 接口未声明这两个后端响应字段（TS2339）。
- 已核对 GisService：每个区域响应均写入 eventCountSuppressed、affectedFacilityCountSuppressed、openWorkOrderCountSuppressed 三个布尔字段；这属于前端 API 类型定义遗漏，不是后端接口缺字段。
- 已在 frontend/src/api.ts 的 GisHeatmapRegion 中补齐三个必需 boolean 字段，并同步到累计 D7 分支。未改动小样本抑制逻辑或后端响应行为。
- 修复提交后需以新 CI 的 Frontend Lint、vue-tsc、Build、Playwright 结果为准；旧失败 Run 不能作为修复通过证据。

## 2026-12-16 D7 CI 缺陷修复记录

- 最新 D7 Workflow Run #49574036206 的 Backend Job 通过；Database Integration 与 Frontend Job 失败。Frontend 的 vue-tsc 报告 D7 页面引用的 `predictionRuns`、`predictionRules`、`faultAlerts` 及相关类型未在 `frontend/src/api.ts` 导出，且消息资源类型未包含 `FAULT_ALERT`。
- 已在 `frontend/src/api.ts` 补齐预测批次、预测规则、模拟预警预览、故障预警列表/详情/动作/快照的响应类型和请求方法；将 `NotificationItem.resourceType` 扩展为包含 `FAULT_ALERT`。接口路径、请求字段和响应结构按 D7 Controller/Service 实际契约定义。
- Database Integration 的 D7 runs 集成测试预期区域重叠请求返回 HTTP 409，但测试 JSON 使用了 `scopeRegionId`；后端 `CreateRunRequest` 实际绑定字段为 `regionId`，导致请求先触发 400 参数校验。已修正 `scripts/tests/d7-runs.sh` 的测试请求字段为 `regionId`，并补充注释，保持后端验证逻辑不变。
- 上述修复已提交到 D7 分支，并由当前 head 对应 Run #717 完成完整验证；此前 Frontend 类型缺失和 runs 集成请求字段错误均已修复。D4 代码提交 Run #719、D5 Run #691、D6 Run #712、D7 Run #717 均为 3/3 成功。D4 分支随后增加 docs-only 提交，需单独检查其新 CI。


## 13. 2026-12-16 Runner 恢复后的 D7 累计 CI 复核

- D7 PR #16 的代码 head `288810bb67f6d604e155b7ab42a606e1c1a7c191fb44c3d1afdb25d0a84f6ef5` 对应 [Run #717](https://github.com/LvJiaJun2005/Web_coursetask/actions/runs/49587884324)，Backend、Frontend、Database Integration 3/3 全部成功。
- Backend 57 项测试通过；Frontend Lint、TypeScript、Build 和 13 项 Playwright 测试通过；Database Integration 34 个步骤全部成功。
- 累计回归通过：D4-1 派单、D4-2 40 项资质 HTTP、D4-3 49 项维修 HTTP、D5 50 项验收返修 HTTP、D6 56 项 GIS HTTP。
- D7 专项通过：规则版本 API 16 项 HTTP、预测批次 API 30 项 HTTP、故障预警 87 项 HTTP；模拟隔离、预警去重与生命周期、区域趋势/高故障率预警持久化均已验证。
- V3→V22 存量升级链、V20→V21/V21→V22 迁移、运行账号最小权限、每日调度、心跳、QUEUED 重启恢复、过期 RUNNING 失败判定、失败重试及追加式尝试历史全部通过。
- 此结果解决了此前 Run #49574036206 的 Frontend 类型错误和 D7 runs 测试请求字段错误；历史失败仍保留为问题记录，不再代表当前状态。
- PR #16 仍为 Draft，尚未合并；真实校园数据抽样、业务管理员浏览器人工验收、并发/权限边界复核和最终代码审查仍待完成。
- 本次为文档同步提交；新 head 的完整 CI 仍需由 GitHub Actions 重新执行，不能将 Run #717 直接视为该文档提交的 CI 结果。