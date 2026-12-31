<script setup lang="ts">
import {computed,ref,inject,type Ref} from 'vue'
import {useRouter} from 'vue-router'
import {homes,canOpen} from '../router'
import {useAuth} from '../auth'
import {roleNames} from '../api'
import {lessons,tour,type Lesson} from '../guide'
import PageHeading from './PageHeading.vue'
const auth=useAuth(),router=useRouter(),core=inject<Ref<boolean>>('core')!
const role=computed(()=>auth.session.roleCode!)
const all=computed(()=>role.value?lessons(homes[role.value],core.value).filter(x=>canOpen(x.path)):[])
const query=ref(''),group=ref('全部'),choice=ref(''),frame=ref(0)
const groups=computed(()=>['全部',...new Set(all.value.map(x=>x.group))])
const results=computed(()=>all.value.filter(x=>(group.value==='全部'||group.value===x.group)&&[x.title,...x.steps.flatMap(s=>s.slice(1))].join(' ').includes(query.value.trim())))
const current=computed(()=>results.value.find(x=>x.title===choice.value)??results.value[0])
const step=computed(()=>current.value?.steps[frame.value]??current.value?.steps[0])
function pick(title=''){choice.value=title;frame.value=0}
async function begin(x:Lesson){
 const failed=await router.push(x.path)
 if(!failed&&router.currentRoute.value.path===x.path)tour.value=x
}
</script>
<template>
<section class="panel handbook">
 <span class="eyebrow">{{core?'核心管理员':roleNames[role]}} · 操作帮助</span>
 <PageHeading>使用指南</PageHeading>
 <div class="guide-tools">
  <button v-for="g in groups" :key="g" :aria-pressed="group===g" @click="group=g;pick()">{{g}}</button>
  <input type="search" v-model="query" @input="pick()" aria-label="搜索使用指南" placeholder="搜索操作或关键词">
 </div>
 <div class="reading" v-if="current && step">
  <aside><strong>操作主题 · {{results.length}}</strong>
   <button v-for="x in results" :key="x.title" :aria-pressed="current===x" @click="pick(x.title)">{{x.title}} <span>›</span></button>
  </aside>
  <article>
   <div class="lesson-head"><div><small>{{current.group}}　/　{{current.steps.length}} 步</small><h2>{{current.title}}</h2></div>
    <button @click="begin(current)">跟着操作 &nbsp; →</button></div>
   <div class="illustration">
    <div class="capture" v-if="current.title==='上报一处故障'"><small>报修表单 · 示例</small>
     <img :src="'/guide/report-'+(frame+1)+'.png'" :alt="step[1]+'操作示例'">
    </div>
    <svg v-else viewBox="0 0 320 182" role="img" :aria-label="step[1]+' 操作示意图'">
     <rect x="10" y="5" width="300" height="172" rx="12" fill="white" stroke="#c1d8d5"/>
     <path d="M10 35H310" stroke="#dfebea"/>
     <circle v-for="n in 3" :key="n" :cx="18+n*10" cy="20" r="3" fill="#99b8b5"/>
     <text x="292" y="24" text-anchor="end" font-size="11" fill="#537273">操作示意</text>
     <g v-if="current.path.endsWith('/gis')">
      <path d="M25 49H295V162H25Z" fill="#d8eddd"/>
      <path d="M25 148L295 60M120 49L164 162M227 49L291 162" stroke="#fff" stroke-width="10"/>
      <path d="M210 134L221 123L232 134L221 145Z" fill="#ffe31a" stroke="#674b05"/>
      <circle cx="104" cy="85" r="7" fill="#2563eb"/>
      <path d="M174 113C130 69 218 69 174 113Z" fill="#20756c"/>
     </g>
     <g v-else>
      <g v-for="(item,n) in current.steps.slice(Math.max(0,frame-1),Math.max(0,frame-1)+3)" :key="item[1]" :transform="'translate(0 '+(n*41)+')'">
       <rect x="28" y="46" width="264" height="34" rx="6" :fill="step===item?'#e4f6ee':'#f2f6f8'" :stroke="step===item?'#278471':'#edf2f4'"/>
       <circle cx="49" cy="63" r="11" :fill="step===item?'#227363':'#d0dfe3'"/>
       <text x="49" y="67" font-size="12" text-anchor="middle" :fill="step===item?'white':'#395264'">{{current.steps.indexOf(item)+1}}</text>
       <text x="72" y="68" font-size="13" :font-weight="step===item?'bold':'normal'" fill="#175b51">{{item[1]}}</text>
       <path v-if="step===item" transform="translate(252 60)" d="M0 0L6 26L12 19L20 30L25 26L17 15L27 13Z" fill="#1e4448" stroke="white" stroke-width="2"/>
      </g>
     </g>
    </svg>
    <div><small>第 {{frame+1}} 步 / 共 {{current.steps.length}} 步</small><h3>{{step[1]}}</h3><p>{{step[2]}}</p>
     <div class="pager"><button class="secondary" :disabled="!frame" @click="frame--">上一步</button><button class="secondary" @click="frame=(frame+1)%current.steps.length">{{frame===current.steps.length-1?'从头看':'下一步'}}</button></div>
    </div>
   </div>
   <button class="chapter" v-for="(s,i) in current.steps" :key="s[1]" :aria-pressed="i===frame" @click="frame=i"><b>{{i+1}}</b><strong>{{s[1]}}</strong><span>{{s[2]}}</span></button>
  </article>
 </div>
 <p v-else>没有匹配的操作。<button class="secondary" @click="group='全部';query='';pick()">查看全部指南</button></p>
