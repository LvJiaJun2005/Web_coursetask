<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import RecordSearch from "./RecordSearch.vue"
import HistoryTimeline from "./HistoryTimeline.vue"
import DetailDialog from "./DetailDialog.vue"
import { onMounted, ref } from 'vue'
import { catalog, errorMessage, type RegionEntry, type CategoryEntry } from '../api'
const regions=ref<RegionEntry[]>([]), categories=ref<CategoryEntry[]>([])
const error=ref(''), notice=ref(''), busy=ref(false), categoryAdmin=ref(false)
const mode=ref<'region'|'rename'|'boundary'|'category'|'categoryEdit'|null>(null)
const selected=ref<RegionEntry|null>(null), history=ref<unknown>(null)
const form=ref({code:'',name:'',parent:'',reason:'',status:'ACTIVE',geometry:'',source:'',confirmed:false})
let key=''
function depth(items:RegionEntry[], item:RegionEntry) {
  let d=0,p=item.parentId; const seen=new Set<number>()
  while(p!==null&&!seen.has(p)&&d<3){seen.add(p);d++;p=items.find(x=>x.id===p)?.parentId??null}
  return d
}
function tree(items:RegionEntry[]) {
  const ordered:RegionEntry[]=[]
  function walk(parent:number|null) {
    for(const item of items.filter(x=>x.parentId===parent)){ordered.push(item);walk(item.id)}
  }
  walk(null)
  return [...ordered,...items.filter(x=>!ordered.includes(x))]
}
async function load(){
  try{regions.value=await catalog.regions()}catch(e){error.value=errorMessage(e)}
  try{categories.value=await catalog.categories(true);categoryAdmin.value=true}
  catch{categoryAdmin.value=false;try{categories.value=await catalog.categories()}catch(e){error.value=errorMessage(e)}}
}
function open(kind:NonNullable<typeof mode.value>,item:RegionEntry|null=null){
  mode.value=kind;selected.value=item;error.value='';notice.value='';history.value=null;key=crypto.randomUUID()
  form.value={code:'',name:item?.name??'',parent:kind==='region'&&item?String(item.id):'',reason:'',status:item?.status??'ACTIVE',geometry:'',source:'',confirmed:false}
}
async function submit(){
  if(busy.value)return
  busy.value=true;error.value='';notice.value=''
  const f=form.value,s=selected.value
  try{
    if(mode.value==='region')await catalog.regionCreate({code:f.code,name:f.name,parentId:Number(f.parent),reason:f.reason},key)
    else if(mode.value==='rename'&&s)await catalog.regionRename(s.id,s.rowVersion,{name:f.name,reason:f.reason})
    else if(mode.value==='boundary'&&s)await catalog.boundaryCreate(s.id,{geometry:JSON.parse(f.geometry),source:f.source,reason:f.reason,confirmed:f.confirmed},key)
    else if(mode.value==='category')await catalog.categoryCreate({code:f.code,name:f.name,parentId:f.parent?Number(f.parent):null,reason:f.reason},key)
    else if(mode.value==='categoryEdit'&&s)await catalog.categoryEdit(s.id,s.rowVersion,{name:f.name,status:f.status,reason:f.reason,confirmed:f.confirmed})
    mode.value=null;await load();notice.value='服务器已保存变更。'
  }catch(e){error.value=e instanceof SyntaxError?'GeoJSON 格式错误。':errorMessage(e)}
  finally{busy.value=false}
}
async function show(kind:'region'|'boundary'|'category',id:number){
  error.value='';history.value=null;mode.value=null
  try{history.value=kind==='region'?await catalog.regionHistory(id):kind==='boundary'?await catalog.boundaries(id):await catalog.categoryHistory(id)}
  catch(e){error.value=errorMessage(e)}
}
onMounted(load)
</script>
<template>
<section class="panel">
  <div class="section-head"><div><span class="eyebrow">基础目录</span><PageHeading>区域与设施分类</PageHeading></div><button @click="open('region')">新增区域</button></div>
  <p v-if="error" role="alert" class="error">{{error}}</p><p v-if="notice" role="status" class="notice">{{notice}}</p>
  <h2>区域树</h2>
  <div class="table-wrap"><RecordSearch><table><thead><tr><th>区域名称</th><th>编号 / ID</th><th>末级</th><th>操作</th></tr></thead>
  <tbody><tr v-for="r in tree(regions)" :key="r.id"><td :style="{paddingLeft: (12+depth(regions,r)*24)+'px'}">{{r.name}}</td><td>{{r.code}} / {{r.id}}</td><td>{{r.leaf?'是':'否'}}</td><td class="actions"><button class="secondary" @click="open('region',r)">添加子区域</button><button class="secondary" @click="open('rename',r)">重命名</button><button class="secondary" @click="open('boundary',r)">发布边界</button><button class="secondary" @click="show('region',r.id)">区域历史</button><button class="secondary" @click="show('boundary',r.id)">边界历史</button></td></tr></tbody></table></RecordSearch></div>
  <div class="section-head"><h2>设施分类树</h2><button v-if="categoryAdmin" @click="open('category')">新增分类</button></div>
  <div class="table-wrap"><RecordSearch><table><thead><tr><th>名称</th><th>编码 / ID</th><th>状态</th><th>操作</th></tr></thead><tbody><tr v-for="c in tree(categories)" :key="c.id"><td :style="{paddingLeft:(12+depth(categories,c)*24)+'px'}">{{c.name}}</td><td>{{c.code}} / {{c.id}}</td><td>{{c.status==='ACTIVE'?'启用':'停用'}}</td><td class="actions"><template v-if="categoryAdmin"><button class="secondary" @click="open('categoryEdit',c)">编辑分类</button><button class="secondary" @click="show('category',c.id)">分类历史</button></template></td></tr></tbody></table></RecordSearch></div>
  <DetailDialog v-if="mode" @close="mode=null"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="mode=null">关闭</button></section><section v-if="mode" class="editor"><h2>{{ {region:'新增区域',rename:'重命名区域',boundary:'发布区域边界',category:'新增分类',categoryEdit:'编辑分类'}[mode] }}</h2>
    <form @submit.prevent="submit">
      <template v-if="mode==='region'||mode==='category'"><label>编码<input data-guide-field="form-code" v-model="form.code" required pattern="[A-Z][A-Z0-9_]{1,63}"></label>
        <label>父级<select data-guide-field="form-parent" v-model="form.parent" :required="mode==='region'"><option value="">{{mode==='region'?'请选择父区域':'一级分类'}}</option><option v-for="x in (mode==='region'?regions:categories)" :key="x.id" :value="String(x.id)">{{x.name}} ({{x.id}})</option></select></label></template>
      <label v-if="mode!=='boundary'">名称<input data-guide-field="form-name" v-model="form.name" maxlength="120" required></label>
      <template v-if="mode==='boundary'"><p class="muted">只接受 WGS84 GeoJSON Polygon / MultiPolygon；不得上传真实敏感边界。边界发布不会自动迁移区域或设施。</p><label>GeoJSON 边界<textarea v-model="form.geometry" required maxlength="100000"></textarea></label><label>数据来源<input v-model="form.source" required maxlength="200"></label></template>
      <label v-if="mode==='categoryEdit'">分类状态<select v-model="form.status"><option value="ACTIVE">启用</option><option value="DISABLED">停用</option></select></label>
      <label>变更原因<input data-guide-field="form-reason" v-model="form.reason" maxlength="1000" required></label>
      <label v-if="mode==='boundary'||mode==='categoryEdit'" class="check"><input v-model="form.confirmed" type="checkbox" required>我确认执行上述变更</label>
      <div class="actions"><button :disabled="busy">提交目录操作</button><button type="button" class="secondary" @click="mode=null">取消</button></div>
    </form>
  </section></DetailDialog>
  <DetailDialog v-if="history!==null" @close="history=null"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p></section><section v-if="history!==null" class="editor"><div class="section-head"><h2>历史记录（最近 100 条）</h2><button class="secondary" @click="history=null">关闭历史</button></div><HistoryTimeline :history="history" /></section></DetailDialog>
</section>
</template>
<style scoped>.catalog-history{white-space:pre-wrap;overflow-wrap:anywhere;max-height:500px;overflow:auto}</style>
