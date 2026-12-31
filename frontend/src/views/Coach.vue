<script setup lang="ts">
import {ref,watch,onUnmounted,nextTick,computed} from 'vue'
import {useRoute,useRouter} from 'vue-router'
import {tour} from '../guide'
import {homes} from '../router'
import {useAuth} from '../auth'
const route=useRoute(),router=useRouter(),auth=useAuth()
const index=ref(0),panel=ref<HTMLElement>(),host=ref<Element>(document.body)
const step=computed(()=>tour.value?.steps[index.value])
const unavailable=ref(false),multi=ref(false),placed=ref(false),blocked=ref(false)
let targets:HTMLElement[]=[],timer=0,revision=0,frame=0,dirty:HTMLElement|null=null
let unguard:(()=>void)|undefined
function clear(){
 revision++
 dirty=null
 targets.forEach(el=>el.classList.remove('guide-focus'))
 targets=[]
 placed.value=blocked.value=false
}
function stop(){tour.value=undefined}
function move(n:number){
 if(!tour.value)return
 if(n>=tour.value.steps.length){stop();return}
 if(n<index.value&&tour.value.steps[n]?.[0]==='@查看详情'){
  const dialog=document.querySelector('dialog[open]')
  dialog?.dispatchEvent(new Event('cancel',{cancelable:true}))
 }
 clear()
 index.value=Math.max(0,n)
 nextTick(locate)
}
function find(root:Element,key:string){
 const found:HTMLElement[]=[]
 for(const token of key.split(',')){
  const text=token.startsWith('@')
  const nodes=text?[...root.querySelectorAll<HTMLElement>('button,a'),...root.querySelectorAll<HTMLElement>('h2,h3,h4')]:root.querySelectorAll<HTMLElement>(token)
  for(const node of nodes){
   if(node.closest('.coach,dialog:not([open])')||!node.getClientRects().length)continue
   if(text&&!node.textContent?.trim().startsWith(token.slice(1)))continue
   if(!found.includes(node))found.push(node)
   if(text&&!node.closest('tbody,.assignment-card'))break
  }
 }
 return found
}
function locate(){
 if(!tour.value||!step.value)return
 const dialogs=document.querySelectorAll('dialog[open]')
 const dialog=dialogs.item(dialogs.length-1)
 const dest=dialog||document.body
 if(host.value!==dest){
  host.value=dest
  nextTick(locate)
  return
 }
 const root=dialog||document.querySelector('main')||document.body
 const next=find(root,step.value[0])
 if(next.length!==targets.length||next.some((el,i)=>el!==targets[i])){
  targets.forEach(el=>el.classList.remove('guide-focus'))
  targets=next
  targets.forEach(el=>el.classList.add('guide-focus'))
  const el=targets[0]
  if(el){
   const rect=el.getBoundingClientRect()
   if(dialog||rect.top<110||rect.bottom>innerHeight-60||rect.left<0||rect.right>innerWidth)
    el.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'})
  }
 }
 multi.value=targets.some(el=>el.matches('.area-grid,.map-layer-controls,.area-options,.safety-item,.acceptance-check,.region-choice,fieldset:has(input[type=checkbox]),[data-guide-field=requirementLevels],.filters select'))
 unavailable.value=targets.length>0&&targets.every(el=>el.matches(':disabled'))
 placed.value=targets.length>0
 const box=panel.value
 if(!box?.isConnected)return
 // A manual popover joins the browser top layer. Its DOM parent must remain inside the active modal for keyboard access.
 if(box.showPopover && !box.matches(':popover-open'))box.showPopover()
 const w=box.offsetWidth,h=box.offsetHeight,pad=20
 const width=document.documentElement.clientWidth,height=innerHeight
 const r=targets.find(el=>el.contains(document.activeElement))?.getBoundingClientRect()??targets[0]?.getBoundingClientRect()
 let x=(width-w)/2,y=(height-h)/2
 if(r){
  const cx=(r.left+r.right-w)/2,cy=(r.top+r.bottom-h)/2
  if(r.right+2*pad+w<=width){x=r.right+pad;y=cy}
  else if(r.left>=w+2*pad){x=r.left-w-pad;y=cy}
  else if(r.bottom+h+2*pad<=height){x=cx;y=r.bottom+pad}
  else if(r.top>=h+2*pad){x=cx;y=r.top-h-pad}
  else {x=width-w-pad;y=r.top>height/2?pad:height-h-pad}
 }
 box.style.left=Math.round(Math.max(pad,Math.min(x,width-w-pad)))+'px'
 box.style.top=Math.round(Math.max(pad,Math.min(y,height-h-pad)))+'px'
}
function schedule(){
 if(!frame)frame=requestAnimationFrame(()=>{frame=0;locate()})
}
function advance(){
 const token=revision
 setTimeout(()=>{if(token===revision&&tour.value)move(index.value+1)},0)
}
function deny(e:Event){e.preventDefault();e.stopImmediatePropagation();blocked.value=true}
function allowed(el:Element){
 return targets.some(t=>t.contains(el)||el===t.closest('label'))
}
function gate(e:Event){
 if(!tour.value)return
 const el=e.target
 if(e instanceof KeyboardEvent&&e.key==='Escape'){
  e.preventDefault();e.stopImmediatePropagation();stop();return
 }
 if(!(el instanceof Element))return
 if(panel.value?.contains(el))return
 if(e instanceof KeyboardEvent&&e.key==='Enter'&&el.matches('input:not([type=submit],[type=button])')){
  e.preventDefault()
  if(dirty===el)dirty.blur()
  return
 }
 if(e.type==='submit'){
  if(e instanceof SubmitEvent&&e.submitter&&allowed(e.submitter))return
  deny(e);return
 }
 if(e.type==='focusout'){
  if(el===dirty&&el.matches('input:valid,textarea:valid')&&!(e instanceof FocusEvent&&e.relatedTarget instanceof Element&&panel.value?.contains(e.relatedTarget))){
   dirty=null;advance()
  }
  return
 }
 if(e instanceof KeyboardEvent&&e.key==='Tab'){
  if(dirty===el){e.preventDefault();dirty?.blur()}
  return
 }
 if(!allowed(el)){
  if(e.type==='focusin'){
   panel.value?.querySelector<HTMLButtonElement>('.forward')?.focus({preventScroll:true})
   return
  }
  if(e.type==='input'||e.type==='change')return
  deny(e)
  if(e.type==='pointerdown'&&dirty)dirty.blur()
  return
 }
 blocked.value=false
 const group=targets.find(t=>t.contains(el))
 if(multi.value)return
 if(e.type==='click'&&group?.matches('.asset-actions summary')&&group.closest('details')?.open)return
 if(e.type==='click'&&group?.matches('.gis-map')&&step.value?.[1]==='点故障所在位置'&&!el.closest('.leaflet-control')){advance();return}
 if(e.type==='input'&&el instanceof HTMLElement&&el.matches('textarea,input:not([type=checkbox],[type=radio],[type=file])')){
  if(!group?.matches('.filters,.result-fields,.editor-grid,form,.safety-item,.acceptance-check'))dirty=el
  return
 }
 if(e.type==='change'&&el.matches('select,input[type=radio],input[type=file],input[type=checkbox]')){
  if(group?.matches('.filters,.area-grid,.map-layer-controls,.result-fields,.editor-grid,form,.area-options,.application,.safety-item,.acceptance-check'))return
  advance()
 }
 if(e.type==='click'){
  if(el.closest('.quick-terms'))return
  if(index.value===tour.value.steps.length-1&&el.closest('a[href],.nearby-list button')){stop();return}
  if(el.closest('label,input,select,textarea,option')&&!el.closest('button'))return
  if(el.closest('button,a,summary')||group?.matches('h1,h2,h3,h4'))advance()
 }
}
const events=['click','auxclick','dblclick','pointerdown','mousedown','touchstart','keydown','focusin','focusout','input','change','submit','contextmenu','drop']
function cleanup(){
 clear()
 window.clearInterval(timer)
 cancelAnimationFrame(frame);frame=0
 events.forEach(k=>window.removeEventListener(k,gate,true))
 window.removeEventListener('resize',schedule)
 window.removeEventListener('scroll',schedule,true)
 unguard?.();unguard=undefined
 host.value=document.body
}
watch(tour,t=>{
 cleanup()
 if(!t)return
 index.value=0
 events.forEach(k=>window.addEventListener(k,gate,{capture:true,passive:false}))
 window.addEventListener('resize',schedule)
 window.addEventListener('scroll',schedule,true)
 unguard=router.beforeEach(to=>{
  if(!tour.value||to.path===route.path||to.meta.public||!auth.authenticated)return true
  blocked.value=true
  return false
 })
 timer=window.setInterval(locate,200)
 nextTick(locate)
},{flush:'sync'})
watch([()=>auth.session.userId,()=>auth.session.roleCode],stop,{flush:'sync'})
onUnmounted(()=>{stop();cleanup()})
function back(){
 stop()
 if(auth.session.roleCode)router.push(homes[auth.session.roleCode]+'/guide')
}
</script>
<template>
<Teleport :to="host">
 <section v-if="tour&&step" class="coach" popover="manual" ref="panel" aria-label="操作引导" role="region">
  <div class="coach-line"><span>{{tour.title}}</span><button type="button" class="coach-exit" aria-keyshortcuts="Escape" @click="stop">退出 <kbd>Esc</kbd></button></div>
  <progress :value="index+1" :max="tour.steps.length"/>
  <div aria-live="polite"><strong>{{index+1}} / {{tour.steps.length}}　{{step[1]}}</strong>
  <p>{{step[2]}}</p></div>
  <small v-if="!placed">当前未找到此项，请检查记录状态或权限。</small>
  <small v-else-if="blocked">请操作高亮区域。</small>
  <small v-else-if="unavailable">此项暂时不可用。请返回检查必填项和任务状态，或点下一步浏览。</small>
  <div class="coach-line"><button @click="back">指南目录</button><button v-if="index" @click="move(index-1)">上一步</button><button class="forward" @click="index+1===tour.steps.length?stop():move(index+1)">{{index+1===tour.steps.length?'结束引导':'下一步 →'}}</button></div>
 </section>
