<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import RecordSearch from "./RecordSearch.vue"
import DetailDialog from "./DetailDialog.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { catalog, faultReports, errorMessage, ApiError, type RegionEntry, type FaultCategoryManaged, type FaultCategoryOption } from '../api'

const regions=ref<RegionEntry[]>([])
const regionId=ref('')
const globalItems=ref<FaultCategoryManaged[]>([])
const regionalItems=ref<FaultCategoryManaged[]>([])
const globalOptions=ref<FaultCategoryOption[]>([])
const mode=ref<'globalCreate'|'globalVersion'|'regionalCreate'|'regionalVersion'|null>(null)
const selected=ref<FaultCategoryManaged|null>(null)
const busy=ref(false),error=ref(''),notice=ref('')
let key=''
const form=ref({code:'',name:'',parentId:'',severityReference:'',globalCategoryVersionId:'',status:'ACTIVE',reason:'',confirmed:false})
const selectedRegion=computed(()=>regions.value.find(r=>String(r.id)===regionId.value))
function localError(e:unknown){return e instanceof Error&&!(e instanceof ApiError)&&!(e instanceof TypeError)?e.message:errorMessage(e)}
async function loadGlobal(){
  const [managed,options]=await Promise.all([faultReports.managedGlobal(),faultReports.options()])
  globalItems.value=managed.data;globalOptions.value=options.data
}
async function loadRegional(){
  regionalItems.value=[]
  if(!regionId.value)return
  const id=Number(regionId.value)
  regionalItems.value=(await faultReports.managedRegional(id)).data
}
async function load(){
  busy.value=true;error.value=''
  try{
    regions.value=await catalog.regions()
    if(!regionId.value&&regions.value.length)regionId.value=String(regions.value[0].id)
    await loadGlobal();await loadRegional()
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
function open(kind:NonNullable<typeof mode.value>,item:FaultCategoryManaged|null=null){
  mode.value=kind;selected.value=item;error.value='';notice.value='';key=crypto.randomUUID()
  form.value={
    code:'',name:item?.name??'',parentId:item?.parentId==null?'':String(item.parentId),
    severityReference:item?.severityReference??'',globalCategoryVersionId:item?.globalCategoryVersionId==null?'':String(item.globalCategoryVersionId),
    status:item?.status??'ACTIVE',reason:'',confirmed:false
  }
}
function close(){mode.value=null;selected.value=null}
async function submit(){
  if(busy.value)return
  busy.value=true;error.value='';notice.value=''
  const f=form.value
  try{
    if(mode.value==='globalCreate'){
      await faultReports.createGlobal({code:f.code.trim(),name:f.name.trim(),root:!f.parentId,...(f.parentId?{parentId:Number(f.parentId)}:{}),severityReference:f.severityReference.trim()||null,reason:f.reason.trim()},key)
    }else if(mode.value==='globalVersion'&&selected.value){
      await faultReports.publishGlobal(selected.value.id,selected.value.rowVersion,{name:f.name.trim(),severityReference:f.severityReference.trim()||null,status:f.status,reason:f.reason.trim(),confirmed:f.confirmed},key)
    }else if(mode.value==='regionalCreate'){
      if(!regionId.value)throw new Error('请先选择有管理权限的区域。')
      await faultReports.createRegional(Number(regionId.value),{code:f.code.trim(),name:f.name.trim(),root:!f.parentId,...(f.parentId?{parentId:Number(f.parentId)}:{}),globalCategoryVersionId:Number(f.globalCategoryVersionId),reason:f.reason.trim()},key)
    }else if(mode.value==='regionalVersion'&&selected.value){
      if(!regionId.value)throw new Error('请先选择区域。')
      await faultReports.publishRegional(Number(regionId.value),selected.value.id,selected.value.rowVersion,
        {name:f.name.trim(),globalCategoryVersionId:Number(f.globalCategoryVersionId),status:f.status,reason:f.reason.trim(),confirmed:f.confirmed},key)
    }else return
    close();await loadGlobal();await loadRegional();notice.value='服务器已保存分类版本。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
onMounted(load)
watch(regionId,()=>{if(regions.value.length)void loadRegional()})
</script>

<template>
<section class="panel">
  <div class="section-head">
    <div><span class="eyebrow">故障分类 · 版本管理</span><PageHeading>故障分类管理</PageHeading>
      
    </div>
    <button :disabled="busy" @click="load">刷新目录</button>
  </div>
  <p v-if="error" class="error" role="alert">{{error}}</p>
  <p v-if="notice" class="notice" role="status">{{notice}}</p>
  <div class="section-head"><h2>全局故障分类</h2><button :disabled="busy" @click="open('globalCreate')">新增全局分类</button></div>
  <div class="table-wrap"><RecordSearch><table><thead><tr><th>分类</th><th>编码 / 层级</th><th>当前版本</th><th>状态</th><th>严重程度参考</th><th>操作</th></tr></thead>
    <tbody><tr v-for="item in globalItems" :key="item.id">
      <td :style="{paddingLeft:(12+Math.max(0,item.level-1)*22)+'px'}">{{item.name}}</td>
      <td>{{item.code}} / L{{item.level}}</td><td>v{{item.currentVersion}} · #{{globalOptions.find(x=>x.id===item.id)?.categoryVersionId??'—'}}</td>
      <td><span class="tag" :data-state="item.status">{{item.status==='ACTIVE'?'启用':'停用'}}</span></td><td><span class="tag" :data-level="item.severityReference">{{item.severityReference||'—'}}</span></td>
      <td><button class="secondary" :disabled="busy" @click="open('globalVersion',item)">发布新版本</button></td>
    </tr><tr v-if="!globalItems.length"><td colspan="6">暂无全局分类</td></tr></tbody></table></RecordSearch></div>

  <div class="section-head regional-heading"><div><h2>区域故障分类</h2></div>
    <div class="region-picker"><label>管理区域<select v-model="regionId"><option value="">请选择</option><option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}} · {{r.code}}</option></select></label>
      <button :disabled="busy||!regionId" @click="open('regionalCreate')">新增区域分类</button></div>
  </div>
  <p v-if="selectedRegion" class="muted">当前区域：{{selectedRegion.name}}（{{selectedRegion.code}}，ID {{selectedRegion.id}}）</p>
  <div class="table-wrap"><RecordSearch><table><thead><tr><th>分类</th><th>编码 / 层级</th><th>当前版本</th><th>全局映射</th><th>状态</th><th>操作</th></tr></thead>
    <tbody><tr v-for="item in regionalItems" :key="item.id">
      <td :style="{paddingLeft:(12+Math.max(0,item.level-1)*22)+'px'}">{{item.name}}</td><td>{{item.code}} / L{{item.level}}</td>
      <td>v{{item.currentVersion}}</td>
      <td>{{globalOptions.find(x=>x.categoryVersionId===item.globalCategoryVersionId)?.name||('全局版本 #'+item.globalCategoryVersionId)}}</td>
      <td><span class="tag" :data-state="item.status">{{item.status==='ACTIVE'?'启用':'停用'}}</span></td><td><button class="secondary" :disabled="busy" @click="open('regionalVersion',item)">发布新版本</button></td>
    </tr><tr v-if="!regionalItems.length"><td colspan="6">{{regionId?'该区域暂无可管理分类':'请先选择授权区域'}}</td></tr></tbody></table></RecordSearch></div>

  <DetailDialog v-if="mode" @close="close()"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="close()">关闭</button></section><section v-if="mode" class="editor" aria-label="分类版本编辑">
    <h2>{{mode==='globalCreate'?'新增全局分类':mode==='globalVersion'?'发布全局分类版本':mode==='regionalCreate'?'新增区域分类':'发布区域分类版本'}}{{selected?' · '+selected.code:''}}</h2>
    <form @submit.prevent="submit">
      <template v-if="mode==='globalCreate'||mode==='regionalCreate'">
        <label>分类编码<input data-guide-field="form-code" v-model="form.code" required pattern="[A-Z][A-Z0-9_]{1,63}" maxlength="64"></label>
        <label>父级分类<select data-guide-field="form-parentId" v-model="form.parentId"><option value="">一级分类</option>
          <option v-for="x in (mode==='globalCreate'?globalOptions.filter(x=>x.level===1):regionalItems.filter(x=>x.level<3&&x.status==='ACTIVE'))" :key="x.id" :value="String(x.id)">{{x.name}} · {{x.code}}</option>
        </select></label>
      </template>
      <label>分类名称<input data-guide-field="form-name" v-model="form.name" required maxlength="120"></label>
      <label v-if="mode==='globalCreate'||mode==='globalVersion'">严重程度参考<input data-guide-field="form-severityReference" v-model="form.severityReference" maxlength="40"></label>
      <label v-if="mode==='regionalCreate'||mode==='regionalVersion'">映射的全局分类版本<select v-model="form.globalCategoryVersionId" required>
        <option value="">请选择当前启用的全局版本</option>
        <option v-for="x in globalOptions" :key="x.categoryVersionId" :value="String(x.categoryVersionId)">{{x.name}} · {{x.code}} · v{{x.version}}</option>
      </select></label>
      <label v-if="mode==='globalVersion'||mode==='regionalVersion'">版本状态<select v-model="form.status"><option value="ACTIVE">启用</option><option value="DISABLED">停用</option></select></label>
      <label v-if="(mode==='globalVersion'||mode==='regionalVersion')&&form.status==='DISABLED'" class="check"><input v-model="form.confirmed" type="checkbox" required>我确认停用该分类版本，并理解相关上报入口可能受到影响</label>
      <label>变更原因<textarea data-guide-field="form-reason" v-model="form.reason" required maxlength="1000"></textarea></label>
      
      <div class="actions"><button :disabled="busy">提交分类变更</button><button type="button" class="secondary" :disabled="busy" @click="close">取消</button></div>
    </form>
  </section></DetailDialog>
</section>
</template>
<style scoped>
.regional-heading{margin-top:28px}.region-picker{display:flex;align-items:flex-end;gap:10px;flex-wrap:wrap}.region-picker label{min-width:260px}
</style>
