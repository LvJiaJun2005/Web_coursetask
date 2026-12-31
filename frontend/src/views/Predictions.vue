<script setup lang="ts">
import {errorMessage,catalog,type RegionEntry,type Facility} from "../api"
import PageHeading from "./PageHeading.vue"
import {useAuth} from '../auth'
const permissions=useAuth().session.permissions??[]
const manageRules=permissions.includes('PREDICTION_RULE_MANAGE')
import Pager from "./Pager.vue"
import RecordSearch from "./RecordSearch.vue"
import { computed, onMounted, ref } from 'vue'
import {
  predictionRuns, predictionRules,
  type PredictionRun, type PredictionRunDetail, type PredictionSnapshot,
  type FacilityPrediction, type PredictionRuleVersion,
  type PredictionRunType, type PredictionScopeType,
  type SimulationAlertPreview, type SimulationAlertPreviewResult,
} from '../api'

const loading = ref(false)
const runBusy = ref(false)
const ruleBusy = ref(false)
const facilityBusy = ref(false)
const error = ref('')
const notice = ref('')
const runs = ref<PredictionRun[]>([])
const selectedRun = ref<PredictionRunDetail | null>(null)
const riskOrder = ['CRITICAL', 'HIGH', 'MEDIUM', 'LOW', 'OBSERVING']
function riskRank(level: string) {
  const rank = riskOrder.indexOf(level)
  return rank < 0 ? riskOrder.length : rank
}
const sortedRiskCounts = computed(() =>
  Object.entries(selectedRun.value?.riskLevelCounts ?? {})
    .sort(([a], [b]) => riskRank(a) - riskRank(b))
)
const snapshots = ref<PredictionSnapshot[]>([])
const alertPreviews = ref<SimulationAlertPreview[]>([])
const simulationPreviewResult = ref<SimulationAlertPreviewResult | null>(null)
const runType = ref<PredictionRunType>('FACILITY_RISK')
const scopeType = ref<PredictionScopeType>('ALL')
const regionId = ref('')
const facilityCategoryId = ref('')
const cutoffAt = ref('')
const simulation = ref(false)
const kinds=ref<RegionEntry[]>([])
onMounted(()=>catalog.categories().then(r=>kinds.value=r.filter(c=>c.status==='ACTIVE')).catch(e=>error.value=errorMessage(e)))
const regionOptions=ref<RegionEntry[]>([])
const matches=ref<Facility[]>([])
const facilitySearch=ref('')
const facilityId = ref('')
let searchSeq=0
const more=ref(false)
async function lookup(){
 more.value=false;facility.value=null
 const seq=++searchSeq
 facilityId.value=''
 const q=facilitySearch.value.trim()
 matches.value=[]
 if(!q)return
 try{
   const data=await catalog.facilities(new URLSearchParams({view:'management',q,page:'1',size:'20'}))
   if(seq!==searchSeq)return
   matches.value=data.items;more.value=data.total>matches.value.length
   const exact=data.items.find(f=>f.facilityNo.toLowerCase()===q.toLowerCase())
   if(exact||data.total===1)facilityId.value=String((exact||data.items[0]).id)
 }catch(e){if(seq===searchSeq)error.value=errorMessage(e)}
}
async function loadMore(){
 const seq=++searchSeq
 const q=facilitySearch.value.trim()
 try{
  const data=await catalog.facilities(new URLSearchParams({view:'management',q,page:String(1+matches.value.length/20),size:'20'}))
  if(seq===searchSeq){matches.value.push(...data.items);more.value=data.total>matches.value.length}
 }catch(e){if(seq===searchSeq)error.value=errorMessage(e)}
}
onMounted(()=>catalog.regions().then(data=>regionOptions.value=data).catch(e=>error.value=errorMessage(e)))
const facility = ref<FacilityPrediction | null>(null)
const activeRule = ref<PredictionRuleVersion | null>(null)
const ruleItems = ref<PredictionRuleVersion[]>([])
const ruleTotal = ref(0)
const rulePage = ref(1)
const ruleSize = 20
const selectedRuleId = ref<number | null>(null)
const ruleConfigText = ref('')
const draftName = ref('预测规则调整')
const draftDescription = ref('')
const draftReason = ref('')
const activationReason = ref('')
const activationConfirmed = ref(false)

const selectedRule = computed(() => ruleItems.value.find(item => item.id === selectedRuleId.value) ?? null)

