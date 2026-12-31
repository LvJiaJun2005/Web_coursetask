<script setup lang="ts">
import {onActivated,onDeactivated,onBeforeUnmount,provide,shallowReactive,watch,nextTick} from 'vue'
import {routeLocationKey,useRouter,type RouteLocationNormalizedLoaded} from 'vue-router'
const props=defineProps<{route:RouteLocationNormalizedLoaded}>()
const router=useRouter()
// Hidden lists must not react to another entry's query parameters or permissions.
const localRoute=shallowReactive({...props.route})
provide(routeLocationKey,localRoute)
watch(()=>props.route,r=>Object.assign(localRoute,r))
let active=true
let position:{x:number;y:number;panels:[HTMLElement,number,number][]}|undefined
const stop=router.beforeResolve(()=>{
  if(!active)return
  const panels:[HTMLElement,number,number][]=[]
  document.querySelectorAll<HTMLElement>('main.main, main.main *').forEach(el=>{
    if(el.scrollTop||el.scrollLeft)panels.push([el,el.scrollLeft,el.scrollTop])
  })
  position={x:window.scrollX,y:window.scrollY,panels}
})
onDeactivated(()=>{active=false})
onBeforeUnmount(stop)
onActivated(async()=>{
  active=true
  await nextTick()
  if(!active)return
  for(const [el,x,y] of position?.panels??[]){
    if(el.isConnected)el.scrollTo({left:x,top:y,behavior:'instant'})
  }
  window.scrollTo({left:position?.x??0,top:position?.y??0,behavior:'instant'})
  position=undefined
})
</script>
<template><slot/></template>
