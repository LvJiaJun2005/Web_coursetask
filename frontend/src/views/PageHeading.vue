<script setup lang="ts">
import {useRouter} from 'vue-router'
import {useAuth} from '../auth'
import {canOpen,homes} from '../router'
const router=useRouter()
const auth=useAuth()
function goBack(){
  const role=auth.session.roleCode
  if(!role)return
  const back=window.history.state?.back
  if(typeof back==='string' && /^\/(?!\/)/.test(back)){
    const previous=router.resolve(back)
    if(previous.meta.role===role && canOpen(previous.path)){
      router.back()
      return
    }
  }
  void router.replace(homes[role])
}
</script>
<template>
  <div class="page-heading-row">
    <button class="page-back" type="button" @click="goBack">
      <svg width="18" height="18" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" aria-hidden="true"><path d="M9 4l-6 6 6 6M3 10h14"/></svg>
      返回
    </button>
    <h1><slot/></h1>
  </div>
</template>
<style scoped>
.page-heading-row{display:flex;align-items:center;gap:18px;margin:8px 0 12px;color:var(--ink)}
.page-heading-row h1{margin:0;line-height:1.35}
.page-heading-row .page-back{display:inline-flex;align-items:center;gap:7px;font:inherit;font-weight:700;font-size:16px;color:inherit;background:#f1f7f6;border:1px solid #ccdfdc;border-radius:8px;padding:8px 13px;white-space:nowrap;line-height:1.25}
.page-heading-row .page-back:hover{color:var(--jade);background:#e4f3ef}
</style>
