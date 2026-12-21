<script setup lang="ts">
import RecordSearch from "./RecordSearch.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { useAuth } from '../auth'
import {
  errorMessage,faultReports,technicianQualifications,
  type FaultCategoryOption,type QualificationRequirementSet,
  type TechnicianQualificationCatalogItem,type TechnicianQualificationRecord,type TechnicianQualificationReviewRecord,
  type TechnicianServiceRegion
} from '../api'

const auth=useAuth()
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
    submission.value={...submission.value,credentialNumber:'',evidenceDescription:''}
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
onMounted(load)
</script>

<template>
<section class="panel">
  <div class="section-head">
    <div>
      <span class="eyebrow">技能与资质</span>
      <h1>{{isAdmin?'维修技能与资质管理':'我的技能与资质'}}</h1>
      <p class="muted">{{isAdmin?'维护资质字典、配置故障类别要求并审核授权区域内维修人员提交的资质。':'提交本人技能/证书信息，查看管理员核验结果；只有已核验且在有效期内的资质才参与派单匹配。'}}</p>
    </div>
    <button class="secondary" :disabled="busy" @click="load">刷新</button>
  </div>
  <p v-if="error" class="error" role="alert">{{error}}</p>
  <p v-if="notice" class="notice" role="status">{{notice}}</p>

  <template v-if="isAdmin">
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
        <select v-model="selectedGlobalVersion">
          <option value="">请选择</option>
          <option v-for="item in globalOptions" :key="item.categoryVersionId" :value="String(item.categoryVersionId)">
            {{item.name}} · {{item.code}} · v{{item.version}}
          </option>
        </select>
      </label>
      <p class="muted">
        当前要求集：{{currentRequirementSet?'#'+currentRequirementSet.id+' · v'+currentRequirementSet.versionNo:'尚未发布（首次发布版本为 v1）'}}
      </p>
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>资质</th><th>类型</th><th>要求等级</th><th>有效期</th></tr></thead>
        <tbody><tr v-for="item in activeCatalog" :key="item.id">
          <td>{{item.name}} <small>{{item.qualificationCode}}</small></td>
          <td>{{item.qualificationType==='SKILL'?'技能':'证书'}}</td>
          <td><select v-model="requirementLevels[item.id]">
            <option value="">不要求</option><option value="REQUIRED">必需</option><option value="PREFERRED">优先</option>
          </select></td>
          <td>{{item.requiresExpiry?'必须有效':'不限'}}</td>
        </tr><tr v-if="!activeCatalog.length"><td colspan="4">请先新增启用的资质字典项。</td></tr></tbody></table></RecordSearch></div>
      <label>变更原因<textarea v-model="requirementReason" required maxlength="1000" placeholder="说明新增、调整或取消资质要求的原因。"></textarea></label>
      <button class="primary-action"  :disabled="busy||!selectedGlobalVersion" @click="saveRequirements">保存并发布要求</button>
    </section>

    <section class="subsection">
      <h2>待审核资质</h2>
      
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>维修人员</th><th>资质</th><th>区域</th><th>证书编号</th><th>有效期</th><th>材料说明 / 审核</th></tr></thead>
        <tbody><tr v-for="record in pending" :key="record.id">
          <td>{{record.technicianName}} · #{{record.technicianUserId}}</td>
          <td>{{record.qualificationName}}<small>{{record.qualificationCode}}</small></td>
          <td>{{record.regionName}}</td><td>{{record.credentialNumber||'—'}}</td>
          <td>{{record.validFrom}} 至 {{record.validUntil||'无截止日期'}}</td>
          <td class="review-cell"><p>{{record.evidenceDescription}}</p>
            <textarea v-model="reviewReasons[record.id]" maxlength="1000" placeholder="填写核验依据或驳回原因"></textarea>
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
      <p class="muted">提交后状态为“待审核”。管理员核验通过前，该记录不会用于派单资格匹配。当前版本通过证书编号和材料说明登记，证书文件附件上传尚未接入。</p>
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
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>资质</th><th>适用区域</th><th>证书编号</th><th>有效期</th><th>状态</th><th>审核意见</th></tr></thead>
        <tbody><tr v-for="record in records" :key="record.id">
          <td>{{record.qualificationName}}<small>{{record.qualificationCode}}</small></td><td>{{record.regionName}}</td>
          <td>{{record.credentialNumber||'—'}}</td><td>{{record.validFrom}} 至 {{record.validUntil||'无截止日期'}}</td>
          <td><span class="tag" :data-state="record.status">{{statusNames[record.status]}}</span></td>
          <td>{{decisions[record.lastDecision||'']||'尚未审核'}} <button class="secondary" @click="viewed=record">查看详情</button></td>
        </tr><tr v-if="!records.length"><td colspan="6">尚未提交技能或证书记录。</td></tr></tbody></table></RecordSearch></div>
    </section>
  </template>
</section>
</template>

<style scoped>
.subsection{margin-top:28px;padding-top:20px;border-top:1px solid var(--border,#d7dee8)}
.subsection h2{margin:0 0 10px}
.editor-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px;margin:16px 0}
.editor-grid label{display:flex;flex-direction:column;gap:6px}
.editor-grid .wide{grid-column:1/-1}
.check{display:flex!important;flex-direction:row!important;align-items:center}
.check input{width:auto}
.table-wrap{overflow-x:auto;margin-top:14px}
table{width:100%;border-collapse:collapse}
th,td{text-align:left;vertical-align:top;padding:10px;border-bottom:1px solid var(--border,#d7dee8);font-size:.92rem}
td small{display:block;color:var(--muted,#667085);margin-top:3px}
.review-cell{min-width:260px}
.review-cell p{white-space:pre-wrap;margin:0 0 8px}
.review-cell textarea{min-width:230px;min-height:70px}
td input{max-width:210px;margin-bottom:6px}
.actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:8px}
.primary-action{margin-top:10px}
@media(max-width:720px){.editor-grid{grid-template-columns:1fr}.editor-grid .wide{grid-column:auto}}
</style>
