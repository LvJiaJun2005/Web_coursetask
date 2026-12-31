<script setup lang="ts">
import Pager from "./Pager.vue"
import {catalog,type RegionEntry} from "../api"
import PageHeading from "./PageHeading.vue"
import RecordSearch from "./RecordSearch.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  errorMessage, faultAlerts, type FaultAlert, type FaultAlertAction,
  type FaultAlertSnapshot,
} from '../api'

const route = useRoute()
const router = useRouter()
const items = ref<FaultAlert[]>([])
const selected = ref<FaultAlert | null>(null)
const actions = ref<FaultAlertAction[]>([])
const snapshots = ref<FaultAlertSnapshot[]>([])
const statusFilter = ref(route.query.todo?'TODO':'')
const typeFilter = ref('')
const regionFilter = ref('')
const actionType = ref('CONFIRM')
const reason = ref('')
const note = ref('')
const busy = ref(false)
const detailBusy = ref(false)
const actionBusy = ref(false)
const error = ref('')
const notice = ref('')

const statusNames:Record<string,string> = {
  PENDING_CONFIRMATION:'待确认',CONFIRMED:'已确认',PROCESSING:'处理中',RESOLVED:'已解决',IGNORED:'已忽略',
}
const typeNames:Record<string,string> = {
  FACILITY_HIGH_RISK:'设施高风险',FACILITY_REPEAT_FAULT:'重复故障',
  REGION_TREND_ANOMALY:'区域趋势异常',REGION_HIGH_RATE:'区域高故障率',
}
const actionNames:Record<string,string> = {
  SYSTEM_TRIGGERED:'系统触发',SYSTEM_REFRESH:'系统刷新',RESOLUTION_REVIEW_REQUIRED:'要求人工复核',
  CONFIRM:'确认预警',START_PROCESSING:'开始处理',RESOLVE:'解决预警',IGNORE:'忽略预警',
  ESCALATE:'人工升级',COMMENT:'添加备注',
}
const actionOptions = computed(() => {
  const status = selected.value?.status
  const options:{value:string;label:string}[] = []
  if (status === 'PENDING_CONFIRMATION') options.push({value:'CONFIRM',label:'确认预警'},{value:'IGNORE',label:'忽略预警'})
  if (status === 'CONFIRMED') options.push({value:'START_PROCESSING',label:'开始处理'},{value:'RESOLVE',label:'解决预警'})
  if (status === 'PROCESSING') options.push({value:'RESOLVE',label:'解决预警'})
  if (status && ['PENDING_CONFIRMATION','CONFIRMED','PROCESSING'].includes(status))
    options.push({value:'ESCALATE',label:'升级预警'})
  if (status) options.push({value:'COMMENT',label:'添加备注'})
  return options
})
function pretty(d:Record<string,unknown>){
 if(typeof d.explanation==='string'&&d.explanation.trim())return d.explanation
 const parts=[d.source==='REGION_FORECAST'?'区域故障预测触发了预警':d.source==='FACILITY_RISK'?'设施风险评估触发了预警':'已记录预警依据']
 if(d.sameFacilitySameFaultCategoryNewWorkOrderCount!=null) parts.push((d.windowDays?'最近 '+d.windowDays+' 天内，':'')+'该设施同类故障新增工单 '+d.sameFacilitySameFaultCategoryNewWorkOrderCount+' 张')
 if(d.featureScore!=null)parts.push('该项风险得分为 '+d.featureScore)
 if(d.snapshotId)parts.push('对应评估记录编号为 '+d.snapshotId)
 return parts.join('。')+'。'
}
function date(value:string|null|undefined) { return value ? new Date(value).toLocaleString() : '—' }
function statusName(value:string|null|undefined) { return value ? (statusNames[value]||value) : '新建' }
function riskName(value:string) { return ({LOW:'低',MEDIUM:'中',HIGH:'高',CRITICAL:'严重'} as Record<string,string>)[value]||value }
function routeAlertId() {
  const raw = route.query.alertId
  const value = Array.isArray(raw) ? raw[0] : raw
  const id = Number(value)
  return Number.isSafeInteger(id) && id > 0 ? id : null
}

const listPanel=ref<HTMLElement|null>(null)
const regions=ref<RegionEntry[]>([])
const page=ref(1), total=ref(0)
async function loadList(next=page.value) {
  if (busy.value) return
  busy.value = true
  error.value = ''
  const params = new URLSearchParams({page:String(next),size:'20'})
  if (statusFilter.value) params.set('status',statusFilter.value)
  if (typeFilter.value) params.set('alertType',typeFilter.value)
  if (regionFilter.value.trim()) params.set('regionId',regionFilter.value.trim())
  try {
    const result = await faultAlerts.list(params)
    items.value = result.data.items
    listPanel.value?.scrollTo(0,0);page.value=result.data.page;total.value=result.data.total
  } catch (e) { error.value = errorMessage(e) }
  finally { busy.value = false }
}