function messageOf(value: unknown) {
  return value instanceof Error ? value.message : '请求失败，请检查网络或权限后重试。'
}
function formatDate(value: string | null | undefined) {
  if (!value) return '—'
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? value : date.toLocaleString('zh-CN', { hour12: false })
}
function statusText(value: string) {
  const labels: Record<string,string> = {
    QUEUED: '排队中', RUNNING: '运行中', SUCCEEDED: '成功', FAILED: '失败',
    MANUAL: '人工触发', SCHEDULED: '定时触发',
    OBSERVING: '观察中', LOW: '低风险', MEDIUM: '中风险', HIGH: '高风险', CRITICAL: '严重风险',
    SUFFICIENT: '数据充分', INSUFFICIENT: '数据不足',
  }
  return labels[value] ?? value
}
function riskClass(value: string | null | undefined) {
  return value ? 'risk-' + value.toLowerCase() : 'risk-muted'
}
function targetLabel(snapshot: PredictionSnapshot) {
  if (snapshot.facilityId) return '设施 #' + snapshot.facilityId
  if (snapshot.regionId) return (snapshot as PredictionSnapshot & {regionName?:string}).regionName || '未命名区域'
  return '—'
}
function formatScope(run: PredictionRun) {
  if (run.scopeType === 'REGION') return regionOptions.value.find(r=>r.id===run.scopeRegionId)?.name||'未命名区域'
  if (run.scopeType === 'FACILITY_CATEGORY') return '设施分类 #' + (run.scopeFacilityCategoryId ?? '—')
  return '全校'
}
function previewAlertTypeText(value: SimulationAlertPreview['alertType']) {
  const labels: Record<string,string> = {
    FACILITY_HIGH_RISK: '设施高风险',
    FACILITY_REPEAT_FAULT: '重复故障',
    REGION_TREND_ANOMALY: '区域趋势异常',
    REGION_HIGH_RATE: '区域高故障率',
  }
  return labels[value] ?? value
}
function previewTargetLabel(item: SimulationAlertPreview) {
  return (item.targetType === 'FACILITY' ? '设施 #' : '区域 #') + item.targetId
}
async function loadRuns() {
  const result = await predictionRuns.list(50)
  runs.value = result.data
  if (selectedRun.value && !runs.value.some(item => item.id === selectedRun.value?.id)) {
    selectedRun.value = null
    snapshots.value = []
  }
  if (!selectedRun.value && runs.value.length) await selectRun(runs.value[0].id)
  else if (selectedRun.value) await selectRun(selectedRun.value.id)
}
async function selectRun(id: number) {
  selectedRun.value = null
  snapshots.value = []
  simulationPreviewResult.value = null
  alertPreviews.value = []
  error.value = ''
  const detail = await predictionRuns.detail(id)
  selectedRun.value = detail.data
  const [rows, preview] = await Promise.all([
    (async () => {
      const data: PredictionSnapshot[] = []
      do {
        const page = await predictionRuns.snapshots(id, undefined, 100, data.length)
        data.push(...page.data)
        if (page.data.length < 100) break
      } while (data.length < detail.data.snapshotCount)
      return {data}
    })().catch(err => {
      error.value = messageOf(err)
      return null
    }),
    detail.data.isSimulation
      ? predictionRuns.alertPreviews(id).catch(err => {
          error.value = messageOf(err)
          return null
        })
      : Promise.resolve(null),
  ])
  snapshots.value = rows?.data ?? []
  simulationPreviewResult.value = preview?.data ?? null
  alertPreviews.value = preview?.data.items ?? []
}
async function loadRules(page = 1) {
  const [pageResult, activeResult] = await Promise.all([
    predictionRules.list(page, ruleSize),
    predictionRules.active().catch(() => null),
  ])
  ruleItems.value = pageResult.data.items
  ruleTotal.value = pageResult.data.total
  rulePage.value = pageResult.data.page
  activeRule.value = activeResult?.data ?? null
  if (!selectedRuleId.value || !ruleItems.value.some(item => item.id === selectedRuleId.value)) {
    selectedRuleId.value = activeRule.value?.id ?? ruleItems.value[0]?.id ?? null
  }
  if (selectedRule.value && !ruleConfigText.value) {
    ruleConfigText.value = JSON.stringify(selectedRule.value.ruleConfig, null, 2) ?? '{}'
  }
}
async function loadAll() {
  loading.value = true
  error.value = ''
  try {
    await Promise.all([loadRuns(), manageRules && loadRules(rulePage.value)])
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    loading.value = false
  }
}
function chooseRule() {
  if (selectedRule.value) {
    ruleConfigText.value = JSON.stringify(selectedRule.value.ruleConfig, null, 2) ?? '{}'
  }
}
async function createRun() {
  error.value = ''
  notice.value = ''
  if (scopeType.value === 'REGION' && (!regionId.value || Number(regionId.value) < 1)) {
    error.value = '区域范围必须填写有效的区域 ID。'
    return
  }
  if (scopeType.value === 'FACILITY_CATEGORY' &&
      (!facilityCategoryId.value || Number(facilityCategoryId.value) < 1)) {
    error.value = '设施分类范围必须填写有效的分类 ID。'
    return
  }
  runBusy.value = true
  try {
    const result = await predictionRuns.create({
      runType: runType.value,
      scopeType: scopeType.value,
      regionId: scopeType.value === 'REGION' ? Number(regionId.value) : null,
      facilityCategoryId: scopeType.value === 'FACILITY_CATEGORY' ? Number(facilityCategoryId.value) : null,
      dataCutoffAt: cutoffAt.value ? new Date(cutoffAt.value).toISOString() : null,
      simulation: simulation.value,
    }, crypto.randomUUID())
    notice.value = '预测批次已提交：' + result.data.runNo
    await loadRuns()
    await selectRun(result.data.id)
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    runBusy.value = false
  }
}
async function searchFacility() {
  error.value = ''
  if (!facilityId.value || Number(facilityId.value) < 1) {
    error.value = '请搜索并选择设施。'
    return
  }
  facilityBusy.value = true
  try {
    facility.value = (await predictionRuns.facility(Number(facilityId.value), 100)).data
  } catch (err) {
    error.value = messageOf(err)
    facility.value = null
  } finally {
    facilityBusy.value = false
  }
}
async function createDraft() {
  error.value = ''
  notice.value = ''
  let config: Record<string, unknown>
  try {
    const parsed: unknown = JSON.parse(ruleConfigText.value)
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('规则配置必须是 JSON 对象。')
    config = parsed as Record<string, unknown>
  } catch (err) {
    error.value = messageOf(err)
    return
  }
  if (!draftName.value.trim() || !draftReason.value.trim()) {
    error.value = '规则名称和创建原因不能为空。'
    return
  }
  ruleBusy.value = true
  try {
    const result = await predictionRules.create({
      name: draftName.value.trim(),
      description: draftDescription.value.trim() || null,
      ruleConfig: config,
      reason: draftReason.value.trim(),
    })
    notice.value = '规则草稿已创建，版本号：' + result.data.versionNo
    draftReason.value = ''
    await loadRules(rulePage.value)
    selectedRuleId.value = result.data.id
    chooseRule()
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    ruleBusy.value = false
  }
}
async function activateSelectedRule() {
  error.value = ''
  notice.value = ''
  if (!selectedRule.value || !activeRule.value) {
    error.value = '当前没有可用于版本比较的有效规则或未选择规则版本。'
    return
  }
  if (!activationConfirmed.value || !activationReason.value.trim()) {
    error.value = '请勾选二次确认并填写启用原因。'
    return
  }
  ruleBusy.value = true
  try {
    const result = await predictionRules.activate(selectedRule.value.id, {
      expectedActiveVersionId: activeRule.value.id,
      reason: activationReason.value.trim(),
      confirmed: true,
    })
    notice.value = '规则版本 ' + result.data.versionNo + ' 已激活。'
    activationReason.value = ''
    activationConfirmed.value = false
    await loadRules(rulePage.value)
    selectedRuleId.value = result.data.id
    chooseRule()
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    ruleBusy.value = false
  }
}
async function changeRulePage(next: number) {
  error.value = ''
  try {
    await loadRules(next)
  } catch (err) {
    error.value = messageOf(err)
  }
}
onMounted(loadAll)
const expanded=ref(true)
</script>

