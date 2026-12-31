<script setup lang="ts">
import {useDraft,bindDraft} from '../draft'
import CountBubble from "./CountBubble.vue"
import PageHeading from "./PageHeading.vue"
import RecordSearch from "./RecordSearch.vue"
import { computed, onActivated, ref, watch } from 'vue'
import { useAuth } from '../auth'
import {
  errorMessage,faultReports,technicianQualifications,
  type FaultCategoryOption,type QualificationRequirementSet,
  type TechnicianQualificationCatalogItem,type TechnicianQualificationRecord,type TechnicianQualificationReviewRecord,
  type TechnicianServiceRegion
} from '../api'

const props=defineProps<{section?:string}>()
import {toRef} from 'vue'
const auth=useAuth()
const title=computed(()=>props.section==='pending'?'待审核资质':props.section==='verified'?'维修人员有效资质':isAdmin.value?'维修技能与资质管理':'我的技能与资质')
const people=ref<Awaited<ReturnType<typeof technicianQualifications.technicians>>['data']>([])
const verified=ref<Awaited<ReturnType<typeof technicianQualifications.verified>>['data']>([])
const isAdmin=computed(()=>auth.session.roleCode==='BUSINESS_ADMIN')
const busy=ref(false),error=ref(''),notice=ref('')
const catalog=ref<TechnicianQualificationCatalogItem[]>([])
const pending=ref<TechnicianQualificationReviewRecord[]>([])
import DetailDialog from './DetailDialog.vue'
const viewed=ref<TechnicianQualificationRecord|null>(null)
const decisions:Record<string,string>={APPROVE:'通过',REJECT:'驳回',REVOKE:'撤销'}
const records=ref<TechnicianQualificationRecord[]>([])
const serviceRegions=ref<TechnicianServiceRegion[]>([])
const globalOptions=ref<FaultCategoryOption[]>([])
const selectedGlobalVersion=ref('')
const requirementSets=ref<QualificationRequirementSet[]>([])
const currentRequirementSet=computed(()=>requirementSets.value.find(x=>x.status==='CURRENT')??null)
const requirementReason=ref('')
const requirementLevels=ref<Record<number,''|'REQUIRED'|'PREFERRED'>>({})
const reviewReasons=ref<Record<number,string>>({})
const disableReasons=ref<Record<number,string>>({})
const form=ref({code:'',type:'CERTIFICATE' as 'SKILL'|'CERTIFICATE',name:'',description:'',requiresExpiry:true})
const submission=ref({qualificationId:'',regionId:'',credentialNumber:'',validFrom:new Date().toISOString().slice(0,10),
  validUntil:'',evidenceDescription:''})
