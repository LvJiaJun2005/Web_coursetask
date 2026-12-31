<script setup lang="ts">
import {useDraft,bindDraft} from '../draft'
import PageHeading from "./PageHeading.vue"
import AttachmentPreview from "./AttachmentPreview.vue"
import RecordSearch from "./RecordSearch.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { ApiError,errorMessage,repairs,workOrders,type RepairAttachment,type RepairRound,
  type SafetyAssessment,type SafetyChecklistItem,type TechnicianAssignment,type TechnicianRepairTask } from '../api'

type SafetyOutcome=''|'PASS'|'FAIL'|'NOT_APPLICABLE'
const route=useRoute()
const assignments=ref<TechnicianAssignment[]>([])
const tasks=ref<TechnicianRepairTask[]>([])
const selectedWorkOrderId=ref('')
const rounds=ref<RepairRound[]>([])
const attachments=ref<RepairAttachment[]>([])
const safetyItems=ref<SafetyChecklistItem[]>([])
const latestSafetyAssessment=ref<SafetyAssessment|null>(null)
const safetyAnswers=ref<Record<string,{outcome:SafetyOutcome;explanation:string}>>({})
const busy=ref(false),saving=ref(false),uploading=ref(false)
const error=ref(''),notice=ref('')
const recordsByTask=ref<Record<string,{recordType:string;content:string;correctsRecordId:string;correctionReason:string}>>({})
const recordForm=computed({
 get:()=>recordsByTask.value[selectedWorkOrderId.value]??={recordType:'INSPECTION',content:'',correctsRecordId:'',correctionReason:''},
 set:v=>{recordsByTask.value[selectedWorkOrderId.value]=v}
})
const arrivalExplanation=useDraft('arrival',()=>selectedWorkOrderId.value)
const drafts=ref<Record<string,{diagnosis:string;actionTaken:string;resultSummary:string}>>({})
const submission=computed(()=>drafts.value[selectedWorkOrderId.value]??={diagnosis:'',actionTaken:'',resultSummary:''})
const pendingIdempotency=ref<Record<string,string>>({})
function commandSlot(scope:string,payload:unknown){
  return `${scope}:${JSON.stringify(payload)}`
}
function commandKey(scope:string,payload:unknown){
  const slot=commandSlot(scope,payload)
  const previous=pendingIdempotency.value[slot]
  if(previous)return previous
  const key=crypto.randomUUID()
  pendingIdempotency.value={...pendingIdempotency.value,[slot]:key}
  return key
}
function clearCommandKey(scope:string,payload:unknown){
  const next={...pendingIdempotency.value}
  delete next[commandSlot(scope,payload)]
  pendingIdempotency.value=next
}
const currentTask=computed<TechnicianRepairTask|TechnicianAssignment|undefined>(()=>
  tasks.value.find(x=>String(x.workOrderId)===selectedWorkOrderId.value)
  ||assignments.value.find(x=>String(x.workOrderId)===selectedWorkOrderId.value&&x.assignmentStatus==='ACCEPTED'))
const currentRound=computed(()=>rounds.value.find(x=>x.status==='IN_PROGRESS')
  ||rounds.value.find(x=>x.status==='SUBMITTED')||null)
const isInProgress=computed(()=>currentTask.value?.workOrderStatus==='IN_PROGRESS'&&currentRound.value?.status==='IN_PROGRESS')
const hasArrival=computed(()=>currentRound.value?.records.some(x=>x.recordType==='ARRIVAL_CONFIRMED')??false)
const arrivalAttachments=computed(()=>attachments.value.filter(x=>x.evidenceType==='ARRIVAL'))
const resultAttachments=computed(()=>attachments.value.filter(x=>x.evidenceType==='REPAIR_RESULT'))
const safetyCleared=computed(()=>hasArrival.value&&latestSafetyAssessment.value?.assessmentStatus==='CLEARED')
const recordNames:Record<string,string>={TASK_ACCEPTED:'确认接收派单',STARTED:'开始维修',ARRIVAL_CONFIRMED:'到场确认',INSPECTION:'现场检查',MEASURE:'测量记录',NOTE:'维修备注',CORRECTION:'记录更正'}
function date(value:string|null|undefined){return value?new Date(value).toLocaleString():'—'}
function localError(e:unknown){return e instanceof ApiError&&e.detail?e.detail:errorMessage(e)}