async function loadDetail(id:number) {
  if (!Number.isSafeInteger(id) || id <= 0) return
  detailBusy.value = true
  error.value = ''
  try {
    const [detailResult,actionResult,snapshotResult] = await Promise.all([
      faultAlerts.detail(id),faultAlerts.actions(id),faultAlerts.snapshots(id),
    ])
    selected.value = detailResult.data
    actions.value = actionResult.data
    snapshots.value = snapshotResult.data
  } catch (e) { error.value = errorMessage(e) }
  finally { detailBusy.value = false }
}

async function openAlert(id:number) {
  if (routeAlertId() === id) { await loadDetail(id); return }
  await router.replace({path:'/admin/alerts',query:{...route.query,alertId:String(id)}})
}
async function openPrevious() {
  const previousId = selected.value?.previousAlertId
  if (previousId) await openAlert(previousId)
}

async function refresh() {
  await loadList()
  const id = routeAlertId()
  if (id) await loadDetail(id)
}

async function submitAction() {
  if (!selected.value || !reason.value.trim() || actionBusy.value) return
  actionBusy.value = true
  error.value = ''
  notice.value = ''
  try {
    const alertId = selected.value.id
    await faultAlerts.act(alertId,{
      actionType:actionType.value as 'CONFIRM'|'START_PROCESSING'|'RESOLVE'|'IGNORE'|'ESCALATE'|'COMMENT',
      reason:reason.value.trim(),note:note.value.trim()||null,
    },crypto.randomUUID())
    reason.value = ''
    note.value = ''
    notice.value = '已保存处置结果。'
    await loadDetail(alertId)
    await loadList()
  } catch (e) { error.value = errorMessage(e) }
  finally { actionBusy.value = false }
}

watch(actionOptions,(options)=>{
  if (options.length && !options.some(option=>option.value===actionType.value))
    actionType.value = options[0].value
},{immediate:true})
watch(()=>route.query.alertId,()=>{
  const id = routeAlertId()
  if (id) void loadDetail(id)
  else { selected.value=null;actions.value=[];snapshots.value=[] }
})
onMounted(async()=>{
  void catalog.regions().then(data=>regions.value=data).catch(e=>error.value=errorMessage(e))
  await loadList()
  const id = routeAlertId()
  if (id) await loadDetail(id)
})
function alertReason(reason:string,note?:string|null){
 const batch=note?.match(/^predictionRunId=(\d+)/)?.[1]
 const prefix=batch?'第 '+batch+' 批预测':'本次预测'
 if(reason.startsWith('A prediction run met'))return prefix+'结果达到预警条件，系统已创建预警，等待确认。'
 if(reason.startsWith('A newer qualifying'))return prefix+'结果仍达到预警条件，系统已更新这条预警。'
 if(reason.startsWith('A newer prediction'))return prefix+'结果已低于预警阈值。'
 if(reason.startsWith('The alert remained'))return '连续两批预测结果低于预警阈值，请人工复核。'
 return reason
}
</script>

