<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { ApiError,errorMessage,repairs,workOrders,type RepairAttachment,type RepairRecord,
  type RepairRound,type TechnicianAssignment,type TechnicianRepairTask } from '../api'

const route=useRoute()
const assignments=ref<TechnicianAssignment[]>([])
const tasks=ref<TechnicianRepairTask[]>([])
const selectedWorkOrderId=ref('')
const rounds=ref<RepairRound[]>([])
const attachments=ref<RepairAttachment[]>([])
const busy=ref(false),saving=ref(false),uploading=ref(false)
const error=ref(''),notice=ref('')
const recordForm=ref({recordType:'INSPECTION',content:'',correctsRecordId:'',correctionReason:''})
const arrivalExplanation=ref('')
const submission=ref({diagnosis:'',actionTaken:'',resultSummary:''})
const currentTask=computed<TechnicianRepairTask|TechnicianAssignment|undefined>(()=>
  tasks.value.find(x=>String(x.workOrderId)===selectedWorkOrderId.value)
  ||assignments.value.find(x=>String(x.workOrderId)===selectedWorkOrderId.value&&x.assignmentStatus==='ACCEPTED'))
const currentRound=computed(()=>rounds.value.find(x=>x.status==='IN_PROGRESS')
  ||rounds.value.find(x=>x.status==='SUBMITTED')||null)
const isInProgress=computed(()=>currentTask.value?.workOrderStatus==='IN_PROGRESS'&&currentRound.value?.status==='IN_PROGRESS')
const isSubmitted=computed(()=>currentTask.value?.workOrderStatus==='PENDING_ACCEPTANCE'||currentRound.value?.status==='SUBMITTED')
const recordNames:Record<string,string>={STARTED:'开始维修',ARRIVAL_CONFIRMED:'到场确认',INSPECTION:'现场检查',MEASURE:'测量记录',NOTE:'维修备注',CORRECTION:'记录更正'}
function date(value:string|null|undefined){return value?new Date(value).toLocaleString():'—'}
function localError(e:unknown){return e instanceof ApiError&&e.detail?e.detail:errorMessage(e)}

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
    await loadSelected()
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}

async function loadSelected(){
  rounds.value=[];attachments.value=[]
  if(!selectedWorkOrderId.value)return
  const result=await repairs.rounds(Number(selectedWorkOrderId.value))
  rounds.value=result.data.items
  const round=rounds.value.find(x=>x.status==='IN_PROGRESS')||rounds.value.find(x=>x.status==='SUBMITTED')
  if(round)attachments.value=(await repairs.attachments(round.id)).data
}

