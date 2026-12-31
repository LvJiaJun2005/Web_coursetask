<script setup lang="ts">
const recordNames:Record<string,string>={TASK_ACCEPTED:'确认接收派单',STARTED:'开始维修',ARRIVAL_CONFIRMED:'到场确认',INSPECTION:'现场检查',MEASURE:'测量记录',NOTE:'维修备注',CORRECTION:'记录更正'}
const outcomeNames:Record<string,string>={PASS:'符合要求',FAIL:'未通过',NOT_APPLICABLE:'不适用'}
import {useDraft,bindDraft} from '../draft'
import PageHeading from "./PageHeading.vue"
import AttachmentPreview from "./AttachmentPreview.vue"
import { computed, onMounted, ref } from 'vue'
import { acceptance, repairs } from '../api'
import type { AcceptanceCheckAnswer, AcceptanceDetail, AcceptancePendingItem, RepairAttachment, RepairRound } from '../api'

const tasks=ref<AcceptancePendingItem[]>([])
const selectedId=ref<number|null>(null)
const detail=ref<AcceptanceDetail|null>(null)
const rounds=ref<RepairRound[]>([])
const attachments=ref<RepairAttachment[]>([])
const checks=ref<AcceptanceCheckAnswer[]>([])
const opinion=useDraft('opinion',()=>detail.value?.latestRound?.id)
const rejectionReason=useDraft('reject',()=>detail.value?.latestRound?.id)
const loading=ref(false)
const submitting=ref(false)
const error=ref('')
const notice=ref('')
const pendingIdempotency=ref<Record<string,string>>({})
function commandSlot(scope:string,payload:unknown){return `${scope}:${JSON.stringify(payload)}`}
function commandKey(scope:string,payload:unknown){
  const slot=commandSlot(scope,payload)
  const existing=pendingIdempotency.value[slot]
  if(existing)return existing
  const key=crypto.randomUUID()
  pendingIdempotency.value={...pendingIdempotency.value,[slot]:key}
  return key
}
function clearCommandKey(scope:string,payload:unknown){
  const next={...pendingIdempotency.value}
  delete next[commandSlot(scope,payload)]
  pendingIdempotency.value=next
}

const selectedRound=computed(()=>detail.value?.latestRound
  ?rounds.value.find(round=>round.id===detail.value?.latestRound?.id)||null:null)
const failedCount=computed(()=>checks.value.filter(item=>item.result==='FAIL').length)
const canAccept=computed(()=>checks.value.length>0&&failedCount.value===0
  &&checks.value.every(item=>item.result!=='NOT_APPLICABLE'||!!item.note?.trim()))
const canReject=computed(()=>failedCount.value>0&&!!rejectionReason.value.trim()
  &&checks.value.every(item=>!['FAIL','NOT_APPLICABLE'].includes(item.result)||!!item.note?.trim()))

function explainError(value:unknown) {
  return value instanceof Error?value.message:'操作失败，请刷新后重试。'
}

import {useRoute} from 'vue-router'
const target=Number(useRoute().query.order)
const waiting=ref<NonNullable<Awaited<ReturnType<typeof acceptance.pending>>['waiting']>>([])
const planned=ref<(typeof waiting.value)[number]|null>(null)
const stages:Record<string,string>={PENDING_DISPATCH:'待派发',DISPATCHED:'已派发',IN_PROGRESS:'维修中',REWORKING:'返修中'}
function preview(item:(typeof waiting.value)[number]){
  selectedId.value=null;detail.value=null;planned.value=item
}
async function loadPending(preferredId?:number) {
  loading.value=true;error.value=''
  try {
    const result=await acceptance.pending()
    tasks.value=result.data
    waiting.value=result.waiting??[]
    planned.value=null
    const reserved=waiting.value.find(x=>x.workOrderId===preferredId)
    if(reserved){preview(reserved);return}
    if(preferredId&&!tasks.value.some(x=>x.workOrderId===preferredId)){
      detail.value=null;selectedId.value=null;error.value='当前没有可操作的验收任务，请确认维修进度或查看验收历史。';return
    }
    const next=preferredId&&result.data.some(item=>item.workOrderId===preferredId)
      ?preferredId:(selectedId.value&&result.data.some(item=>item.workOrderId===selectedId.value)
        ?selectedId.value:(result.data[0]?.workOrderId??null))
    selectedId.value=next
    if(next)await loadDetail(next)
    else {detail.value=null;rounds.value=[];attachments.value=[];checks.value=[]}
  } catch(e) {error.value=explainError(e)}
  finally {loading.value=false}
}