<template>
  <section class="panel alert-page">
    <div class="section-head">
      <div>

        <PageHeading>故障预警中心</PageHeading>
        
      </div>
      <button class="secondary" :disabled="busy||detailBusy" @click="refresh">刷新</button>
    </div>



    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>

    <div class="alert-layout">
      <div ref="listPanel" class="alert-list">    <form class="filters" @submit.prevent="loadList(1)">
      <label>处置状态
        <select v-model="statusFilter"><option value="TODO">待处理预警</option>
          <option value="">全部状态</option>
          <option value="PENDING_CONFIRMATION">待确认</option>
          <option value="CONFIRMED">已确认</option>
          <option value="PROCESSING">处理中</option>
          <option value="RESOLVED">已解决</option>
          <option value="IGNORED">已忽略</option>
        </select>
      </label>
      <label>预警类型
        <select v-model="typeFilter">
          <option value="">全部类型</option>
          <option value="FACILITY_HIGH_RISK">设施高风险</option>
          <option value="FACILITY_REPEAT_FAULT">重复故障</option>
          <option value="REGION_TREND_ANOMALY">区域趋势异常</option>
          <option value="REGION_HIGH_RATE">区域高故障率</option>
        </select>
      </label>
      <label>校区
        <select v-model="regionFilter"><option value="">全部校区</option><option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select>
      </label>
      <button class="primary" type="submit" :disabled="busy">查询</button>
    </form>
        <div class="list-head"><strong>预警记录</strong><span>{{total+" 条"}}</span></div>
        <p v-if="busy&&!items.length" class="muted">正在加载预警…</p>
        <p v-else-if="!items.length" class="empty">当前筛选条件下没有预警。</p>
        <button v-for="item in items" :key="item.id" class="alert-row"
          :class="{active:selected?.id===item.id}" @click="openAlert(item.id)">
          <span class="row-top"><strong>{{typeNames[item.alertType]||item.alertType}}</strong><span :class="['risk',item.riskLevel.toLowerCase()]">{{riskName(item.riskLevel)}}</span></span>
          <span>{{item.targetType==='FACILITY'?'设施':'区域'}} #{{item.targetId}} · {{item.targetRegionName}}</span>
          <span><span class="tag" :data-state="item.status">{{statusName(item.status)}}</span> · 触发 {{item.occurrenceCount}} 次</span>
          <time>{{date(item.lastTriggeredAt)}}</time>
        </button>
        <Pager compact v-if="total" :page="page" :size="20" :total="total" :busy="busy" @change="loadList($event)" />
      </div>

      <div class="alert-detail">
        <p v-if="!selected&&!detailBusy" class="empty">请选择预警</p>
        <p v-if="detailBusy" class="muted">正在加载预警详情…</p>
        <template v-if="selected">
          <div class="detail-head">
            <div>
              <span class="eyebrow">{{selected.alertNo}}</span>
              <h2>{{typeNames[selected.alertType]||selected.alertType}}</h2>
              <p class="muted">{{selected.targetRegionName}} · {{selected.targetType==='FACILITY'?'设施':'区域'}} #{{selected.targetId}}</p>
            </div>
            <span :class="['risk',selected.riskLevel.toLowerCase()]">{{riskName(selected.riskLevel)}}</span>
          </div>
          <dl class="facts">
            <div><dt>处置状态</dt><dd><span class="tag" :data-state="selected.status">{{statusName(selected.status)}}</span></dd></div>
            <div><dt>风险分数</dt><dd>{{selected.riskScore===null?'—':selected.riskScore}}</dd></div>
            <div><dt>累计触发</dt><dd>{{selected.occurrenceCount}} 次</dd></div>
            <div><dt>连续低于阈值</dt><dd>{{selected.consecutiveBelowThresholdRuns}} 次</dd></div>
            <div><dt>首次触发</dt><dd>{{date(selected.firstTriggeredAt)}}</dd></div>
            <div><dt>最近触发</dt><dd>{{date(selected.lastTriggeredAt)}}</dd></div>
          </dl>
          <p v-if="selected.previousAlertId" class="muted">
            前一条已关闭预警：
            <button class="text-button" @click="openPrevious">#{{selected.previousAlertId}}</button>
          </p>

          <section class="subsection">
            <h3>处置动作</h3>
            <form class="action-form" @submit.prevent="submitAction">
              <label>动作
                <select v-model="actionType">
                  <option v-for="option in actionOptions" :key="option.value" :value="option.value">{{option.label}}</option>
                </select>
              </label>
              <label>原因 / 备注（必填）
                <textarea v-model="reason" rows="2" maxlength="2000" required placeholder="填写核实依据或处置原因"></textarea>
              </label>
              <label>补充说明（可选）
                <textarea v-model="note" rows="2" maxlength="3000" placeholder="可填写后续跟进信息"></textarea>
              </label>
              <button class="primary" type="submit" :disabled="actionBusy||!reason.trim()">
                {{actionBusy?'提交中…':'提交处置动作'}}
              </button>
            </form>
          </section>

          <section class="subsection">
            <h3>预警依据</h3>
            <details><summary>最新触发详情</summary><p>{{pretty(selected.triggerDetails)}}</p></details>
            <RecordSearch><div v-for="snapshot in snapshots" :key="snapshot.id" class="history-card">
              <strong>预测批次 #{{snapshot.runId}} · {{riskName(snapshot.riskLevel)}}</strong>
              <span>分数：{{snapshot.riskScore===null?'—':snapshot.riskScore}} · {{date(snapshot.snapshotAt)}}</span>
              <details><summary>查看该次依据</summary><p>{{pretty(snapshot.triggerDetails)}}</p></details>
            </div></RecordSearch>
          </section>

          <section class="subsection">
            <h3>处置时间轴</h3>
            <RecordSearch><article v-for="action in actions" :key="action.id" class="history-card">
              <div class="row-top"><strong>{{actionNames[action.actionType]||action.actionType}}</strong><time>{{date(action.createdAt)}}</time></div>
              <p class="muted">{{statusName(action.fromStatus)}} → {{statusName(action.toStatus)}} · {{action.actorName||'系统'}}</p>
              <p>{{alertReason(action.reason,action.actionNote)}}</p>
              <p v-if="action.actionNote&&!action.actionNote.startsWith('predictionRunId=')" class="muted">{{action.actionNote}}</p>
            </article></RecordSearch>
            <p v-if="!actions.length" class="muted">暂无处置动作。</p>
          </section>
        </template>
      </div>
    </div>
  </section>