async function startRepair(){
  if(saving.value||!currentTask.value||!('assignmentId' in currentTask.value))return
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.start(currentTask.value.workOrderId,currentTask.value.workOrderRowVersion,crypto.randomUUID())
    notice.value='已开始维修，系统已建立第一个维修轮次。'
    await load()
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function addTimelineRecord(){
  if(saving.value||!currentRound.value)return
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
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.addRecord(currentRound.value.id,body,crypto.randomUUID())
    recordForm.value={...recordForm.value,content:'',correctionReason:''}
    await loadSelected();notice.value='维修过程记录已追加，原有记录不会被覆盖。'
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function confirmArrival(){
  if(saving.value||!currentRound.value)return
  if(!arrivalExplanation.value.trim()){error.value='手动到场确认必须填写现场说明。';return}
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.addRecord(currentRound.value.id,{
      recordType:'ARRIVAL_CONFIRMED',content:arrivalExplanation.value.trim(),
      arrivalMethod:'MANUAL',arrivalExplanation:arrivalExplanation.value.trim()
    },crypto.randomUUID())
    arrivalExplanation.value=''
    await loadSelected();notice.value='已记录手动到场确认。'
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

async function uploadEvidence(event:Event){
  const target=event.target as HTMLInputElement
  const file=target.files?.[0]
  if(!file||!currentRound.value)return
  uploading.value=true;error.value='';notice.value=''
  try{
    await repairs.uploadAttachment(currentRound.value.id,file,crypto.randomUUID())
    attachments.value=(await repairs.attachments(currentRound.value.id)).data
    notice.value='维修图片证据已安全上传。'
  }catch(e){error.value=localError(e)}
  finally{uploading.value=false;target.value=''}
}

async function submitRepair(){
  if(saving.value||!currentRound.value)return
  if(!submission.value.diagnosis.trim()||!submission.value.actionTaken.trim()||!submission.value.resultSummary.trim()){
    error.value='故障诊断、处理措施和结果说明均为必填项。';return
  }
  if(!attachments.value.length){error.value='至少上传一张维修后图片，才能提交维修结果。';return}
  saving.value=true;error.value='';notice.value=''
  try{
    await repairs.submit(currentRound.value.id,currentRound.value.rowVersion,{
      diagnosis:submission.value.diagnosis.trim(),actionTaken:submission.value.actionTaken.trim(),
      resultSummary:submission.value.resultSummary.trim()
    },crypto.randomUUID())
    notice.value='维修结果已提交，工单已进入待验收状态。'
    await load()
  }catch(e){error.value=localError(e)}
  finally{saving.value=false}
}

watch(selectedWorkOrderId,async()=>{if(!busy.value)try{await loadSelected()}catch(e){error.value=localError(e)}})
onMounted(load)
</script>

<template>
  <section class="panel">
    <div class="section-head">
      <div><span class="eyebrow">D4-3 · 维修执行工作台</span><h1>我的维修任务</h1>
        <p class="muted">只有已确认接收的当前有效派单才能开始维修。维修过程按轮次追加记录，提交结果必须附维修后图片。</p>
      </div>
      <button class="secondary" :disabled="busy" @click="load">刷新</button>
    </div>
    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <div v-if="busy&&!currentTask" class="muted">正在加载维修任务…</div>
    <div v-if="!busy&&!tasks.length&&!assignments.some(x=>x.assignmentStatus==='ACCEPTED')" class="empty">
      当前没有已接收或正在执行的维修任务。请先在“我的派单”中确认接收。
    </div>
    <label v-if="tasks.length||assignments.some(x=>x.assignmentStatus==='ACCEPTED')" class="task-picker">
      当前任务
      <select v-model="selectedWorkOrderId">
        <option v-for="task in tasks" :key="'r'+task.workOrderId" :value="String(task.workOrderId)">
          {{task.workOrderNo}} · 第 {{task.roundNo}} 轮 · {{task.workOrderStatus==='IN_PROGRESS'?'维修中':'待验收'}}
        </option>
        <option v-for="task in assignments.filter(x=>x.assignmentStatus==='ACCEPTED')" :key="'a'+task.workOrderId"
          :value="String(task.workOrderId)">
          {{task.workOrderNo}} · 已接收，待开始维修
        </option>
      </select>
    </label>

    <article v-if="currentTask" class="task-card">
      <div class="section-head">
        <div><span class="eyebrow">{{currentTask.regionName}} · {{currentTask.facilityName}}（{{currentTask.facilityNo}}）</span>
          <h2>{{currentTask.workOrderNo}}</h2></div>
        <span class="status-pill">{{currentTask.workOrderStatus==='IN_PROGRESS'?'维修中':currentTask.workOrderStatus==='PENDING_ACCEPTANCE'?'待验收':'已接收'}}</span>
      </div>
      <p class="description">{{currentTask.eventDescription}}</p>
      <div v-if="'assignmentId' in currentTask" class="actions">
        <button :disabled="saving" @click="startRepair">{{saving?'提交中…':'开始维修并创建第 1 轮'}}</button>
      </div>
      <template v-if="currentRound">
        <div class="round-meta">
          **第 {{currentRound.roundNo}} 轮维修** · 开始时间：{{date(currentRound.startedAt)}} · 状态：{{currentRound.status==='IN_PROGRESS'?'进行中':'已提交'}}
        </div>
        <section class="subsection">
          <h3>维修时间轴</h3>
          <div v-if="!currentRound.records.length" class="empty">暂无维修过程记录。</div>
          <article v-for="record in currentRound.records" :key="record.id" class="timeline-item">
            <div class="timeline-head"><strong>{{recordNames[record.recordType]||record.recordType}}</strong><time>{{date(record.createdAt)}}</time></div>
            <p>{{record.content}}</p>
            <small v-if="record.correctsRecordId">更正记录 #{{record.correctsRecordId}} · 原因：{{record.correctionReason}}</small>
            <small v-if="record.metadata?.arrivalMethod">到场方式：{{record.metadata.arrivalMethod==='MANUAL'?'手动确认':'定位辅助'}}{{record.metadata.arrivalExplanation?' · '+record.metadata.arrivalExplanation:''}}</small>
          </article>
        </section>
        <template v-if="isInProgress">
          <section class="subsection">
            <h3>到场确认</h3>
            <p class="muted">定位仅作为辅助。定位不可用时，可手动确认到场并说明现场情况。</p>
            <label>现场说明<textarea v-model="arrivalExplanation" maxlength="1000" placeholder="例如：已到达设施现场，完成现场位置核对。"></textarea></label>
            <button class="secondary" :disabled="saving" @click="confirmArrival">手动确认到场</button>
          </section>
          <section class="subsection">
            <h3>追加维修记录</h3>
            <div class="editor-grid">
              <label>记录类型<select v-model="recordForm.recordType">
                <option value="INSPECTION">现场检查</option><option value="MEASURE">测量记录</option>
                <option value="NOTE">维修备注</option><option value="CORRECTION">更正原记录</option>
              </select></label>
              <label>记录内容<textarea v-model="recordForm.content" maxlength="4000" placeholder="记录检查情况、测量数据或维修过程。"></textarea></label>
              <template v-if="recordForm.recordType==='CORRECTION'">
                <label>原记录<select v-model="recordForm.correctsRecordId">
                  <option value="">请选择原记录</option>
                  <option v-for="record in currentRound.records.filter(x=>x.recordType!=='CORRECTION')" :key="record.id" :value="String(record.id)">
                    #{{record.id}} · {{recordNames[record.recordType]||record.recordType}}
                  </option>
                </select></label>
                <label>更正原因<textarea v-model="recordForm.correctionReason" maxlength="1000"></textarea></label>
              </template>
            </div>
            <button :disabled="saving" @click="addTimelineRecord">追加记录</button>
          </section>
          <section class="subsection">
            <h3>维修后图片证据</h3>
            <p class="muted">仅接受真实 JPEG / PNG 图片。单张不超过 10 MiB，每轮最多 5 张。</p>
            <input type="file" accept="image/jpeg,image/png" :disabled="uploading" @change="uploadEvidence">
            <p v-if="uploading" class="muted">正在安全处理图片…</p>
            <ul v-if="attachments.length" class="attachment-list">
              <li v-for="item in attachments" :key="item.id">{{item.fileName}} · {{Math.round(item.byteSize/1024)}} KiB</li>
            </ul>
            <p v-else class="muted">尚未上传维修后图片。</p>
          </section>
          <section class="subsection">
            <h3>提交维修结果</h3>
            <p class="muted">提交后工单进入待验收；维修人员不能直接结单。</p>
            <div class="editor-grid">
              <label>故障诊断<textarea v-model="submission.diagnosis" maxlength="2000"></textarea></label>
              <label>处理措施<textarea v-model="submission.actionTaken" maxlength="3000"></textarea></label>
              <label>结果说明<textarea v-model="submission.resultSummary" maxlength="2000"></textarea></label>
            </div>
            <button :disabled="saving||!attachments.length" @click="submitRepair">{{saving?'提交中…':'提交维修结果'}}</button>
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
.task-picker select,.editor-grid select,.editor-grid textarea,.subsection textarea{padding:10px;border:1px solid var(--border,#cbd5e1);border-radius:8px;background:var(--surface,#fff);color:inherit;width:100%}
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
.editor-grid label{display:flex;flex-direction:column;gap:6px}
.editor-grid textarea,.subsection textarea{min-height:82px;resize:vertical}
.actions{display:flex;gap:10px;margin-top:12px}
.attachment-list{margin:10px 0}
.empty{padding:22px;text-align:center;color:var(--muted,#667085)}
@media(max-width:650px){.task-card{padding:13px}.editor-grid{grid-template-columns:1fr}}
</style>
