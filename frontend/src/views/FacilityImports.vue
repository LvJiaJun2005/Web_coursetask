<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import Pager from "./Pager.vue"
import RecordSearch from "./RecordSearch.vue"
import DetailDialog from "./DetailDialog.vue"
import { onMounted, ref } from 'vue'
import { facilityImports, importHeaders, errorMessage, type ImportBatch, type ImportDetail, type ImportConfirmation } from '../api'

const batches=ref<ImportBatch[]>([]), selected=ref<ImportDetail|null>(null)
const file=ref<File|null>(null), fileInput=ref<HTMLInputElement|null>(null)
const page=ref(1), total=ref(0), busy=ref(false), error=ref(''), notice=ref('')
const confirmed=ref(false), warningsAccepted=ref(false), reason=ref('')
const statusText:Record<ImportBatch['status'],string>={UPLOADED:'待校验',INVALID:'校验不通过',READY:'待确认',COMMITTED:'已导入'}
let uploadKey='',commitKey='',commitSignature=''
function choose(event:Event){
  file.value=(event.target as HTMLInputElement).files?.[0]??null
  uploadKey=crypto.randomUUID()
}
function resetConfirmation(){
  confirmed.value=false;warningsAccepted.value=false;reason.value='';commitKey='';commitSignature=''
}
async function load(p=1){
  const result=await facilityImports.list(p)
  batches.value=result.items;total.value=result.total;page.value=result.page
}
async function run(action:()=>Promise<void>){
  if(busy.value)return
  busy.value=true;error.value='';notice.value=''
  try{await action()}catch(e){error.value=errorMessage(e)}
  finally{busy.value=false}
}
async function download(){
  await run(async()=>{
    const blob=await facilityImports.template()
    const url=URL.createObjectURL(blob)
    const a=document.createElement('a')
    a.href=url;a.download='facility-import-v1.xlsx';a.click()
    setTimeout(()=>URL.revokeObjectURL(url),1000)
  })
}
async function open(id:number){
  await run(async()=>{selected.value=null;resetConfirmation();selected.value=await facilityImports.detail(id)})
}
async function upload(){
  const chosen=file.value
  if(!chosen)return
  if(chosen.size>2*1024*1024||!chosen.name.toLowerCase().endsWith('.xlsx')){error.value='请选择不超过 2 MiB 的 .xlsx 文件。';return}
  await run(async()=>{
    const receipt=await facilityImports.upload(chosen,uploadKey||crypto.randomUUID())
    selected.value=await facilityImports.detail(receipt.data.id)
    resetConfirmation();file.value=null
    if(fileInput.value)fileInput.value.value=''
    await load();notice.value='已保存隔离批次，尚未写入设施档案。'
  })
}
async function validate(){
  const id=selected.value?.batch.id
  if(id===undefined)return
  await run(async()=>{
    selected.value=await facilityImports.validate(id);resetConfirmation()
    await load(page.value);notice.value='预校验结束，请逐行核对错误、警告和原始输入。'
  })
}
async function commit(){
  const b=selected.value?.batch
  if(!b||b.status!=='READY'||!confirmed.value||!reason.value.trim()||(b.warningCount>0&&!warningsAccepted.value))return
  const body:ImportConfirmation={validationRevision:b.validationRevision,confirmed:confirmed.value,acceptWarnings:warningsAccepted.value,reason:reason.value.trim()}
  const signature=JSON.stringify({id:b.id,body})
  if(signature!==commitSignature){commitSignature=signature;commitKey=crypto.randomUUID()}
  await run(async()=>{
    selected.value=await facilityImports.commit(b.id,body,commitKey)
    await load(page.value);notice.value='整批导入成功，已生成设施编号并保存批次历史。'
    resetConfirmation()
  })
}
function date(value:string|null){return value?new Date(value).toLocaleString():'—'}
onMounted(()=>run(()=>load()))
</script>

