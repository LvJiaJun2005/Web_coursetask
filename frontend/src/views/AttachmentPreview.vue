<script setup lang="ts">
import {ref, onBeforeUnmount} from 'vue'
import {faultReports, repairs, errorMessage} from '../api'
const props=defineProps<{file:{id:number;fileName:string};reportId?:number;roundId?:number; thumbnail?:boolean}>()
const dialog=ref<HTMLDialogElement>()
const url=ref('')
const error=ref('')
const zoom=ref(false)
let generation=0
function reset(){
  generation++
  if(url.value)URL.revokeObjectURL(url.value)
  url.value=''
  error.value=''
  zoom.value=false
}
async function open(){
  reset()
  dialog.value?.showModal()
  const request=generation
  try{
    const blob=props.reportId
      ? await faultReports.downloadAttachment(props.reportId,props.file.id)
      : await repairs.downloadAttachment(props.roundId!,props.file.id)
    if(request!==generation)return
    url.value=URL.createObjectURL(blob)
  }catch(e){if(request===generation)error.value=errorMessage(e)}
}
import {onMounted} from 'vue'
const thumb=ref('')
onMounted(async()=>{
 if(!props.thumbnail||!props.roundId)return
 const key=generation
 try{
 const blob=await repairs.downloadAttachment(props.roundId,props.file.id)
 if(key===generation&&['image/jpeg','image/png'].includes(blob.type))thumb.value=URL.createObjectURL(blob)
 }catch{ /* Original preview remains available. */ }
})
onBeforeUnmount(()=>{reset();if(thumb.value)URL.revokeObjectURL(thumb.value)})
</script>
<template>
  <button type="button" class="secondary" @click="open"><img v-if="thumb" :src="thumb" alt="" style="display:block;width:150px;height:100px;object-fit:cover;margin-bottom:8px">在线预览</button>
  <Teleport to="body">
    <dialog ref="dialog" class="attachment-preview" aria-label="附件预览" @close="reset" @click.self="dialog?.close()">
      <div class="preview-header">
        <strong>{{file.fileName}}</strong>
        <button v-if="url&&!error" type="button" class="secondary" @click="zoom=!zoom">{{zoom?'适应窗口':'原始大小'}}</button>
        <a v-if="url" :href="url" :download="file.fileName">下载</a>
        <button type="button" class="secondary" @click="dialog?.close()">关闭预览</button>
      </div>
      <div class="preview-body">
        <p v-if="error" role="alert">{{error}}</p>
        <img v-else-if="url" :src="url" :alt="file.fileName" :class="{original:zoom}" @error="error='图片无法显示，请下载原文件查看。'">
        <p v-else role="status">正在加载图片…</p>
      </div>
    </dialog>
  </Teleport>
</template>
<style scoped>
.attachment-preview{width:min(1080px,86vw);border:0;border-radius:16px;padding:0;color:#163a42}
.attachment-preview::backdrop{background:#0d2738a8}
.preview-header{display:flex;align-items:center;gap:10px;padding:14px 20px}
.preview-header strong{margin-right:auto;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.preview-header a,.preview-header button{flex:none}
.preview-header a{padding:9px 18px;background:#306b65;color:white;text-decoration:none;border-radius:7px}
.preview-body{display:flex;overflow:auto;height:70vh;background:#edf3f3}
.preview-body>*{margin:auto}
.preview-body img{max-width:100%;max-height:100%;object-fit:contain;flex:none}
.preview-body img.original{max-width:none;max-height:none}
</style>