<template>
  <section class="predictions-page">
    <header class="page-heading">
      <div>
        <PageHeading>预测中心</PageHeading>
      </div>
      <button class="secondary" type="button" :disabled="loading" @click="loadAll">{{ loading ? '刷新中…' : '刷新数据' }}</button>
    </header>
    <p v-if="notice" class="notice" role="status">{{ notice }}</p>
    <p v-if="error" class="error" role="alert">{{ error }}</p>

    <section v-if="permissions.includes('PREDICTION_RUN')" class="card">
      <div class="section-heading"><div><h2>发起预测</h2></div></div>
      <form class="run-form" @submit.prevent="createRun">
        <label>预测类型<select v-model="runType"><option value="FACILITY_RISK">设施风险评分</option><option value="REGION_FORECAST">区域趋势预测</option></select></label>
        <label>预测范围<select v-model="scopeType"><option value="ALL">全校范围</option><option value="REGION">指定区域</option><option value="FACILITY_CATEGORY">指定设施分类</option></select></label>
        <label v-if="scopeType === 'REGION'">校区<select v-model="regionId"><option value="">请选择校区</option><option v-for="r in regionOptions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
        <label v-if="scopeType === 'FACILITY_CATEGORY'">设施分类<select v-model="facilityCategoryId"><option value="">请选择分类</option><option v-for="c in kinds" :value="String(c.id)" :key="c.id">{{c.name}}</option></select></label>
        <label>数据截止时间（可选）<input v-model="cutoffAt" type="datetime-local"></label>
        <label class="check-field"><input v-model="simulation" type="checkbox"> 模拟运行（不作为正式业务结果）</label>
        <div class="form-actions"><button type="submit" :disabled="runBusy">{{ runBusy ? '提交中…' : '提交预测任务' }}</button></div>
      </form>
    </section>

    <section class="card">
      <h2><button type="button" class="batch-toggle" :aria-expanded="expanded" @click="expanded=!expanded">预测批次 <span>{{runs.length}} 个批次 · {{expanded?'收起 ▴':'展开 ▾'}}</span></button></h2>
      <div v-show="expanded" class="batch-list">
      <div v-if="!runs.length" class="empty">暂无预测批次。</div>
      <div v-else class="table-wrap">
        <RecordSearch><table><thead><tr><th>批次编号</th><th>类型</th><th>来源</th><th>范围</th><th>运行模式</th><th>状态</th><th>处理数</th><th>创建时间</th><th></th></tr></thead>
          <tbody><tr v-for="run in runs" :key="run.id" :class="{ selected: selectedRun?.id === run.id }">
            <td>{{ run.runNo }}</td><td>{{ run.runType === 'FACILITY_RISK' ? '设施风险' : '区域预测' }}</td>
            <td>{{ statusText(run.runSource) }}</td><td>{{ formatScope(run) }}</td>
            <td><span v-if="run.isSimulation" class="simulation-badge">模拟验证</span><span v-else>正式</span></td>
            <td><span class="status" :class="'status-' + run.status.toLowerCase()">{{ statusText(run.status) }}</span></td>
            <td>{{ run.processedCount }} / {{ run.totalSampleCount }}</td><td>{{ formatDate(run.createdAt) }}</td>
            <td><button class="secondary small" type="button" @click="selectRun(run.id);expanded=false">查看</button></td>
          </tr></tbody>
        </table></RecordSearch>
      </div>
      </div>
    </section>

    <section v-if="selectedRun" class="card">
      <div class="section-heading"><div><h2>批次详情</h2><p>{{ selectedRun.runNo }} · 规则版本 V{{ selectedRun.ruleVersionId }}</p></div>
        <span v-if="selectedRun.isSimulation" class="simulation-badge">模拟验证 · 不写入正式预警</span><span class="status" :class="'status-' + selectedRun.status.toLowerCase()">{{ statusText(selectedRun.status) }}</span></div>
      <div class="metric-grid">
        <div><span>样本总数</span><strong>{{ selectedRun.totalSampleCount }}</strong></div>
        <div><span>已处理</span><strong>{{ selectedRun.processedCount }}</strong></div>
        <div><span>排除</span><strong>{{ selectedRun.excludedCount }}</strong></div>
        <div><span>快照数</span><strong>{{ selectedRun.snapshotCount }}</strong></div>
        <div><span>耗时</span><strong>{{ selectedRun.elapsedMs === null ? '—' : selectedRun.elapsedMs + ' ms' }}</strong></div>
        <div><span>数据截止</span><strong>{{ formatDate(selectedRun.dataCutoffAt) }}</strong></div>
      </div>
      <p v-if="selectedRun.errorSummary" class="error">{{ selectedRun.errorSummary }}</p>
      <div v-else class="risk-counts"><span v-for="[level, count] in sortedRiskCounts" :key="level" class="risk-pill" :class="riskClass(String(level))">{{ statusText(String(level)) }}：{{ count }}</span></div>
      <h3>预测快照</h3>
      <div v-if="!snapshots.length" class="empty">该批次尚无可展示的预测快照。</div>
      <div v-else class="table-wrap">
        <RecordSearch><table><thead><tr><th>对象</th><th>类型</th><th>{{selectedRun.runType==='REGION_FORECAST'?'预测故障数（起）':'风险分'}}</th><th>风险等级</th><th>数据质量</th><th>样本数</th><th>观察天数</th><th>周期</th></tr></thead>
          <tbody><tr v-for="snapshot in snapshots" :key="snapshot.id">
            <td>{{ targetLabel(snapshot) }}</td><td>{{ snapshot.snapshotType === 'FACILITY_RISK' ? '设施风险' : '区域预测' }}</td>
            <td v-if="snapshot.snapshotType==='REGION_FORECAST'">{{ snapshot.forecastValue?.toFixed(2) ?? '数据不足' }}</td>
            <td v-else>{{ snapshot.riskScore === null ? '—' : snapshot.riskScore.toFixed(2) }}</td>
            <td v-if="snapshot.snapshotType==='REGION_FORECAST' && snapshot.riskLevel==='OBSERVING'">{{ snapshot.forecastValue==null?'数据不足':'已预测' }}</td>
            <td v-else><span class="risk-pill" :class="riskClass(snapshot.riskLevel)">{{ snapshot.riskLevel ? statusText(snapshot.riskLevel) : '—' }}</span></td>
            <td>{{ statusText(snapshot.dataQualityStatus) }}</td><td>{{ snapshot.sampleCount }}</td><td>{{ snapshot.observationDays }}</td><td>{{ snapshot.periodStart }} 至 {{ snapshot.periodEnd }}</td>
          </tr></tbody>
        </table></RecordSearch>
      </div>
    </section>

    <section v-if="selectedRun && selectedRun.isSimulation" class="card simulation-preview">
      <div class="section-heading">
        <div><h2>模拟预警候选</h2><p>仅展示预测批次可能命中的预警规则，不创建正式预警，也不会发送通知。</p></div>
        <span class="simulation-badge">模拟验证</span>
      </div>
      <p v-if="simulationPreviewResult" class="simulation-note">{{ simulationPreviewResult.message }}</p>
      <p v-if="simulationPreviewResult?.truncated" class="error">当前仅展示前 200 条快照对应的候选预警，请缩小模拟范围后复核剩余数据。</p>
      <div v-if="!alertPreviews.length" class="empty">当前模拟批次未触发预警候选，或预测快照尚未生成。</div>
      <div v-else class="table-wrap">
        <RecordSearch><table><thead><tr><th>候选预警</th><th>对象</th><th>风险等级</th><th>{{selectedRun.runType==='REGION_FORECAST'?'预测故障数（起）':'风险分'}}</th><th>触发依据</th><th>规则版本</th></tr></thead>
          <tbody><tr v-for="item in alertPreviews" :key="item.previewId">
            <td>{{ previewAlertTypeText(item.alertType) }}</td><td>{{ previewTargetLabel(item) }}</td>
            <td><span class="risk-pill" :class="riskClass(item.riskLevel)">{{ statusText(item.riskLevel) }}</span></td>
            <td>{{ item.riskScore === null ? '—' : item.riskScore.toFixed(2) }}</td>
            <td>{{ item.explanation }}</td><td>V{{ item.ruleVersionId }}</td>
          </tr></tbody>
        </table></RecordSearch>
      </div>
    </section>

    <section class="card">
      <div class="section-heading"><div><h2>设施风险历史</h2></div></div>
      <form class="inline-form" @submit.prevent="searchFacility"><label>查找设施<input v-model="facilitySearch" placeholder="设施名称或编号" @input="lookup"></label>
      <label>匹配设施<select v-model="facilityId" required><option value="">{{matches.length?'请选择设施':facilitySearch?'未找到设施':'请先输入名称或编号'}}</option><option v-for="f in matches" :key="f.id" :value="String(f.id)">{{f.name}} · {{f.facilityNo}} · {{f.regionName}}</option></select></label><button v-if="more" class="secondary" type="button" @click="loadMore">更多匹配</button><button type="submit" :disabled="facilityBusy||!facilityId">{{ facilityBusy ? '查询中…' : '查询风险历史' }}</button></form>
      <div v-if="facility" class="facility-result">
        <h3>{{ facility.name }} <small>{{ facility.facilityNo }}</small></h3>
        <p>校区：{{regionOptions.find(r=>r.id===facility?.regionId)?.name||'—'}} · 状态：{{facility.status==='ACTIVE'?'在用':facility.status==='RETIRED'?'已退役':'停用'}}</p>
        <div v-if="facility.latestRisk" class="latest-risk"><strong>最新风险：{{ facility.latestRisk.riskScore === null ? '—' : facility.latestRisk.riskScore.toFixed(2) }}</strong><span class="risk-pill" :class="riskClass(facility.latestRisk.riskLevel)">{{ facility.latestRisk.riskLevel ? statusText(facility.latestRisk.riskLevel) : '—' }}</span></div>
        <div v-else class="empty">尚无该设施的预测快照。</div>
        <p>历史快照：{{ facility.riskHistory.length }} 条</p>
      </div>
    </section>

    <section v-if="manageRules" class="card">
      <div class="section-heading"><div><h2>规则版本管理</h2></div><span v-if="activeRule" class="active-rule">当前生效：V{{ activeRule.versionNo }} · {{ activeRule.name }}</span></div>
      <div class="rule-layout">
        <div>
          <label>规则版本<select v-model.number="selectedRuleId" @change="chooseRule"><option v-for="item in ruleItems" :key="item.id" :value="item.id">V{{ item.versionNo }} · {{ item.name }}{{ item.active ? '（生效中）' : '' }}</option></select></label>
          <Pager :page="rulePage" :total="ruleTotal" :size="ruleSize" @change="changeRulePage" />
          <label>规则配置 JSON<textarea v-model="ruleConfigText" rows="18" spellcheck="false"></textarea></label>
        </div>
        <div class="rule-forms">
          <h3>创建规则草稿</h3>
          <form @submit.prevent="createDraft">
            <label>规则名称<input v-model="draftName" maxlength="120" required></label>
            <label>说明<textarea v-model="draftDescription" rows="2" maxlength="1000"></textarea></label>
            <label>创建原因<textarea v-model="draftReason" rows="3" maxlength="1000" required></textarea></label>
            <button type="submit" :disabled="ruleBusy">{{ ruleBusy ? '处理中…' : '创建不可变草稿' }}</button>
          </form>
          <div class="activation-form"><h3>激活所选版本</h3><p v-if="selectedRule">所选版本：V{{ selectedRule.versionNo }} · {{ selectedRule.name }}</p>
            <label>激活原因<textarea v-model="activationReason" rows="3" maxlength="1000"></textarea></label>
            <label class="check-field"><input v-model="activationConfirmed" type="checkbox"> 我确认将所选版本设为当前生效规则</label>
            <button type="button" :disabled="ruleBusy || !selectedRule || selectedRule.active || !activeRule" @click="activateSelectedRule">{{ ruleBusy ? '处理中…' : '二次确认并激活' }}</button>
          </div>
        </div>
      </div>
    </section>
  </section>