</template>

<style scoped>
.filters{display:flex;gap:12px;align-items:end;flex-wrap:wrap;padding:14px 0;border-bottom:1px solid var(--border,#d7dee8)}
.filters label,.action-form label{display:grid;gap:6px;min-width:150px;font-size:.9rem}
.filters input,.filters select,.action-form select,.action-form textarea{border:1px solid var(--border,#d7dee8);border-radius:8px;padding:9px;background:var(--surface,#fff);color:inherit}
.alert-layout{display:grid;grid-template-columns:minmax(260px,.8fr) minmax(360px,1.5fr);gap:18px;margin-top:18px}
.alert-list,.alert-detail{min-width:0}
.list-head,.row-top,.detail-head{display:flex;align-items:center;justify-content:space-between;gap:12px}
.list-head{padding:8px 0;color:var(--muted,#667085);font-size:.9rem}
.alert-row{display:grid;gap:6px;width:100%;text-align:left;padding:13px;margin:8px 0;border:1px solid var(--border,#d7dee8);border-radius:10px;background:var(--surface,#fff);color:inherit;cursor:pointer}
.alert-row.active{border-color:#3478c9;background:var(--surface-raised,#f5f9ff)}
.alert-row>span:not(.row-top),.alert-row time{font-size:.82rem;color:var(--muted,#667085)}
.risk{display:inline-flex;border-radius:999px;padding:4px 9px;font-size:.78rem;white-space:nowrap;background:#edf1f5;color:#475467}
.risk.high{background:#fff1e8;color:#a63f08}.risk.critical{background:#feeceb;color:#a51d1d}
.risk.medium{background:#fff7df;color:#8a5a00}.risk.low{background:#eaf5ee;color:#216e42}
.detail-head{align-items:flex-start;margin-bottom:12px}.detail-head h2{margin:4px 0}
.facts{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;margin:14px 0}
.facts div{background:var(--surface-raised,#f7f9fc);border-radius:8px;padding:10px;min-width:0}
.facts dt{font-size:.78rem;color:var(--muted,#667085)}.facts dd{margin:5px 0 0;font-weight:600;overflow-wrap:anywhere}
.subsection{border-top:1px solid var(--border,#d7dee8);padding-top:14px;margin-top:18px}
.subsection h3{font-size:1rem;margin:0 0 12px}
.action-form{display:grid;gap:10px}.action-form label{min-width:0}
.action-form textarea{resize:vertical;font:inherit}
.action-form button{justify-self:start}
.history-card{border:1px solid var(--border,#d7dee8);border-radius:9px;padding:11px;margin:9px 0;display:grid;gap:6px}
.history-card p{margin:0;white-space:pre-wrap}.history-card span,.history-card time{font-size:.82rem;color:var(--muted,#667085)}
details{margin:8px 0}summary{cursor:pointer;color:var(--muted,#667085)}
pre{max-height:280px;overflow:auto;white-space:pre-wrap;overflow-wrap:anywhere;background:var(--surface-raised,#f7f9fc);padding:10px;border-radius:8px;font-size:.78rem}
.empty{padding:22px;text-align:center;color:var(--muted,#667085)}
.text-button{border:0;background:none;color:#205a96;text-decoration:underline;cursor:pointer}
@media(max-width:900px){.alert-layout{grid-template-columns:1fr}.facts{grid-template-columns:repeat(2,minmax(0,1fr))}}
</style>

<style scoped>
.alert-page{display:flex;flex-direction:column;height:100%;min-height:0;overflow:hidden}
.alert-layout{flex:1;min-height:0;grid-template-columns:clamp(290px,25vw,410px) minmax(0,1fr)}
.alert-list,.alert-detail{overflow:auto;overscroll-behavior:contain;min-height:0;padding:0 12px 18px;scrollbar-gutter:stable}
.list-head{position:sticky;top:0;background:white;padding:8px 0;z-index:1}
.alert-detail{border-left:1px solid #dde7eb;padding-left:20px}
</style>

<style scoped>
.alert-list .filters{position:sticky;top:0;z-index:3;background:white;display:grid;grid-template-columns:1fr 1fr;gap:8px;padding-bottom:10px}
.alert-list .filters label,.alert-list .filters input,.alert-list .filters select{min-width:0;width:100%}
.alert-list .list-head{position:static}
</style>