<template>
<section class="panel import-panel">
  <div class="section-head"><div><span class="eyebrow">设施档案 · 数据维护</span><PageHeading>设施档案批量导入</PageHeading></div>
    <button :disabled="busy" @click="download">下载 Excel 模板</button></div>
  <p v-if="error" class="error" role="alert">{{error}}</p>
  <p v-if="notice" class="notice" role="status">{{notice}}</p>
  <div class="import-flow" aria-label="导入步骤"><span>1 上传</span><span>2 预校验</span><span>3 核对与确认</span><span>4 事务导入</span></div>
  <section class="editor">
    <h2>上传新批次</h2>
    
    <form @submit.prevent="upload">
      <label>Excel 导入文件<input ref="fileInput" type="file" accept=".xlsx,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" @change="choose"></label>
      <button :disabled="busy||!file">上传并暂存</button>
    </form>
  </section>
  <h2>我的导入批次</h2>
  <div class="table-wrap"><RecordSearch><table><thead><tr><th>批次 / 时间</th><th>状态</th><th>行数</th><th>错误 / 警告</th><th>成功数</th><th>操作</th></tr></thead>
    <tbody><tr v-for="b in batches" :key="b.id"><td>#{{b.id}}<br><small>{{date(b.createdAt)}}</small></td><td>{{statusText[b.status]}}</td><td>{{b.rowCount}}</td><td>{{b.errorCount}} / {{b.warningCount}}</td><td>{{b.successCount}}</td><td><button class="secondary" :disabled="busy" @click="open(b.id)">查看批次</button></td></tr><tr v-if="!batches.length"><td colspan="6">暂无批次</td></tr></tbody>
  </table></RecordSearch></div>
  <Pager :page="page" :total="total" :busy="busy" @change="n=>run(()=>load(n))" />
  <DetailDialog v-if="selected" @close="selected=null"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="selected=null">关闭</button></section><section v-if="selected" class="editor">
    <div class="section-head"><div><h2>批次 #{{selected.batch.id}} · {{statusText[selected.batch.status]}}</h2>
      <p>共 {{selected.batch.rowCount}} 行 · {{selected.batch.errorCount}} 个阻断错误 · {{selected.batch.warningCount}} 个警告 · 成功 {{selected.batch.successCount}} 条</p></div>
      <button v-if="selected.batch.status!=='COMMITTED'" :disabled="busy" @click="validate">执行预校验</button></div>
    <p class="muted digest">文件 SHA-256：{{selected.batch.fileDigest}}</p>
    <p v-if="selected.batch.status==='UPLOADED'" class="muted">尚未进行预校验；暂存不会写入设施档案。</p>
    <div v-if="selected.preview.length" class="table-wrap">
      <RecordSearch><table><thead><tr><th>Excel 行号</th><th>设施及输入</th><th>区域 / 分类</th><th>状态 / 公开</th><th>逐行校验结果</th></tr></thead>
        <tbody><tr v-for="r in selected.preview" :key="r.rowNumber">
          <td>{{r.rowNumber}}</td><td><strong>{{r.name||'（空）'}}</strong><br>{{r.locationText}}
            <details><summary>完整输入</summary><dl><template v-for="(label,index) in importHeaders" :key="label"><dt>{{label}}</dt><dd>{{r.suppliedValues[index]||'—'}}</dd></template></dl></details>
          </td><td>{{r.regionCode||'（空）'}}<br>{{r.categoryCode||'（空）'}}</td><td>{{r.status}} / {{r.publicVisible}}</td>
          <td><span v-if="!r.issues.length" class="ok">通过</span><div v-for="(i,index) in r.issues" :key="index" :class="i.severity==='ERROR'?'issue-error':'issue-warning'">{{i.severity==='ERROR'?'错误':'警告'}} · {{i.field}}：{{i.message}}</div></td>
        </tr></tbody></table></RecordSearch>
    </div>
    <p v-if="selected.batch.status==='INVALID'" class="error">存在阻断错误：不能提交本批次。请修正 Excel 后重新上传。</p>
    <form v-if="selected.batch.status==='READY'" class="confirmation" @submit.prevent="commit">
      
      <label>导入原因<input data-guide-field="reason" v-model="reason" maxlength="900" required></label>
      <label v-if="selected.batch.warningCount>0" class="check"><input data-guide-field="warningsAccepted" v-model="warningsAccepted" type="checkbox" required>我已核对并接受全部非阻断警告</label>
      <label class="check"><input data-guide-field="confirmed" v-model="confirmed" type="checkbox" required>我确认提交本批次并新增设施档案</label>
      <button :disabled="busy||!confirmed||!reason.trim()||(selected.batch.warningCount>0&&!warningsAccepted)">确认整批导入</button>
    </form>
    <template v-if="selected.batch.status==='COMMITTED'">
      <p class="notice">已导入 {{selected.batch.successCount}} 条 · {{date(selected.batch.committedAt)}}<br>原因：{{selected.batch.commitReason}}</p>
      <h3>生成的设施编号</h3>
      <div class="table-wrap"><RecordSearch><table><thead><tr><th>Excel 行号</th><th>设施 ID</th><th>生成编号</th></tr></thead><tbody><tr v-for="r in selected.results" :key="r.rowNumber"><td>{{r.rowNumber}}</td><td>{{r.facilityId}}</td><td>{{r.facilityNo}}</td></tr></tbody></table></RecordSearch></div>
    </template>
    <h3>预校验历史</h3>
    <div class="table-wrap"><RecordSearch><table><thead><tr><th>版本</th><th>阻断错误</th><th>警告</th><th>时间</th></tr></thead><tbody><tr v-for="v in selected.validationHistory" :key="v.revision"><td>{{v.revision}}</td><td>{{v.errorCount}}</td><td>{{v.warningCount}}</td><td>{{date(v.recordedAt)}}</td></tr></tbody></table></RecordSearch></div>
  </section></DetailDialog>
</section>
</template>
<style scoped>
.import-flow{display:flex;gap:8px;flex-wrap:wrap;margin:20px 0}.import-flow span{background:#e8f2fd;color:#205a96;padding:8px 12px;border-radius:7px;font-size:13px;font-weight:600}
.import-panel .editor{max-width:none}.digest{overflow-wrap:anywhere}.issue-error,.issue-warning{margin-bottom:6px;max-width:420px;overflow-wrap:anywhere}.issue-error{color:#a82430}.issue-warning{color:#935a13}.ok{color:#176b38}details{margin-top:8px;max-width:360px}summary{cursor:pointer}dl{font-size:12px}dt{color:#61758a}dd{margin:0 0 6px;overflow-wrap:anywhere}.confirmation{margin:20px 0;padding:16px;border:1px solid #cbdbea;border-radius:8px}
</style>