async function loadDetail(id:number) {
  error.value=''
  try {
    const [detailResult,roundResult]=await Promise.all([acceptance.detail(id),repairs.rounds(id)])
    if(selectedId.value!==id)return
    detail.value=detailResult.data
    rounds.value=roundResult.data.items
    const roundId=detailResult.data.latestRound?.id
    const evidence=roundId?(await repairs.attachments(roundId)).data:[]
    if(selectedId.value!==id)return
    attachments.value=evidence
    checks.value=detailResult.data.checkItems.map(item=>({
      itemCode:item.itemCode,result:'PASS',note:null
    }))


  } catch(e) {if(selectedId.value!==id)return;error.value=explainError(e);detail.value=null;rounds.value=[];attachments.value=[]}
}

async function selectTask(id:number) {
  planned.value=null
  selectedId.value=id
  await loadDetail(id)
}

function checkFor(itemCode:string):AcceptanceCheckAnswer {
  return checks.value.find(check=>check.itemCode===itemCode)
    ??{itemCode,result:'PASS',note:null}
}
function setCheckResult(itemCode:string,value:string) {
  const item=checks.value.find(check=>check.itemCode===itemCode)
  if(item&&['PASS','FAIL','NOT_APPLICABLE'].includes(value))
    item.result=value as AcceptanceCheckAnswer['result']
}
function setCheckNote(item:AcceptanceCheckAnswer,value:string) {
  const current=checks.value.find(check=>check.itemCode===item.itemCode)
  if(current)current.note=value
}

async function submitDecision(value:'ACCEPT'|'REJECT') {
  if(!detail.value||!selectedId.value)return
  if(value==='ACCEPT'&&!canAccept.value)return
  if(value==='REJECT'&&!canReject.value)return
  submitting.value=true;error.value='';notice.value=''
  try {
    const body={
      decision:value,
      opinion:opinion.value.trim(),
      rejectionReason:value==='REJECT'?rejectionReason.value.trim():null,
      checks:checks.value.map(item=>({...item,note:item.note?.trim()||null}))
    }
    const scope=`acceptance-decision:${selectedId.value}`
    const payload=[selectedId.value,detail.value.rowVersion,body]
    const key=commandKey(scope,payload)
    await acceptance.decide(selectedId.value,detail.value.rowVersion,body,key)
    clearCommandKey(scope,payload)
    opinion.value=rejectionReason.value=''
    notice.value=value==='ACCEPT'?'验收通过，工单已关闭。':'验收未通过，工单已进入返修流程。'
    await loadPending()
    if(!tasks.value.length)detail.value=null
  } catch(e) {error.value=explainError(e)}
  finally {submitting.value=false}
}

onMounted(()=>loadPending(target))
const queryText=ref('')
</script>