</section>
</template>
<style scoped>
.guide-tools,.lesson-head,.pager{display:flex;align-items:center;gap:12px}
.guide-tools{margin:24px 0;padding-bottom:18px;border-bottom:1px solid #dee9ea}
.guide-tools input{margin-left:auto;max-width:290px}
.handbook button{margin:0;width:auto;white-space:nowrap}
.guide-tools button,aside button,.chapter{border:0;background:transparent;color:#284554}
.guide-tools button[aria-pressed=true],aside button[aria-pressed=true],.chapter[aria-pressed=true]{background:#e5f3ee;color:#166357;font-weight:650}
.reading{display:grid;grid-template-columns:clamp(235px,22%,320px) minmax(0,1fr);gap:30px}
.reading aside{background:#f6f9fa;border-radius:15px;padding:14px;align-self:start}
aside strong{display:block;color:#59727e;margin:8px 10px 15px;font-size:14px}
.reading aside button{width:100%;display:flex;align-items:center;justify-content:space-between;white-space:normal;text-align:left;line-height:1.6;padding:12px}
.reading button:hover:not(:disabled){filter:brightness(.95)}
.lesson-head{justify-content:space-between}
h2,h3{margin:7px 0}
small{color:#24695e;font-weight:650}
.illustration{display:grid;grid-template-columns:43% 1fr;gap:24px;align-items:center;background:linear-gradient(115deg,#dcefea,#f2f7fa);border-radius:17px;padding:26px;margin-top:18px}
svg{width:100%;filter:drop-shadow(0 6px 8px #153a4020)}
p{line-height:1.75;margin:10px 0 16px}
.reading .chapter{width:100%;white-space:normal;display:grid;grid-template-columns:28px 155px 1fr;align-items:center;text-align:left;gap:14px;padding:14px;line-height:1.65}
.chapter span{font-size:14px;font-weight:400}
.chapter b{background:#fff;border:1px solid #ccdfdc;border-radius:50%;text-align:center}

.handbook .reading aside button[aria-pressed=false],.handbook .reading .chapter[aria-pressed=false]{background:transparent;color:#284554;border:0}
.handbook .reading aside button[aria-pressed=false]:hover,.handbook .reading .chapter[aria-pressed=false]:hover{background:#edf5f4}
.handbook .reading aside button{margin:3px 0}
.capture{padding:16px;background:white;border-radius:13px;box-shadow:0 6px 22px #18434c16;min-width:0}
.capture small{display:block;margin-bottom:12px}
.capture img{width:100%;height:auto;display:block}
.reading aside{max-height:75vh;overflow:auto;position:sticky;top:22px;scrollbar-gutter:stable}
.reading .chapter{align-items:start;line-height:1.65}
.illustration{margin-bottom:20px}
</style>