async function evidenceIdempotencyKey(roundId:number,file:File,evidenceType:'ARRIVAL'|'REPAIR_RESULT'){
  const raw=await crypto.subtle.digest('SHA-256',await file.arrayBuffer())
  const rawHex=Array.from(new Uint8Array(raw),value=>value.toString(16).padStart(2,'0')).join('')
  const payload=new TextEncoder().encode(JSON.stringify([roundId,evidenceType,file.name,rawHex]))
  const digest=await crypto.subtle.digest('SHA-256',payload)
  const hex=Array.from(new Uint8Array(digest),value=>value.toString(16).padStart(2,'0')).join('')
  return `ev-${roundId}-${evidenceType==='ARRIVAL'?'arr':'res'}-${hex.slice(0,32)}`
}

async function load(){
  if(busy.value)return
  busy.value=true;error.value=''
  try{
    const [a,r]=await Promise.all([workOrders.myAssignments(),workOrders.myRepairs()])
    assignments.value=a.data;tasks.value=r.data
    const routeId=typeof route.query.workOrderId==='string'?route.query.workOrderId:''
    if(routeId&&(tasks.value.some(x=>String(x.workOrderId)===routeId)||assignments.value.some(x=>String(x.workOrderId)===routeId)))
      selectedWorkOrderId.value=routeId
    else if(!selectedWorkOrderId.value||!tasks.value.some(x=>String(x.workOrderId)===selectedWorkOrderId.value)
      &&!assignments.value.some(x=>String(x.workOrderId)===selectedWorkOrderId.value))
      selectedWorkOrderId.value=String(tasks.value[0]?.workOrderId??assignments.value.find(x=>x.assignmentStatus==='ACCEPTED')?.workOrderId??'')
    if(todo.value && !assignments.value.some(x=>x.assignmentStatus==='ACCEPTED'&&String(x.workOrderId)===selectedWorkOrderId.value)&&!tasks.value.some(t=>t.workOrderStatus==='IN_PROGRESS'&&String(t.workOrderId)===selectedWorkOrderId.value))
      selectedWorkOrderId.value=String(tasks.value.find(t=>t.workOrderStatus==='IN_PROGRESS')?.workOrderId??assignments.value.find(x=>x.assignmentStatus==='ACCEPTED')?.workOrderId??'')
    await loadSelected()
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}

async function loadSelected(){
  rounds.value=[];attachments.value=[];safetyItems.value=[];latestSafetyAssessment.value=null;safetyAnswers.value={}
  if(!selectedWorkOrderId.value)return
  const id=selectedWorkOrderId.value
  const result=await repairs.rounds(Number(id))
  if(id!==selectedWorkOrderId.value)return
  rounds.value=result.data.items
  const round=rounds.value.find(x=>x.status==='IN_PROGRESS')||rounds.value.find(x=>x.status==='SUBMITTED')
  if(round){
    const [evidence,safety]=await Promise.all([repairs.attachments(round.id),repairs.safetyChecklist(round.id)])
    if(id!==selectedWorkOrderId.value)return
    attachments.value=evidence.data
    safetyItems.value=safety.data.items
    latestSafetyAssessment.value=safety.data.latestAssessment
    const previous=new Map((safety.data.latestAssessment?.checks??[]).map(x=>[x.itemCode,x]))
    safetyAnswers.value=Object.fromEntries(safety.data.items.map(item=>{
      const old=previous.get(item.itemCode)
      return [item.itemCode,{outcome:old?.outcome??'',explanation:old?.explanation??''}]
    }))
  }
}

async function startRepair(){
  if(saving.value||!currentTask.value||!('assignmentId' in currentTask.value))return
  const scope=`repair-start:${currentTask.value.workOrderId}`
  const payload=[currentTask.value.workOrderId,currentTask.value.workOrderRowVersion]
  const key=commandKey(scope,payload)
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.start(currentTask.value.workOrderId,currentTask.value.workOrderRowVersion,key)
    clearCommandKey(scope,payload)
    notice.value='已开始维修，系统已建立维修轮次。'
    await load()
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function confirmArrival(){
  if(saving.value||!currentRound.value)return
  if(hasArrival.value){error.value='本轮已经完成到场确认。';return}
  if(!arrivalExplanation.value.trim()){error.value='请填写现场说明。';return}
  if(!arrivalAttachments.value.length){error.value='手动到场确认必须先上传至少一张现场照片。';return}
  const body:Parameters<typeof repairs.addRecord>[1]={
    recordType:'ARRIVAL_CONFIRMED',content:arrivalExplanation.value.trim(),
    arrivalMethod:'MANUAL',arrivalExplanation:arrivalExplanation.value.trim(),
    arrivalEvidenceAttachmentId:arrivalAttachments.value[0].id
  }
  const scope=`repair-record:${currentRound.value.id}`
  const payload=[currentRound.value.id,body]
  const key=commandKey(scope,payload)
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.addRecord(currentRound.value.id,body,key)
    clearCommandKey(scope,payload)
    arrivalExplanation.value=''
    await loadSelected();notice.value='已记录手动到场确认及现场照片。'
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function submitSafetyAssessment(){
  if(saving.value||!currentRound.value)return
  if(!hasArrival.value){error.value='请先上传现场照片并完成到场确认，再进行安全检查。';return}
  const checks:{itemCode:string;outcome:'PASS'|'FAIL'|'NOT_APPLICABLE';explanation?:string}[]=[]
  for(const item of safetyItems.value){
    const answer=safetyAnswers.value[item.itemCode]
    if(!answer?.outcome){error.value='请逐项完成全部安全检查，不得漏项。';return}
    if(item.critical&&answer.outcome==='NOT_APPLICABLE'){error.value='关键安全项不能选择“不适用”。';return}
    if((answer.outcome==='NOT_APPLICABLE'||answer.outcome==='FAIL')&&!answer.explanation.trim()){
      error.value='不适用或未通过的项目必须填写原因。';return
    }
    checks.push({itemCode:item.itemCode,outcome:answer.outcome,explanation:answer.explanation.trim()||undefined})
  }
  const scope=`repair-safety:${currentRound.value.id}`
  const payload=[currentRound.value.id,checks]
  const key=commandKey(scope,payload)
  saving.value=true;error.value='';notice.value=''
  try{
    const result=await repairs.submitSafety(currentRound.value.id,checks,key)
    clearCommandKey(scope,payload)
    latestSafetyAssessment.value=result.data
    notice.value=result.data.assessmentStatus==='CLEARED'
      ?'安全检查已通过，可以继续维修。'
      :'安全检查未通过，当前禁止继续维修；请排除风险后重新提交检查。'
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function addTimelineRecord(){
  if(saving.value||!currentRound.value)return
  if(!safetyCleared.value){error.value='请先完成并通过安全检查。';return}
  if(!recordForm.value.content.trim()){error.value='请填写维修过程内容。';return}
  const body:Parameters<typeof repairs.addRecord>[1]={
    recordType:recordForm.value.recordType,content:recordForm.value.content.trim()
  }
  if(recordForm.value.recordType==='CORRECTION'){
    if(!recordForm.value.correctsRecordId||!recordForm.value.correctionReason.trim()){
      error.value='更正记录必须选择原记录并填写更正原因。';return
    }
    body.correctsRecordId=Number(recordForm.value.correctsRecordId)
    body.correctionReason=recordForm.value.correctionReason.trim()
  }
  const scope=`repair-record:${currentRound.value.id}`
  const payload=[currentRound.value.id,body]
  const key=commandKey(scope,payload)
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.addRecord(currentRound.value.id,body,key)
    clearCommandKey(scope,payload)
    recordForm.value={...recordForm.value,content:'',correctionReason:''}
    await loadSelected();notice.value='维修过程记录已追加，原有记录不会被覆盖。'
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function uploadEvidence(event:Event,evidenceType:'ARRIVAL'|'REPAIR_RESULT'){
  const target=event.target as HTMLInputElement
  const file=target.files?.[0]
  if(!file||!currentRound.value)return
  if(evidenceType==='REPAIR_RESULT'&&!safetyCleared.value){
    error.value='请先完成并通过安全检查，再上传维修结果照片。';target.value='';return
  }
  uploading.value=true;error.value='';notice.value=''
  try{
    const idempotencyKey=await evidenceIdempotencyKey(currentRound.value.id,file,evidenceType)
    await repairs.uploadAttachment(currentRound.value.id,file,evidenceType,idempotencyKey)
    attachments.value=(await repairs.attachments(currentRound.value.id)).data
    notice.value=evidenceType==='ARRIVAL'?'到场现场照片已安全上传。':'维修后图片证据已安全上传。'
  }catch(e){error.value=localError(e)}
  finally{uploading.value=false;target.value=''}
}

async function submitRepair(){
  if(saving.value||!currentRound.value)return
  if(!safetyCleared.value){error.value='请先完成并通过安全检查。';return}
  if(!submission.value.diagnosis.trim()||!submission.value.actionTaken.trim()||!submission.value.resultSummary.trim()){
    error.value='故障诊断、处理措施和结果说明均为必填项。';return
  }
  if(!resultAttachments.value.length){error.value='至少上传一张维修后图片，才能提交维修结果。';return}
  const body={
    diagnosis:submission.value.diagnosis.trim(),actionTaken:submission.value.actionTaken.trim(),
    resultSummary:submission.value.resultSummary.trim()
  }
  const scope=`repair-submit:${currentRound.value.id}`
  const payload=[currentRound.value.id,currentRound.value.rowVersion,body]
  const key=commandKey(scope,payload)
  saving.value=true;error.value='';notice.value=''
  try{
    const submittedId=selectedWorkOrderId.value
    await repairs.submit(currentRound.value.id,currentRound.value.rowVersion,body,key)
    clearCommandKey(scope,payload)
    delete drafts.value[submittedId]
    notice.value='维修结果已提交，工单已进入待验收状态。'
    await load()
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

watch(selectedWorkOrderId,async()=>{if(!busy.value)try{await loadSelected()}catch(e){error.value=localError(e)}})
onMounted(load)
function jump(i:number){
 const blocks=document.querySelectorAll<HTMLElement>('.task-card .subsection')
 const target=[...blocks].find(x=>x.querySelector('h3')?.textContent?.includes(['到场确认','安全','追加维修','维修后','提交维修结果'][i]))
 const photo=document.querySelector<HTMLElement>('.task-card input[type=file]:not([aria-label*=到场])')
 ;(i===3?photo||target:target)?.scrollIntoView({block:'center',behavior:'smooth'})
}
const todo=ref(!!route.query.todo)
watch(todo,()=>void load())
function preventDraftLoss(e:BeforeUnloadEvent){
 if(Object.values(drafts.value).some(x=>x.actionTaken||x.diagnosis||x.resultSummary)||Object.values(recordsByTask.value).some(x=>x.content)){
   e.preventDefault();e.returnValue=true
 }
}
import {onBeforeUnmount} from 'vue'
onMounted(()=>window.addEventListener('beforeunload',preventDraftLoss))
onBeforeUnmount(()=>window.removeEventListener('beforeunload',preventDraftLoss))
const taskSearch=ref('')
function matchesTask(t:{workOrderNo:string;facilityName:string;regionName:string}){
 return [t.workOrderNo,t.facilityName,t.regionName].join().toLowerCase().includes(taskSearch.value.toLowerCase())
}
</script>

<template>
  <section class="panel">
    <div class="section-head">
      <div><span class="eyebrow">维修执行工作台</span><PageHeading>我的维修任务</PageHeading>
        
      </div>
      <button class="secondary" :disabled="busy" @click="load">刷新</button>
    </div>
    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <div v-if="busy&&!currentTask" class="muted">正在加载维修任务…</div>
    <div v-if="!busy&&!tasks.length&&!assignments.some(x=>x.assignmentStatus==='ACCEPTED')" class="empty">
      当前没有已接收或正在执行的维修任务。请先在“我的派单”中确认接收。
    </div>
    <label><input type="checkbox" v-model="todo" style="width:auto"> 仅看待维修</label>
    <input type="search" v-model.trim="taskSearch"  placeholder="筛选工单、设施或校区">
    <label v-if="tasks.length||assignments.some(x=>x.assignmentStatus==='ACCEPTED')" class="task-picker">
      当前任务
      <select data-guide-field="selectedWorkOrderId" v-model="selectedWorkOrderId" :disabled="saving||uploading">
        <option v-for="task in tasks.filter(matchesTask).filter(t=>!todo||t.workOrderStatus==='IN_PROGRESS')" :key="'r'+task.workOrderId" :value="String(task.workOrderId)">
          {{task.workOrderNo}} · 第 {{task.roundNo}} 轮 · {{task.workOrderStatus==='IN_PROGRESS'?'维修中':'待验收'}}
        </option>
        <option v-for="task in assignments.filter(matchesTask).filter(x=>x.assignmentStatus==='ACCEPTED')" :key="'a'+task.workOrderId"
          :value="String(task.workOrderId)">
          {{task.workOrderNo}} · 已接收，待开始维修
        </option>
      </select>
    </label>

    <article v-if="currentTask" class="task-card">
      <div class="section-head">
        <div><span class="eyebrow">{{currentTask.regionName}} · {{currentTask.facilityName}}（{{currentTask.facilityNo}}）</span>
          <h2>{{currentTask.workOrderNo}}</h2></div>
        <span class="tag" :data-state="currentTask.workOrderStatus">{{currentTask.workOrderStatus==='IN_PROGRESS'?'维修中':currentTask.workOrderStatus==='PENDING_ACCEPTANCE'?'待验收':'已接收'}}</span>
      </div>
      <p v-if="currentTask.reworkReason" class="rework-note"><b>上轮返修原因</b>　{{currentTask.reworkReason}}</p>
      <p class="description">{{currentTask.eventDescription}}</p>
      <div class="step-track" v-if="isInProgress">
        <button type="button" v-for="(step,i) in ['到场确认','安全检查','维修记录','结果照片','提交结果']" :key="step" class="secondary" @click="jump(i)" :class="{complete:[hasArrival,safetyCleared,false,resultAttachments.length>0,false][i]}">{{i+1}}　{{step}}</button>
      </div>
      <div v-if="'assignmentId' in currentTask" class="actions">
        <button :disabled="saving" @click="startRepair">{{saving?'提交中…':'开始维修并创建维修轮次'}}</button>
      </div>
      <template v-if="currentRound">
        <div class="round-meta">
          <strong>第 {{currentRound.roundNo}} 轮维修</strong> · 开始时间：{{date(currentRound.startedAt)}} · 状态：{{currentRound.status==='IN_PROGRESS'?'进行中':'已提交'}}
        </div>
        <section class="subsection">
          <h3>维修时间轴</h3>
          <div v-if="!currentRound.records.length" class="empty">暂无维修过程记录。</div>
          <RecordSearch><article v-for="record in currentRound.records" :key="record.id" class="timeline-item">
            <div class="timeline-head"><strong>{{recordNames[record.recordType]||record.recordType}}</strong><time>{{date(record.createdAt)}}</time></div>
            <p>{{record.content}}</p>
            <small v-if="record.correctsRecordId">更正记录 #{{record.correctsRecordId}} · 原因：{{record.correctionReason}}</small>
            <small v-if="record.metadata?.arrivalMethod">到场方式：{{record.metadata.arrivalMethod==='MANUAL'?'手动确认':'定位辅助'}}{{record.metadata.arrivalExplanation?' · '+record.metadata.arrivalExplanation:''}}</small>
          </article></RecordSearch>
        </section>
        <template v-if="isInProgress">
          <section class="subsection">
            <h3>到场确认</h3>
            <p class="muted">当前版本采用人工到场确认；GPS 辅助验证尚未接入。确认到场前必须先上传现场照片并填写说明。</p>
            <label>现场说明<textarea data-guide-field="arrivalExplanation" v-model="arrivalExplanation" maxlength="1000" placeholder="例如：已到达设施现场，完成现场位置和设备外观核对。"></textarea></label>
            <label class="file-field">到场现场照片
              <input aria-label="到场现场照片" type="file" accept="image/jpeg,image/png" :disabled="uploading||hasArrival" @change="event=>uploadEvidence(event,'ARRIVAL')">
            </label>
            <ul v-if="arrivalAttachments.length" class="attachment-list">
              <li v-for="item in arrivalAttachments" :key="item.id">{{item.fileName}} · {{Math.round(item.byteSize/1024)}} KiB <AttachmentPreview :file="item" :round-id="item.repairRoundId" /></li>
            </ul>
            <p v-if="hasArrival" class="success-note">本轮已完成到场确认。</p>
            <button class="secondary" :disabled="saving||hasArrival||!arrivalAttachments.length" @click="confirmArrival">手动确认到场</button>
          </section>

          <section class="subsection">
            <h3>作业安全检查</h3>
            <p class="muted">必须先完成到场确认，再逐项完成全部安全检查。关键项目不得选择“不适用”；非关键项目选择“不适用”或“未通过”时必须填写原因。任何未通过项都会暂停后续作业。</p>
            <p v-if="!hasArrival" class="muted">请先上传现场照片并完成到场确认。</p>
            <div v-for="item in safetyItems" :key="item.itemCode" class="safety-item">
              <label>{{item.label}} <strong v-if="item.critical">（关键项）</strong><span v-else>（可说明不适用）</span>
                <select v-model="safetyAnswers[item.itemCode].outcome">
                  <option value="">请选择检查结果</option>
                  <option value="PASS">符合要求</option>
                  <option value="FAIL">未通过（暂停作业）</option>
                  <option v-if="!item.critical" value="NOT_APPLICABLE">不适用</option>
                </select>
              </label>
              <label v-if="['FAIL','NOT_APPLICABLE'].includes(safetyAnswers[item.itemCode].outcome)" class="explanation-field">
                原因说明<textarea v-model="safetyAnswers[item.itemCode].explanation" maxlength="1000"></textarea>
              </label>
            </div>
            <p v-if="latestSafetyAssessment" :class="latestSafetyAssessment.assessmentStatus==='CLEARED'?'success-note':'error'">
              最近一次安全检查：{{latestSafetyAssessment.assessmentStatus==='CLEARED'?'已通过':'未通过，禁止继续作业'}} · 第 {{latestSafetyAssessment.assessmentNo}} 次检查
            </p>
            <button :disabled="saving||!safetyItems.length||!hasArrival" @click="submitSafetyAssessment">提交安全检查</button>
          </section>

          <section class="subsection">
            <h3>追加维修记录</h3>
            <p v-if="!safetyCleared" class="muted">完成并通过安全检查后，才能追加检查、测量和维修过程记录。</p>
            <template v-else>
              <div class="editor-grid">
                <label>记录类型<select data-guide-field="recordForm-recordType" v-model="recordForm.recordType">
                  <option value="INSPECTION">现场检查</option><option value="MEASURE">测量记录</option>
                  <option value="NOTE">维修备注</option><option value="CORRECTION">更正原记录</option>
                </select></label>
                <label>记录内容<textarea data-guide-field="recordForm-content" v-model="recordForm.content" maxlength="4000" placeholder="记录检查情况、测量数据或维修过程。"></textarea></label>
                <template v-if="recordForm.recordType==='CORRECTION'">
                  <label>原记录<select data-correct-record v-model="recordForm.correctsRecordId">
                    <option value="">请选择原记录</option>
                    <option v-for="record in currentRound.records.filter(x=>!['CORRECTION','TASK_ACCEPTED','STARTED'].includes(x.recordType))" :key="record.id" :value="String(record.id)">
                      #{{record.id}} · {{recordNames[record.recordType]||record.recordType}}
                    </option>
                  </select></label>
                  <label>更正原因<textarea data-correct-reason v-model="recordForm.correctionReason" maxlength="1000"></textarea></label>
                </template>
              </div>
              <button :disabled="saving" @click="addTimelineRecord">追加记录</button>
            </template>
          </section>

          <section class="subsection">
            <h3>维修后图片证据</h3>
            <p class="muted">安全检查通过后上传维修完成照片。仅接受真实 JPEG / PNG 图片；单张不超过 10 MiB，每轮最多 5 张、累计不超过 25 MiB（含到场照片）。</p>
            <label class="file-field">维修后图片
              <input aria-label="维修后图片" type="file" accept="image/jpeg,image/png" :disabled="uploading||!safetyCleared" @change="event=>uploadEvidence(event,'REPAIR_RESULT')">
            </label>
            <p v-if="uploading" class="muted">正在安全处理图片…</p>
            <ul v-if="resultAttachments.length" class="attachment-list">
              <li v-for="item in resultAttachments" :key="item.id">{{item.fileName}} · {{Math.round(item.byteSize/1024)}} KiB <AttachmentPreview :file="item" :round-id="item.repairRoundId" /></li>
            </ul>
            <p v-else class="muted">尚未上传维修后图片。</p>
          </section>

          <section class="subsection">
            <h3>提交维修结果</h3>
            <div class="result-fields">
              <label>故障诊断<textarea data-guide-field="submission-diagnosis" v-model="submission.diagnosis" maxlength="2000" placeholder="故障发生在哪里？排查出了什么原因？"></textarea></label>
              <label>处理措施<textarea data-guide-field="submission-actionTaken" v-model="submission.actionTaken" maxlength="3000" placeholder="填写维修步骤，也可点击下方常用措施"></textarea></label>
              <div class="result-shortcuts"><div class="quick-terms"><button type="button" class="secondary" v-for="t in ['更换配件','线路检修','重新固定','清理异物']" :key="t" @click="submission.actionTaken+=(submission.actionTaken?'，':'')+t">{{t}}</button></div></div>
              <label class="result-summary">结果说明<textarea data-guide-field="submission-resultSummary" v-model="submission.resultSummary" maxlength="2000" placeholder="说明修复后的运行情况和复测结果"></textarea></label>
            </div>
            <div class="result-footer">
            <p class="muted" v-if="!safetyCleared||!resultAttachments.length">{{!hasArrival?'请先确认到场':!safetyCleared?'请先完成安全检查':'请上传维修后照片'}}　<button type="button" class="secondary" @click="jump(!hasArrival?0:!safetyCleared?1:3)">前往处理</button></p>
              <p v-else class="muted">提交后，工单将进入待验收状态。</p>
            <button :disabled="saving||!safetyCleared||!resultAttachments.length" @click="submitRepair">{{saving?'提交中…':'提交维修结果'}}</button>
            </div>
          </section>
        </template>
        <section v-else-if="currentRound.submission" class="subsection">
          <h3>已提交的维修结果</h3>
          <p><strong>故障诊断：</strong>{{currentRound.submission.diagnosis}}</p>
          <p><strong>处理措施：</strong>{{currentRound.submission.actionTaken}}</p>
          <p><strong>结果说明：</strong>{{currentRound.submission.resultSummary}}</p>
          <p class="muted">提交时间：{{date(currentRound.submission.submittedAt)}} · 等待验收流程接续。</p>
        </section>
      </template>
    </article>
  </section>
</template>

<style scoped>
.task-picker{display:flex;flex-direction:column;gap:7px;max-width:620px;margin:18px 0}
.task-picker select,.editor-grid select,.editor-grid textarea,.subsection textarea,.safety-item select{padding:10px;border:1px solid var(--border,#cbd5e1);border-radius:8px;background:var(--surface,#fff);color:inherit;width:100%}
.task-card{border:1px solid var(--border,#d7dee8);border-radius:14px;padding:18px;margin-top:14px}
.task-card h2{margin:4px 0;font-size:1.2rem}
.description{white-space:pre-wrap;line-height:1.6}
.status-pill{padding:5px 10px;border-radius:999px;background:#e8f5ed;color:#17633b;font-size:.82rem}
.round-meta{margin:16px 0;padding:10px 12px;border-radius:8px;background:var(--surface-secondary,#f4f6f8)}
.subsection{border-top:1px solid var(--border,#d7dee8);padding-top:18px;margin-top:20px}
.subsection h3{margin:0 0 10px}
.timeline-item{border-left:3px solid var(--border,#cbd5e1);padding:5px 0 8px 14px;margin:12px 0}
.timeline-head{display:flex;justify-content:space-between;gap:10px;flex-wrap:wrap}
.timeline-item p{white-space:pre-wrap;margin:6px 0}
.timeline-item small{color:var(--muted,#667085)}
.editor-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px;margin:12px 0}
.editor-grid label,.file-field,.safety-item label{display:flex;flex-direction:column;gap:6px}
.editor-grid textarea,.subsection textarea{min-height:82px;resize:vertical}
.safety-item{padding:10px 0;border-bottom:1px solid var(--border,#d7dee8)}
.safety-item strong{color:var(--danger,#a12828)}
.explanation-field{margin-top:8px}
.file-field{margin:10px 0}
.success-note{color:var(--success,#187448)}
.actions{display:flex;gap:10px;margin-top:12px}
.attachment-list{margin:10px 0}
.empty{padding:22px;text-align:center;color:var(--muted,#667085)}
@media(max-width:650px){.task-card{padding:13px}.editor-grid{grid-template-columns:1fr}}

.result-fields{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px 22px;margin:20px 0}
.result-fields label{display:grid;gap:9px;font-weight:600}
.result-fields textarea{min-height:116px;font-weight:400;box-sizing:border-box}
.result-shortcuts{grid-column:2}
.result-shortcuts .quick-terms{display:flex;gap:10px;margin:0;flex-wrap:wrap}
.result-shortcuts button{margin:0;padding:6px 12px;font-size:13px}
.result-summary{grid-column:1/-1}
.result-summary textarea{min-height:88px}
.result-footer{display:flex;align-items:center;justify-content:space-between;gap:20px;border-top:1px solid var(--line);padding-top:18px}
.result-footer p{margin:0}
.result-footer>button{min-width:154px}
</style>