<template>
  <section class="acceptance-page">
    <div class="section-head">
      <div>
        <span class="eyebrow">专业验收</span>
        <PageHeading>我的待验收工单</PageHeading>
        
      </div>
      <button class="secondary" :disabled="loading" @click="loadPending()">刷新任务</button>
    </div>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="error" class="error" role="alert">{{error}}</p>

    <div class="acceptance-layout">
      <aside class="panel task-list">
        <div class="middle-search"><div class="section-head"><h2>待验收列表</h2><span class="count">{{tasks.length}}</span></div>
        <input data-guide-field="queryText" v-model.trim="queryText" placeholder="工单、设施、校区或维修人员"></div>
        <button v-for="task in tasks.filter(x=>[x.workOrderNo,x.facilityName,x.facilityNo,x.regionName,x.technicianName].join().toLowerCase().includes(queryText.toLowerCase()))" :key="task.workOrderId" type="button"
          class="task-item" :class="{selected:selectedId===task.workOrderId}"
          data-tip="inspect" @click="selectTask(task.workOrderId)">
          <strong>{{task.workOrderNo}}</strong>
          <span>{{task.facilityName}} · {{task.facilityNo}}</span>
          <span>{{task.regionName}} · 第 {{task.roundNo}} 轮</span>
          <small>维修人员：{{task.technicianName}}</small>
          <small>提交时间：{{new Date(task.submittedAt).toLocaleString()}}</small>
        </button>
        <p v-if="!tasks.length&&!loading" class="muted">目前没有分配给你的待验收任务。</p>
        <h3>待维修完成 · {{waiting.length}}</h3>
        <button v-for="item in waiting.filter(x=>[x.workOrderNo,x.facilityName,x.regionName].join().toLowerCase().includes(queryText.toLowerCase()))" :key="item.workOrderId" class="task-item" :class="{selected:planned===item}" @click="preview(item)">
          <strong>{{item.workOrderNo}}</strong>{{item.regionName}} · {{item.facilityName}}
          <span class="tag" :data-state="item.status">{{stages[item.status]}}</span>
        </button>
      </aside>

      <main v-if="detail" class="panel detail-panel">
        <div class="section-head">
          <div>
            <span class="eyebrow">工单 {{detail.workOrderNo}}</span>
            <h2>第 {{detail.latestRound?.roundNo??'-'}} 轮维修结果</h2>
          </div>
          <span class="state-pill">等待验收</span>
        </div>
        <div v-if="detail.latestRound" class="result-grid">
          <div><small>维修人员</small><strong>{{detail.latestRound.technicianName}}</strong></div>
          <div><small>维修开始</small><strong>{{new Date(detail.latestRound.startedAt).toLocaleString()}}</strong></div>
          <div><small>结果提交</small><strong>{{detail.latestRound.submittedAt?new Date(detail.latestRound.submittedAt).toLocaleString():'-'}}</strong></div>
        </div>

        <section v-if="detail.latestRound" class="editor">
          <h3>维修结果</h3>
          <label>故障诊断<textarea :value="detail.latestRound.diagnosis||''" readonly /></label>
          <label>处理措施<textarea :value="detail.latestRound.actionTaken||''" readonly /></label>
          <label>结果说明<textarea :value="detail.latestRound.resultSummary||''" readonly /></label>
        </section>

        <section v-if="selectedRound" class="editor">
          <h3>维修过程与安全记录</h3>
          <div v-for="record in selectedRound.records" :key="record.id" class="timeline-entry">
            <strong>{{recordNames[record.recordType] || '维修记录'}}</strong><span>{{new Date(record.createdAt).toLocaleString()}}</span>
            <p>{{record.content}}</p>
          </div>
          <p v-if="selectedRound.safetyAssessment" class="notice">
            最近一次安全检查：{{selectedRound.safetyAssessment.assessmentStatus==='CLEARED'?'已通过':'未通过'}}
          </p>
          <ul v-if="selectedRound.safetyAssessment" class="safety-list">
            <li v-for="item in selectedRound.safetyAssessment.checks" :key="item.itemCode">
              {{item.label}}：{{outcomeNames[item.outcome] || '待核实'}}<small v-if="item.explanation">（{{item.explanation}}）</small>
            </li>
          </ul>
        </section>

        <section class="editor">
          <h3>维修证据</h3>
          <div v-if="attachments.length" class="evidence-compare">
            <div v-for="kind in ['ARRIVAL','REPAIR_RESULT']" :key="kind">
              <h4>{{kind==='ARRIVAL'?'到场现场':'维修完成后'}}</h4>
              <p v-if="!attachments.some(a=>a.evidenceType===kind)">暂无照片</p>
              <div v-for="item in attachments.filter(a=>a.evidenceType===kind)" :key="item.id">
                <AttachmentPreview thumbnail :file="item" :round-id="item.repairRoundId" />
                <small>{{item.fileName}}</small>
              </div>
            </div>
          </div>
          <p v-else class="muted">当前轮次没有可查看的已发布证据。</p>
        </section>

        <section class="editor">
          <h3>验收检查表</h3>
          <p class="muted">关键检查项必须通过；不适用项和未通过项必须填写说明。</p>
          <div v-for="item in detail.checkItems" :key="item.itemCode" class="acceptance-check">
            <div>
              <strong>{{item.label}}</strong>
              <small>{{item.critical?'关键检查项':'一般检查项'}}</small>
            </div>
            <select :value="checkFor(item.itemCode).result"
              @change="setCheckResult(item.itemCode,($event.target as HTMLSelectElement).value)">
              <option value="PASS">通过</option>
              <option value="FAIL">未通过</option>
              <option v-if="!item.critical" value="NOT_APPLICABLE">不适用</option>
            </select>
            <textarea v-if="['FAIL','NOT_APPLICABLE'].includes(checkFor(item.itemCode).result)"
              :value="checkFor(item.itemCode).note||''"
              placeholder="填写原因或证据说明"
              @input="setCheckNote(checkFor(item.itemCode),($event.target as HTMLTextAreaElement).value)" />
          </div>
          <button type="button" class="secondary" v-if="!failedCount&&!opinion" @click="opinion='已核对维修结果、现场证据及安全记录。'">填入常用核对意见</button>
          <label>验收意见<textarea data-guide-field="opinion" v-model="opinion" maxlength="2000" required /></label>
          <template v-if="failedCount"><div class="quick-terms"><button type="button" class="secondary" v-for="t in ['故障仍存在','维修质量不达标','存在安全隐患','结果与现场不符']" :key="t" @click="rejectionReason+=(rejectionReason?'，':'')+t">{{t}}</button></div><label>返修原因（必填）<textarea data-guide-field="rejectionReason" v-model="rejectionReason" maxlength="1000" /></label></template>
          <p v-if="!opinion.trim()||(!canAccept&&!canReject)" class="muted">{{!opinion.trim()?'请填写验收意见':failedCount&&!rejectionReason.trim()?'请说明返修原因':'请补全未通过或不适用项目的说明'}}</p>
          <div class="actions">
            <button :disabled="submitting||!canAccept||!opinion.trim()" @click="submitDecision('ACCEPT')">验收通过并关闭工单</button>
            <button v-if="failedCount" class="secondary danger" :disabled="submitting||!canReject||!opinion.trim()" @click="submitDecision('REJECT')">验收不通过，退回返修</button>
          </div>
        </section>
      </main>
      <main v-if="planned" class="panel detail-panel">
        <h2>{{planned.workOrderNo}} · {{stages[planned.status]}}</h2>
        <p>{{planned.regionName}} · {{planned.facilityName}}</p><p>{{planned.description}}</p>
        <p>已指定你负责验收。维修人员提交结果后即可验收。</p>
      </main>
      <main v-else-if="!detail" class="panel empty-detail">
        <h2>选择一条待验收工单</h2>
        <p class="muted">维修人员提交结果后，工单会出现在这里。</p>
      </main>
    </div>
  </section>
