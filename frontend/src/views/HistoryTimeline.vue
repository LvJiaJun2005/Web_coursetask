<script setup lang="ts">
import { computed,ref } from 'vue'
const query=ref('')
const props=defineProps<{history:unknown}>()
type Row=Record<string,unknown>
const words:Record<string,string>={ACTIVE:'在用',INACTIVE:'停用',DISABLED:'停用',RETIRED:'已退役',REPLACED:'已更换',VERIFIED:'位置已核实',UNVERIFIED:'位置未核实',PENDING:'待核实',CREATE:'创建设施档案',CREATED:'创建设施档案',UPDATE:'修改设施档案',STATUS_CHANGE:'变更设施状态',LOCATION_CHANGE:'更新设施位置',REPLACE:'更换设施',MAINTENANCE:'维修中'}
function label(v:unknown){return words[String(v)]||''}
function time(v:unknown){const t=Date.parse(String(v));return Number.isFinite(t)?t:0}
function describe(kind:string,r:Row){
  let snapshot:Row={}
  try{snapshot=typeof r.snapshot==='string'?JSON.parse(r.snapshot)||{}:{} }catch{ /* 旧档案可能没有可读快照 */ }
  const d={...snapshot,...r}
  const at=time(d.recordedAt??d.recorded_at??d.effectiveFrom??d.effective_from??d.createdAt)
  const actor=d.actorId??d.actor_id
  let action=label(d.action)||(kind==='archive'?'记录设施档案':d.source?'发布区域边界':'更新目录')
  if(kind==='locations')action='记录设施位置'
  if(kind==='regions')action=(d.previousRegionId?'从区域 '+d.previousRegionId+' 调整至':'归入')+'区域 '+d.regionId
  if(kind==='replacements')action='用设施 '+d.newFacilityId+' 替换了设施 '+d.oldFacilityId
  const fields=[d.name,d.locationText,label(d.status),label(d.verification),d.version!=null?'第 '+d.version+' 版':'']
  if(typeof d.longitude==='number'&&typeof d.latitude==='number')fields.push('经度 '+d.longitude.toFixed(6)+'，纬度 '+d.latitude.toFixed(6))
  const source=d.source??d.data_source
  const note=[source?'来源为'+source:'',d.accuracyNote,d.qualityIssue?'位置问题为'+(label(d.qualityIssue)||'需复核'):'',d.reason?'原因是'+d.reason:''].filter(Boolean).join('。')
  return {at,action,actor,summary:fields.filter(Boolean).join(' · '),note}
}
const rows=computed(()=>{
 const groups=Array.isArray(props.history)?{catalog:props.history}:props.history as Row
 return Object.entries(groups||{}).flatMap(([kind,list])=>Array.isArray(list)?list.map(row=>describe(kind,row)):[]).sort((a,b)=>b.at-a.at)
})
</script>
<template>
 <input type="search" v-model.trim="query" placeholder="搜索操作、变更内容或原因"><ol class="timeline">
  <li v-for="(row,index) in rows.filter(x=>[x.action,x.actor,x.summary,x.note].join().includes(query))" :key="index">
   <small>{{ row.at ? new Date(row.at).toLocaleString('zh-CN',{timeZone:'Asia/Shanghai',hour12:false}) : '时间未记录' }} <span v-if="row.actor"> · 操作人编号 {{ row.actor }}</span></small>
   <strong>{{ row.action }}</strong>
   <div v-if="row.summary">{{ row.summary }}</div>
   <div v-if="row.note" class="note">{{ row.note }}</div>
  </li>
 </ol>
 <p v-if="!rows.length">暂无历史记录</p>
</template>
<style scoped>
.timeline{list-style:none;padding:0 12px;line-height:1.65;overflow-wrap:anywhere}
.timeline li{position:relative;border-left:2px solid #cee3df;padding:0 20px 22px}
.timeline li:before{content:'';position:absolute;left:-6px;top:8px;background:#31746a;width:10px;height:10px;border-radius:50%}
.timeline strong{display:block;font-size:16px}
.timeline small,.note{color:#52697b;font-size:13px}
</style>