</template>

<style scoped>
.predictions-page{display:grid;gap:18px;color:#1e293b}.page-heading,.section-heading{display:flex;align-items:flex-start;justify-content:space-between;gap:16px}.page-heading h1{margin:5px 0 8px;font-size:28px}.page-heading p,.section-heading p{margin:0;color:#64748b}.eyebrow{font-size:12px;letter-spacing:.08em;color:#64748b}.card{background:#fff;border:1px solid #dbe3ec;border-radius:12px;padding:18px;box-shadow:0 2px 8px #0f172a08}.card h2{margin:0 0 6px;font-size:19px}.card h3{margin:18px 0 10px;font-size:15px}.section-heading{margin-bottom:16px}.count,.active-rule{font-size:13px;color:#475569;background:#f1f5f9;border-radius:8px;padding:7px 10px}.run-form{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:14px;align-items:end}label{display:grid;gap:6px;font-size:13px;color:#475569}input,select,textarea{width:100%;min-width:0;border:1px solid #cbd5e1;border-radius:7px;padding:9px 10px;background:#fff;color:#0f172a;font:inherit}textarea{resize:vertical;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}.check-field{display:flex;align-items:center;gap:8px}.check-field input{width:auto}.form-actions{display:flex;align-items:center}button{border:1px solid #1d4ed8;background:#1d4ed8;color:white;border-radius:7px;padding:9px 13px;font:inherit;cursor:pointer}button.secondary{background:#fff;color:#334155;border-color:#cbd5e1}button.small{padding:6px 9px;font-size:12px}button:disabled{opacity:.45;cursor:not-allowed}.table-wrap{overflow:auto}table{width:100%;border-collapse:collapse;font-size:13px;white-space:nowrap}th,td{text-align:left;padding:10px 9px;border-bottom:1px solid #e2e8f0}th{font-weight:600;color:#64748b;background:#f8fafc}tr.selected{background:#eff6ff}.status,.risk-pill{display:inline-flex;align-items:center;border-radius:999px;padding:4px 8px;font-size:12px;background:#f1f5f9;color:#475569}.status-succeeded{background:#dcfce7;color:#166534}.status-failed{background:#fee2e2;color:#991b1b}.status-running{background:#dbeafe;color:#1d4ed8}.risk-high,.risk-critical{background:#fee2e2;color:#991b1b}.risk-medium{background:#fef3c7;color:#92400e}.risk-low{background:#dcfce7;color:#166534}.risk-observing,.risk-muted{background:#f1f5f9;color:#64748b}.metric-grid{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:10px;margin:14px 0}.metric-grid>div{padding:12px;background:#f8fafc;border-radius:8px;display:grid;gap:6px}.metric-grid span{font-size:12px;color:#64748b}.metric-grid strong{font-size:16px;overflow-wrap:anywhere}.risk-counts{display:flex;gap:8px;flex-wrap:wrap;margin:12px 0}.inline-form{display:flex;align-items:end;gap:12px;max-width:520px}.inline-form label{flex:1}.facility-result{margin-top:16px;padding:14px;background:#f8fafc;border-radius:8px}.facility-result h3{margin:0 0 6px}.facility-result h3 small{font-size:12px;color:#64748b;font-weight:400}.latest-risk{display:flex;align-items:center;gap:10px;margin:10px 0}.rule-layout{display:grid;grid-template-columns:minmax(0,1.2fr) minmax(280px,.8fr);gap:20px}.rule-layout>div{min-width:0}.pagination{display:flex;align-items:center;justify-content:space-between;gap:10px;margin:12px 0;font-size:12px;color:#64748b}.rule-forms{display:grid;gap:16px;align-content:start}.rule-forms h3{margin:0 0 10px}.rule-forms form,.activation-form{display:grid;gap:10px;padding:14px;background:#f8fafc;border:1px solid #e2e8f0;border-radius:9px}.activation-form{margin-top:4px}.empty{padding:18px;color:#64748b;background:#f8fafc;border-radius:8px}.notice{padding:10px 12px;background:#ecfdf5;color:#166534;border-radius:8px}.error{padding:10px 12px;background:#fef2f2;color:#991b1b;border-radius:8px}@media(max-width:900px){.run-form{grid-template-columns:repeat(2,minmax(0,1fr))}.metric-grid{grid-template-columns:repeat(3,minmax(0,1fr))}.rule-layout{grid-template-columns:1fr}}@media(max-width:560px){.page-heading,.section-heading{flex-direction:column}.run-form{grid-template-columns:1fr}.metric-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.inline-form{flex-direction:column;align-items:stretch}}
</style>

<style scoped>
.simulation-badge {
  display: inline-flex;
  align-items: center;
  padding: 4px 9px;
  border: 1px solid #c58b36;
  border-radius: 999px;
  color: #8a5b16;
  background: #fff7e8;
  font-size: 12px;
  font-weight: 650;
}
.simulation-note {
  margin: 0 0 12px;
  color: var(--muted, #64748b);
  font-size: 13px;
}
</style>

<style scoped>
.batch-toggle{display:flex;justify-content:space-between;width:100%;background:transparent;color:inherit;font:inherit;border:0;padding:6px 0}
.batch-toggle span{font-size:14px;color:#276c62}
.batch-list{max-height:340px;overflow:auto;overscroll-behavior:contain}
</style>
