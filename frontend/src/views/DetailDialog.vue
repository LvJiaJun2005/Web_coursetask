<script setup lang="ts">
import { ref, onActivated, onDeactivated, onMounted, onBeforeUnmount } from 'vue'
defineEmits(['close'])
const modal=ref<HTMLDialogElement>()
function open(){if(modal.value?.isConnected&&!modal.value.open)modal.value.showModal()}
onMounted(open)
onActivated(open)
onDeactivated(()=>modal.value?.close())
onBeforeUnmount(()=>modal.value?.close())
</script>
<template>
  <dialog ref="modal" class="record-modal" aria-label="查看详情" @cancel.prevent="$emit('close')" @click.self="$emit('close')">
    <div><slot /></div>
  </dialog>
</template>
