<script setup lang="ts">
import { ref, onMounted, onBeforeUnmount } from 'vue'
defineEmits(['close'])
const modal=ref<HTMLDialogElement>()
onMounted(()=>modal.value?.showModal())
onBeforeUnmount(()=>modal.value?.close())
</script>
<template>
  <dialog ref="modal" class="record-modal" aria-label="查看详情" @cancel.prevent="$emit('close')" @click.self="$emit('close')">
    <div><slot /></div>
  </dialog>
</template>
