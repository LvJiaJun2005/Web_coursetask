<script setup lang="ts">
import {computed} from 'vue'
const props=withDefaults(defineProps<{compact?:boolean,page:number,total:number,size?:number,busy?:boolean}>(),{size:20})
defineEmits<{change:[page:number]}>()
const last=computed(()=>Math.max(1,Math.ceil(props.total/props.size)))
const pages=computed(()=>{
  const start=Math.max(1,Math.min(props.page-3,last.value-7))
  return Array.from({length:Math.min(last.value,8)},(_,i)=>start+i)
})
</script>
<template>
  <nav v-if="compact" class="mini-pager" aria-label="分页">
    <button aria-label="上一页" :disabled="busy||page<=1" @click="$emit('change',page-1)">‹</button>
    <select aria-label="跳转页码" :value="page" :disabled="busy" @change="$emit('change',Number(($event.target as HTMLSelectElement).value))">
      <option v-for="n in last" :value="n" :key="n">{{n}} / {{last}}</option>
    </select>
    <button aria-label="下一页" :disabled="busy||page>=last" @click="$emit('change',page+1)">›</button>
    <span>共 {{total}} 条</span>
  </nav>
  <nav v-else class="numbers" aria-label="分页">
    <button v-if="page>1" :disabled="busy" @click="$emit('change',page-1)">« 上一页</button>
    <button v-if="pages[0]>1" :disabled="busy" @click="$emit('change',1)">[1]</button>
    <button v-for="n in pages" :key="n" :aria-current="page===n?'page':undefined" :disabled="busy||page===n" @click="$emit('change',n)">{{ n }}</button>
    <button v-if="page<last" :disabled="busy" @click="$emit('change',page+1)">下一页 »</button>
    <button v-if="!pages.includes(last)" :disabled="busy" @click="$emit('change',last)">[{{last}}]</button>
    <small>共 {{total}} 条</small>
  </nav>
</template>
<style scoped>
.numbers{display:flex;flex-wrap:wrap;align-items:center;justify-content:flex-end;margin-top:16px;gap:0;background:transparent;padding:0;position:static;height:auto}
.numbers button{background:white;border:1px solid #ccdeda;color:#215f59;border-radius:0;min-width:38px;margin-left:-1px;padding:9px}
.numbers button:hover{background:#ebf6f2}
.numbers button[aria-current]{background:#28655e;color:white;opacity:1}
small{margin-left:12px}
.mini-pager{display:flex;align-items:center;justify-content:center;white-space:nowrap;gap:6px;padding:12px 0 4px;margin:0;background:transparent;position:static;height:auto;font-size:13px;color:#465f70}
.mini-pager button,.mini-pager select{width:auto;min-width:0;height:34px;padding:0 7px;border-radius:7px;border:1px solid #bed3cf;background:#fff;color:#20635c;font-size:13px}
.mini-pager button{width:30px;font-size:20px}.mini-pager span{margin-left:2px}
</style>