</Teleport>
</template>
<style>
body .guide-focus{outline:3px solid #008b75!important;outline-offset:5px!important;box-shadow:0 0 0 9px #44d7aa42!important;scroll-margin:60px}
body .coach{position:fixed!important;inset:auto;margin:0!important;transform:none!important;max-width:calc(100vw - 40px);z-index:100000;width:346px;box-sizing:border-box;background:white;color:#183440;border:1px solid #b6d7ce;border-top:4px solid #287568;border-radius:16px;box-shadow:0 14px 52px #11374035;padding:17px 20px;line-height:1.55;text-align:left;font-size:15px;max-height:calc(100vh - 40px);overflow:auto}
.coach progress{width:100%;height:7px;accent-color:#277668;margin:10px 0 16px;display:block}
.coach p{margin:8px 0 14px;font-weight:400}
.coach small{display:block;margin-bottom:12px;color:#89521e}
.coach-line{display:flex;justify-content:space-between;align-items:center;gap:10px;font-size:14px;color:#486775}
body .coach-line button{font-size:14px;white-space:nowrap;margin:0;width:auto;background:none;border:0;padding:5px 2px;color:#28695e;min-height:0}
body .coach-line button:hover{text-decoration:underline}
body .coach-line .forward{background:#28695e;color:white;padding:9px 13px;border-radius:8px}
.coach:popover-open{display:block}
.coach::backdrop{pointer-events:none;background:none}
body .coach small{color:#526e76;font-size:13px}
body .coach .coach-line button{cursor:pointer}
body .coach .coach-line button:not(.forward){padding:6px 9px!important;color:#245e57!important;background:#edf6f3!important;border:1px solid #c8ded9!important;border-radius:7px}
body .coach .coach-line .forward{padding:9px 13px!important;background:#28695e!important;color:white!important}
body .coach .coach-line:first-child button{background:white!important;border-color:transparent!important}
body .guide-focus:is(h1,h2,h3,h4){cursor:pointer}
body .coach-exit{display:inline-flex;align-items:center;gap:6px}
body .coach-exit kbd{font:500 12px/18px system-ui;color:#496760;border:1px solid #c6d9d4;border-radius:4px;padding:0 5px;background:#f4f8f7}
</style>
