<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import {useRoute} from 'vue-router'
const number=String(useRoute().query.number??'')
import RecordSearch from "./RecordSearch.vue"
import DetailDialog from "./DetailDialog.vue"
import { ref,onMounted } from 'vue'
import {personalHistory,errorMessage} from '../api'
import {useAuth} from '../auth'
const repair=useAuth().session.roleCode==='TECHNICIAN'
const records=ref<Awaited<ReturnType<typeof personalHistory>>['data']>([])
const selected=ref<(typeof records.value)[number]|null>(null)
const error=ref('')
const outcomes:Record<string,string>={IN_PROGRESS:'维修中',SUBMITTED:'已提交',REWORK_REQUIRED:'需返修',ACCEPTED:'已验收',ACCEPT:'通过',REJECT:'退回',CANCELLED:'已取消'}
onMounted(async()=>{try{records.value=(await personalHistory(repair?'repair':'acceptance')).data;selected.value=records.value.find(x=>x.number===number)??null}catch(e){error.value=errorMessage(e)}})
</script>
<template>
  <section class="panel">
    <PageHeading>{{repair?'维修历史':'验收历史'}}</PageHeading>
    <p v-if="error" class="error">{{error}}</p>
    <RecordSearch><table><thead><tr><th>时间</th><th>工单编号</th><th>校区</th><th>设施</th><th>{{repair?'维修轮次':'验收意见'}}</th><th>结果</th><th>操作</th></tr></thead>
      <tbody><tr v-for="row in records" :key="row.id"><td>{{new Date(row.happened).toLocaleString()}}</td><td>{{row.number}}</td><td>{{row.region}}</td><td>{{row.facility}}</td><td>{{row.note}}</td><td><span class="tag" :data-state="row.outcome">{{outcomes[row.outcome]||'已记录'}}</span></td><td><button class="secondary" @click="selected=row">查看详情</button></td></tr></tbody></table></RecordSearch>
    <p v-if="!records.length&&!error">暂无历史记录</p>
    <DetailDialog v-if="selected" @close="selected=null"><section class="editor">
      <div class="section-head"><h2>{{selected.number}}</h2><button class="secondary" @click="selected=null">关闭</button></div>
      <p>{{selected.region}} · {{selected.facility}}（{{selected.facilityNo}}）</p>
      <p>{{selected.description}}</p><span class="tag" :data-state="selected.outcome">{{outcomes[selected.outcome]||'已记录'}}</span>
      <p>{{repair?'开始维修':'验收时间'}} {{new Date(selected.happened).toLocaleString()}}</p>
      <p>{{repair?'维修轮次':'验收意见'}} {{selected.note}}</p>
      <p v-if="selected.submittedAt">提交时间 {{new Date(selected.submittedAt).toLocaleString()}}</p>
      <p v-if="selected.rejectionReason">退回原因 {{selected.rejectionReason}}</p>
    </section></DetailDialog>
  </section>
</template>