if(!isAdmin.value)bindDraft(toRef(submission.value,'evidenceDescription'),'qualification')
const selectedQualification=computed(()=>catalog.value.find(x=>String(x.id)===submission.value.qualificationId))
const activeCatalog=computed(()=>catalog.value.filter(x=>x.status==='ACTIVE'))
const statusNames:Record<string,string>={PENDING:'待审核',VERIFIED:'已核验',REJECTED:'未通过',REVOKED:'已撤销'}
function localError(e:unknown){return errorMessage(e)}
async function loadCatalog(){
  catalog.value=(await technicianQualifications.catalog()).data
}
async function loadRequirements(){
  requirementSets.value=[];requirementLevels.value={};requirementReason.value=''
  if(!selectedGlobalVersion.value)return
  const result=await technicianQualifications.requirements(Number(selectedGlobalVersion.value))
  requirementSets.value=result.data
  const levels:Record<number,''|'REQUIRED'|'PREFERRED'>={}
  for(const item of currentRequirementSet.value?.requirements??[])levels[item.qualificationId]=item.requirementLevel
  requirementLevels.value=levels
}
async function load(){
  busy.value=true;error.value=''
  try{
    if(isAdmin.value&&props.section==='pending'){
      pending.value=(await technicianQualifications.pending()).data
      return
    }
    if(isAdmin.value&&props.section==='verified'){
      verified.value=(await technicianQualifications.verified()).data
      people.value=(await technicianQualifications.technicians()).data
      await loadCatalog()
      return
    }
    await loadCatalog()
    if(isAdmin.value){
      const [p,o]=await Promise.all([technicianQualifications.pending(),faultReports.options()])
      pending.value=p.data
      globalOptions.value=o.data
      if(!selectedGlobalVersion.value&&globalOptions.value.length)
        selectedGlobalVersion.value=String(globalOptions.value[0].categoryVersionId)
      if(selectedGlobalVersion.value)await loadRequirements()
    }else if(auth.session.userId){
      const [r,s]=await Promise.all([
        technicianQualifications.records(auth.session.userId),
        technicianQualifications.serviceRegions(auth.session.userId)
      ])
      records.value=r.data;serviceRegions.value=s.data
      if(!submission.value.regionId&&serviceRegions.value.length)
        submission.value.regionId=String(serviceRegions.value[0].id)
      if(!submission.value.qualificationId&&activeCatalog.value.length)
        submission.value.qualificationId=String(activeCatalog.value[0].id)
    }
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function createCatalog(){
  if(busy.value)return
  busy.value=true;error.value='';notice.value=''
  try{
    await technicianQualifications.createCatalog({
      code:form.value.code.trim().toUpperCase(),type:form.value.type,name:form.value.name.trim(),
      description:form.value.description.trim()||null,requiresExpiry:form.value.requiresExpiry
    },crypto.randomUUID())
    form.value={code:'',type:'CERTIFICATE',name:'',description:'',requiresExpiry:true}
    await loadCatalog();notice.value='资质字典已新增。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function disableCatalog(item:TechnicianQualificationCatalogItem){
  if(busy.value||item.status!=='ACTIVE')return
  const reason=disableReasons.value[item.id]?.trim()||''
  if(!reason){error.value='停用资质前必须填写原因。';return}
  busy.value=true;error.value='';notice.value=''
  try{
    await technicianQualifications.disableCatalog(item.id,item.rowVersion,{reason,confirmed:true},crypto.randomUUID())
    delete disableReasons.value[item.id]
    await loadCatalog()
    notice.value='资质字典项已停用；历史要求集及已创建工单的规则快照保持不变。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function saveRequirements(){
  if(busy.value||!selectedGlobalVersion.value)return
  if(!requirementReason.value.trim()){error.value='请填写要求集变更原因。';return}
  busy.value=true;error.value='';notice.value=''
  try{
    const requirements=Object.entries(requirementLevels.value)
      .filter(([,level])=>level==='REQUIRED'||level==='PREFERRED')
      .map(([id,requirementLevel])=>({qualificationId:Number(id),requirementLevel:requirementLevel as 'REQUIRED'|'PREFERRED'}))
    await technicianQualifications.replaceRequirements(Number(selectedGlobalVersion.value),currentRequirementSet.value?.versionNo??0,
      {reason:requirementReason.value.trim(),requirements},crypto.randomUUID())
    await loadRequirements();notice.value='已发布新的资质要求版本；已创建工单继续使用原规则快照。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
type Entry=typeof verified.value[number]
const editing=ref(false),person=ref(0),area=ref(0),skill=ref(0),until=ref(''),number=ref(''),reason=ref(''),problem=ref('')
const removing=ref<Entry|null>(null)
const technicians=computed(()=>Array.from(new Map(people.value.map(p=>[p.id,p])).values()))
const selectedSkill=computed(()=>activeCatalog.value.find(c=>c.id===skill.value))
function edit(r?:Entry){
 person.value=r?.technicianUserId||0;area.value=r?.regionId||0
 removing.value=null;skill.value=0;until.value=number.value=reason.value=problem.value=''
 editing.value=true
}
async function saveSkill(){
 if(busy.value||!reason.value.trim())return
 busy.value=true;problem.value=''
 try{
   const r=removing.value
   if(r)await technicianQualifications.review(r.id,r.rowVersion,{decision:'REVOKE',reason:reason.value.trim()},crypto.randomUUID())
   else await technicianQualifications.grant({technicianId:person.value,regionId:area.value,qualificationId:skill.value,credentialNumber:number.value.trim(),validUntil:until.value,reason:reason.value.trim()},crypto.randomUUID())
   editing.value=false
   await load()
   notice.value=r?'已撤销资质，审核历史已保留。':'资质已添加。'
 }catch(e){problem.value=localError(e)}
 finally{busy.value=false}
}
async function review(record:TechnicianQualificationRecord,decision:'APPROVE'|'REJECT'){
  if(busy.value)return
  const reason=reviewReasons.value[record.id]?.trim()||''
  if(!reason){error.value='请填写审核原因。';return}
  busy.value=true;error.value='';notice.value=''
  try{
    await technicianQualifications.review(record.id,record.rowVersion,{decision,reason},crypto.randomUUID())
    delete reviewReasons.value[record.id]
    await load()
    notice.value=decision==='APPROVE'?'资质已核验通过。':'资质审核已驳回。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function submitEvidence(){
  if(busy.value||!auth.session.userId)return
  if(!submission.value.qualificationId||!submission.value.regionId){error.value='请选择资质与服务区域。';return}
  if(selectedQualification.value?.requiresExpiry&&!submission.value.validUntil){error.value='该证书必须填写有效期截止日期。';return}
  if(submission.value.validUntil&&submission.value.validUntil<=submission.value.validFrom){error.value='有效期截止日期必须晚于生效日期。';return}
  busy.value=true;error.value='';notice.value=''
  try{
    await technicianQualifications.submit(auth.session.userId,{
      qualificationId:Number(submission.value.qualificationId),regionId:Number(submission.value.regionId),
      credentialNumber:submission.value.credentialNumber.trim()||null,validFrom:submission.value.validFrom,
      validUntil:submission.value.validUntil||null,evidenceDescription:submission.value.evidenceDescription.trim()
    },crypto.randomUUID())
    submission.value.credentialNumber='';submission.value.evidenceDescription=''
    const result=await technicianQualifications.records(auth.session.userId)
    records.value=result.data;notice.value='资质材料说明已提交，待业务管理员审核。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
watch(selectedGlobalVersion,async()=>{
  if(isAdmin.value&&selectedGlobalVersion.value){
    try{await loadRequirements()}catch(e){error.value=localError(e)}
  }
})
let initialized=false
onActivated(async()=>{
  if(!initialized||props.section){initialized=true;await load();return}
  if(isAdmin.value)try{pending.value=(await technicianQualifications.pending()).data}catch(e){error.value=localError(e)}
})
</script>

<template>
<section class="panel">
  <div class="section-head">
    <div>
      <PageHeading>{{title}}</PageHeading>
    </div>
    <div class="qualification-links">
      <template v-if="isAdmin&&!props.section">
        <RouterLink to="/admin/technician-qualifications/pending">待审核资质<CountBubble :value="pending.length" /></RouterLink>
        <RouterLink to="/admin/technician-qualifications/verified">维修人员有效资质</RouterLink>
      </template>
      <button v-if="props.section==='verified'" class="primary" :disabled="busy" @click="edit()">添加资质</button>
      <button class="secondary" :disabled="busy" @click="load">刷新</button>
    </div>
  </div>
  <p v-if="error" class="error" role="alert">{{error}}</p>
  <p v-if="notice" class="notice" role="status">{{notice}}</p>

  <template v-if="isAdmin">
    <template v-if="!props.section">
    <section class="subsection">
      <h2>资质字典</h2>
      
      <form class="editor-grid" @submit.prevent="createCatalog">
        <label>资质编码<input v-model="form.code" required maxlength="64" pattern="[A-Z][A-Z0-9_]{1,63}" placeholder="ELECTRICAL_SAFETY_CERT"></label>
        <label>类型<select v-model="form.type"><option value="SKILL">技能</option><option value="CERTIFICATE">证书</option></select></label>
        <label>名称<input v-model="form.name" required maxlength="120"></label>
        <label class="check"><input v-model="form.requiresExpiry" type="checkbox">需要填写有效期</label>
        <label class="wide">说明<textarea v-model="form.description" maxlength="500"></textarea></label>
        <div class="wide"><button :disabled="busy">新增资质字典项</button></div>
      </form>
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>编码</th><th>名称</th><th>类型</th><th>有效期</th><th>状态</th><th>操作</th></tr></thead>
        <tbody><tr v-for="item in catalog" :key="item.id">
          <td>{{item.qualificationCode}}</td><td>{{item.name}}</td><td>{{item.qualificationType==='SKILL'?'技能':'证书'}}</td>
          <td>{{item.requiresExpiry?'必填':'非必填'}}</td><td>{{item.status==='ACTIVE'?'启用':'停用'}}</td>
          <td>
            <template v-if="item.status==='ACTIVE'">
              <input v-model="disableReasons[item.id]" maxlength="1000" aria-label="资质停用原因" placeholder="填写停用原因">
              <button class="secondary" :disabled="busy" @click="disableCatalog(item)">停用</button>
            </template>
            <span v-else class="muted">已停用</span>
          </td>
        </tr><tr v-if="!catalog.length"><td colspan="6">暂无资质字典项。</td></tr></tbody></table></RecordSearch></div>
    </section>

    <section class="subsection">
      <h2>故障类别资质要求</h2>
      
      <label>全局故障类别版本
        <select data-guide-field="selectedGlobalVersion" v-model="selectedGlobalVersion">
          <option value="">请选择</option>
          <option v-for="item in globalOptions" :key="item.categoryVersionId" :value="String(item.categoryVersionId)">
            {{item.name}} · {{item.code}} · v{{item.version}}
          </option>
        </select>
      </label>
      <p class="muted">
        当前要求集：{{currentRequirementSet?'#'+currentRequirementSet.id+' · v'+currentRequirementSet.versionNo:'尚未发布'}}
      </p>
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>资质</th><th>类型</th><th>要求等级</th><th>有效期</th></tr></thead>
        <tbody><tr v-for="item in activeCatalog" :key="item.id">
          <td>{{item.name}} <small>{{item.qualificationCode}}</small></td>
          <td>{{item.qualificationType==='SKILL'?'技能':'证书'}}</td>
          <td><select data-guide-field="requirementLevels" v-model="requirementLevels[item.id]">
            <option value="">不要求</option><option value="REQUIRED">必需</option><option value="PREFERRED">优先</option>
          </select></td>
          <td>{{item.requiresExpiry?'必须有效':'不限'}}</td>
        </tr><tr v-if="!activeCatalog.length"><td colspan="4">请先新增启用的资质字典项。</td></tr></tbody></table></RecordSearch></div>
      <label>变更原因<textarea data-guide-field="requirementReason" v-model="requirementReason" required maxlength="1000" placeholder="说明新增、调整或取消资质要求的原因。"></textarea></label>
      <button class="primary primary-action"  :disabled="busy||!selectedGlobalVersion" @click="saveRequirements">保存并发布要求</button>
    </section>

    </template>
    <section v-else-if="props.section==='verified'" class="subsection">
      <RecordSearch><table><thead><tr><th>维修人员</th><th>资质</th><th>服务区域</th><th>有效期至</th><th>操作</th></tr></thead>
        <tbody><tr v-for="r in verified" :key="r.id"><td>{{r.technicianName}} · #{{r.technicianUserId}}</td><td>{{r.qualificationName}}</td><td>{{r.regionName}}</td><td>{{r.validUntil||'长期有效'}}</td><td><button class="secondary" :disabled="busy" @click="edit(r)">编辑</button></td></tr></tbody>
      </table></RecordSearch>
      <DetailDialog v-if="editing" @close="!busy&&(editing=false)">
        <form class="skill-edit" @submit.prevent="saveSkill">
          <div class="row"><h2>编辑维修人员资质</h2><button class="secondary" type="button" :disabled="busy" @click="editing=false">关闭</button></div>
          <label>维修人员<select data-guide-field="person" v-model="person" :disabled="busy||!!removing" @change="area=0"><option :value="0">请选择人员</option><option v-for="p in technicians" :key="p.id" :value="p.id">{{p.name}} · #{{p.id}}</option></select></label>
          <template v-if="person&&!removing">
            <strong>当前有效资质</strong>
            <div class="row" v-for="r in verified.filter(r=>r.technicianUserId===person)" :key="r.id">
              <span>{{r.qualificationName}} · {{r.regionName}}</span>
              <button type="button" class="remove" :disabled="busy" @click="removing=r;reason=problem=''">撤销</button>
            </div>
            <div class="row">
              <label>服务区域<select data-guide-field="area" v-model="area"><option :value="0">请选择区域</option><option v-for="p in people.filter(x=>x.id===person)" :key="p.regionId" :value="p.regionId">{{p.regionName}}</option></select></label>
              <label>新增资质<select data-guide-field="skill" v-model="skill" @change="number=until=''"><option :value="0">请选择资质</option><option v-for="c in activeCatalog" :key="c.id" :value="c.id">{{c.name}}</option></select></label>
            </div>
            <label v-if="selectedSkill?.qualificationType==='CERTIFICATE'">证书编号<input data-guide-field="number" v-model="number" required maxlength="120"></label>
            <label>有效期至{{selectedSkill?.requiresExpiry?'（必填）':'（留空为长期有效）'}}<input data-guide-field="until" v-model="until" type="date" :required="selectedSkill?.requiresExpiry"></label>
          </template>
          <p v-if="removing">确认撤销 {{removing.technicianName}} 在 {{removing.regionName}} 的「{{removing.qualificationName}}」资质？</p>
          <label v-if="person">{{removing?'撤销原因':'核验依据'}}<textarea data-guide-field="reason" v-model.trim="reason" required maxlength="1000"></textarea></label>
          <p v-if="problem" class="error">{{problem}}</p>
          <div class="row" v-if="person">
            <button class="secondary" type="button" :disabled="busy" @click="removing?edit(removing):editing=false">取消</button>
            <button :class="removing?'remove':'primary'" :disabled="busy||!reason||(!removing&&(!area||!skill))">{{removing?'确认撤销':'确认添加'}}</button>
          </div>
        </form>
      </DetailDialog>
      <p v-if="!verified.length">暂无有效资质</p>
    </section>
    <section v-else class="subsection">
      
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>维修人员</th><th>资质</th><th>区域</th><th>证书编号</th><th>有效期</th><th>材料说明 / 审核</th></tr></thead>
        <tbody><tr v-for="record in pending" :key="record.id">
          <td>{{record.technicianName}} · #{{record.technicianUserId}}</td>
          <td>{{record.qualificationName}}<small>{{record.qualificationCode}}</small></td>
          <td>{{record.regionName}}</td><td>{{record.credentialNumber||'—'}}</td>
          <td>{{record.validFrom}} 至 {{record.validUntil||'无截止日期'}}</td>
          <td class="review-cell"><p>{{record.evidenceDescription}}</p>
            <textarea data-guide-field="reviewReasons" v-model="reviewReasons[record.id]" maxlength="1000" placeholder="填写核验依据或驳回原因"></textarea>
            <div class="actions"><button :disabled="busy" @click="review(record,'APPROVE')">核验通过</button>
              <button class="secondary" :disabled="busy" @click="review(record,'REJECT')">驳回</button></div>
          </td>
        </tr><tr v-if="!pending.length"><td colspan="6">当前授权区域没有待审核资质。</td></tr></tbody></table></RecordSearch></div>
      
    </section>
  </template>

  <template v-else>
    <section class="subsection">
      <h2>提交技能 / 证书</h2>
      <form class="editor-grid" @submit.prevent="submitEvidence">
        <label>资质项目<select v-model="submission.qualificationId" required>
          <option value="">请选择</option><option v-for="item in activeCatalog" :key="item.id" :value="String(item.id)">
            {{item.name}} · {{item.qualificationType==='SKILL'?'技能':'证书'}}{{item.requiresExpiry?' · 需有效期':''}}
          </option>
        </select></label>
        <label>适用服务区域<select v-model="submission.regionId" required>
          <option value="">请选择</option><option v-for="region in serviceRegions" :key="region.id" :value="String(region.id)">{{region.name}}</option>
        </select></label>
        <label>证书编号（可选）<input v-model="submission.credentialNumber" maxlength="120"></label>
        <label>生效日期<input v-model="submission.validFrom" type="date" required></label>
        <label>有效期截止日期<input v-model="submission.validUntil" type="date" :required="!!selectedQualification?.requiresExpiry"></label>
        <label class="wide">材料说明<textarea v-model="submission.evidenceDescription" required maxlength="1000" placeholder="填写证书名称、发证机构、技能考核情况或其他核验信息。"></textarea></label>
        <div class="wide"><button :disabled="busy||!activeCatalog.length||!serviceRegions.length">提交审核</button></div>
      </form>
    </section>
    <section class="subsection">
      <h2>我的资质记录</h2>
      <DetailDialog v-if="viewed" @close="viewed=null"><section class="editor">
        <div class="section-head"><h2>{{viewed.qualificationName}}</h2><button class="secondary" @click="viewed=null">关闭</button></div>
        <p>{{viewed.regionName}} · {{viewed.credentialNumber||'未填写证书编号'}}</p>
        <p>有效期 {{viewed.validFrom}} 至 {{viewed.validUntil||'长期有效'}}</p>
        <p>材料说明 {{viewed.evidenceDescription}}</p><p>提交时间 {{new Date(viewed.submittedAt).toLocaleString()}}</p>
        <span class="tag" :data-state="viewed.status">{{statusNames[viewed.status]}}</span>
      </section></DetailDialog>
      <div class="table-wrap"><RecordSearch><table class="mine"><thead><tr><th>资质</th><th>适用区域</th><th>证书编号</th><th>有效期</th><th>状态</th><th>审核意见</th><th>操作</th></tr></thead>
        <tbody><tr v-for="record in records" :key="record.id">
          <td>{{record.qualificationName}}<small>{{record.qualificationCode}}</small></td><td>{{record.regionName}}</td>
          <td>{{record.credentialNumber||'—'}}</td><td>{{record.validFrom}} 至 {{record.validUntil||'无截止日期'}}</td>
          <td><span class="tag" :data-state="record.status">{{statusNames[record.status]}}</span></td>
          <td>{{decisions[record.lastDecision||'']||'尚未审核'}}</td><td><button class="secondary" @click="viewed=record">查看详情</button></td>
        </tr><tr v-if="!records.length"><td colspan="7">尚未提交技能或证书记录。</td></tr></tbody></table></RecordSearch></div>
    </section>
  </template>
</section>
</template>

<style scoped>
.qualification-links{display:flex;align-items:stretch;gap:16px;margin:8px 0 16px}
.qualification-links a{position:relative;display:inline-flex;align-items:center;padding:10px 18px;border:1px solid #a9cbc5;border-radius:8px;background:#f1f8f6;color:#145c54;font-weight:600;text-decoration:none}
.qualification-links a:hover{background:#dcefeb}
.qualification-links .nav-count{margin-left:10px}
.skill-edit{display:grid;gap:18px;max-width:640px;margin:auto;padding:16px}.skill-edit h2{margin:0}.skill-edit label{display:grid;gap:6px}.skill-edit .row{display:flex;align-items:center;gap:16px;justify-content:space-between}.skill-edit .row label{flex:1}.skill-edit .remove{color:#a12f2b;border-color:#e0aca9;background:#fff5f4}

.subsection{margin-top:28px;padding-top:20px;border-top:1px solid var(--border,#d7dee8)}
.subsection h2{margin:0 0 10px}
.editor-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px;margin:16px 0}
.editor-grid label{display:flex;flex-direction:column;gap:6px}
.editor-grid .wide{grid-column:1/-1}
.check{display:flex!important;flex-direction:row!important;align-items:center}
.check input{width:auto}
.table-wrap{overflow-x:auto;margin-top:14px}
.mine td{vertical-align:middle;padding:14px 12px}.mine :is(th,td):nth-last-child(-n+3){text-align:center;white-space:nowrap;width:12%}.mine button{min-width:94px;margin:0;padding:8px 16px;white-space:nowrap}
table{width:100%;border-collapse:collapse}
th,td{text-align:left;vertical-align:top;padding:10px;border-bottom:1px solid var(--border,#d7dee8);font-size:.92rem}
td small{display:block;color:var(--muted,#667085);margin-top:3px}
.review-cell{min-width:260px}
.review-cell p{white-space:pre-wrap;margin:0 0 8px}
.review-cell textarea{min-width:230px;min-height:70px}
td input{max-width:210px;margin-bottom:6px}
.actions{display:flex;gap:14px;flex-wrap:wrap;margin-top:8px}
.primary-action{margin-top:10px}
@media(max-width:720px){.editor-grid{grid-template-columns:1fr}.editor-grid .wide{grid-column:auto}}
</style>
