import {computed,ref,watch, type Ref} from 'vue'
import {useAuth} from './auth'

// Only non-secret text in memory. Never restore text into a different workflow or user.
const notes=ref<Record<string,string>>({})
const recent=new Map<string,string[]>()
export function clearDrafts(){notes.value={};recent.clear()}
export function useFilters(view:string,fields:Ref<string>[],linked=false){
 const auth=useAuth()
 const key=[auth.session.userId,auth.session.roleCode,view].join(':')
 const values=linked?undefined:recent.get(key)
 if(values)fields.forEach((f,i)=>{f.value=values[i]??''})
 return ()=>{
  if(!linked&&auth.authenticated)recent.set(key,fields.map(f=>f.value))
 }
}
window.addEventListener('beforeunload',event=>{
 if(Object.keys(notes.value).length){
   event.preventDefault()
   event.returnValue=true
 }
})
export function useDraft(kind:string,id:()=>string|number|null|undefined=()=>0,initial=''){
 const auth=useAuth()
 const key=computed(()=>[auth.session.userId,auth.session.roleCode,kind,id()].join(':'))
 return computed({
  get:()=>notes.value[key.value]??initial,
  set:(v:string)=>{
    if(!auth.authenticated||v===initial||!v.trim())delete notes.value[key.value]
    else notes.value[key.value]=v
  }
 })
}
export function bindDraft(field:Ref<string>,kind:string,id?:()=>string|number|null|undefined){
 const draft=useDraft(kind,id)
 field.value=draft.value
 watch(field,v=>{draft.value=v},{flush:'sync'})
}