</template>

<style scoped>
.acceptance-page{display:grid;gap:18px}.acceptance-layout{display:grid;grid-template-columns:minmax(260px,340px) minmax(0,1fr);gap:18px;align-items:start}
.task-list{display:grid;gap:10px}.count{border-radius:20px;background:#edf3f9;padding:3px 10px;color:#315a80}
.task-item{display:grid;gap:5px;text-align:left;background:#f8fbfe;color:#18324b;border:1px solid #dbe5ef;border-radius:9px;padding:12px}
.task-item.selected{border-color:#205a96;background:#edf5fd}.task-item span,.task-item small{color:#61758a;font-size:12px}
.detail-panel{display:grid;gap:16px}.state-pill{padding:5px 10px;border-radius:20px;background:#fff4df;color:#87540a;font-size:12px}
.result-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px}.result-grid div{display:grid;gap:5px;background:#f6f9fc;padding:12px;border-radius:8px}
.result-grid small,.acceptance-check small{color:#61758a}.editor{display:grid;gap:12px;margin-top:0}.editor h3{margin:0}.timeline-entry{border-left:3px solid #b8cde1;padding:4px 0 4px 12px}.timeline-entry span{margin-left:10px;color:#61758a;font-size:12px}.timeline-entry p{margin:5px 0}.safety-list{margin:0;padding-left:20px;line-height:1.8}.evidence-list{list-style:none;margin:0;padding:0;display:grid;gap:8px}.evidence-list li{display:flex;justify-content:space-between;gap:10px;align-items:center}
.acceptance-check{display:grid;grid-template-columns:minmax(0,1fr) 150px;gap:8px;align-items:center;padding:10px 0;border-bottom:1px solid #e2eaf2}
.acceptance-check div{display:grid;gap:3px}.acceptance-check textarea{grid-column:1/-1}.actions{display:flex;gap:10px;flex-wrap:wrap}.danger{border-color:#a84444;color:#a84444}
.empty-detail{min-height:260px;display:grid;align-content:center;justify-items:center}
@media(max-width:850px){.acceptance-layout{grid-template-columns:1fr}.result-grid{grid-template-columns:1fr}.task-list{max-height:320px;overflow:auto}}
</style>

<style scoped>
.acceptance-page{height:100%;min-height:0;display:flex;flex-direction:column}
.acceptance-layout{flex:1;min-height:0;align-items:stretch}
.task-list,.detail-panel,.empty-detail{min-height:0;overflow:auto;overscroll-behavior:contain;align-content:start;grid-auto-rows:max-content}
</style>
