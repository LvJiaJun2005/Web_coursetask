<script setup lang="ts">
defineProps<{value:number}>()
</script>
<template>
  <span v-if="value>0" class="nav-count" :title="value+' 条'" :aria-label="value+' 条'">{{value>99?'99+':value}}</span>
</template>
<style scoped>
.nav-count{
  box-sizing:border-box;display:inline-grid;place-items:center;flex:0 0 26px;
  width:26px;height:26px;min-width:26px;padding:0;border:0;border-radius:50%;
  background:#ffe2dc;color:#982f20;font:700 12px/1 Arial,sans-serif;
  font-variant-numeric:tabular-nums;letter-spacing:0;white-space:nowrap;
}
</style>
