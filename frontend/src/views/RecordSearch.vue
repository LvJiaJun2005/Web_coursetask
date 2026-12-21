<script setup lang="ts">
import {ref,onMounted,onUnmounted,watch} from 'vue'
const host=ref<HTMLElement>()
const query=ref('')
const count=ref(0)
function filter(){
 const rows=host.value?.querySelectorAll('tbody > tr, .report-timeline > li, .history-card, .timeline-item')
 let found=0
 rows?.forEach(row=>{
   const match=(row.textContent??'').toLowerCase().includes(query.value.trim().toLowerCase())
   row.toggleAttribute('hidden',!match)
   if(match)found++
 })
 count.value=found
}
const observer=new MutationObserver(filter)
onMounted(()=>{if(host.value)observer.observe(host.value,{childList:true,subtree:true,characterData:true});filter()})
watch(query,filter)
onUnmounted(()=>observer.disconnect())
</script>
<template>
  <div class="record-filter">
    <input v-model="query" type="search" aria-label="筛选当前列表" placeholder="输入关键词筛选当前列表">
    <span v-if="query" role="status">{{count?'匹配 '+count+' 条':'没有匹配记录'}}</span>
  </div>
  <div ref="host"><slot /></div>
</template>
<style scoped>
.record-filter{display:flex;align-items:center;gap:14px;margin:6px 0 12px;color:#506579}
.record-filter input{width:min(100%,340px);padding:8px 12px}
:deep([hidden]){display:none!important}
</style>
