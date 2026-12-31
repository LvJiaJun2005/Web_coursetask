<script setup lang="ts">
import {captions} from '../permissions'
import PageHeading from "./PageHeading.vue"
import {ref,onMounted} from 'vue'
import {useRoute} from 'vue-router'
import {request,errorMessage,roleNames,type Role} from '../api'
import Pager from './Pager.vue'
import DetailDialog from './DetailDialog.vue'
type Row={id:number,actor_user_id:number,actor_name:string,actor_account:string,actor_role:Role,username:string,display_name:string,action_code:string,resource_type:string,resource_id:string,outcome:string,happened:string,info:string,related:string,order_no:string,previous_order:string}
type Result={rows:Row[],total:number,actions:string[],objects:string[],groups:string[]}
const data=ref<Result>(),selected=ref<Row>(),page=ref(1),size=ref(15),busy=ref(false),msg=ref('')
const empty={group:'',object:'',role:'',result:'',action:''}
const f=ref<Record<string,string>>({...empty,action:String(useRoute().query.action||''),target:String(useRoute().query.target||''),object:String(useRoute().query.object||''),who:String(useRoute().query.who||'')})
function range(days:number){
 const day=(ago:number)=>new Intl.DateTimeFormat('sv-SE',{timeZone:'Asia/Shanghai'}).format(Date.now()-ago*86400000)
 f.value.end=day(days===-1?1:0)
 f.value.start=day(days===-1?1:days-1)
 void load(1)
}
const dict:Record<string,string>={
AUTH_LOGIN:'登录',AUTH_LOGOUT:'退出登录',BOOTSTRAP_ADMIN_CREATED:'初始化核心管理员',REGISTER:'注册账号',RENAME:'修改登录账号',INVITE_ROTATE:'生成推荐码',INVITE_PAUSE:'暂停注册',INVITE_RESUME:'恢复注册',ROLE_APPLY:'提交角色申请',ROLE_DECIDE:'处理角色申请',ROLE_REQUEST:'角色申请',REGISTRATION:'注册设置',AUTHENTICATION:'身份认证',USER:'用户',SECURITY_BIND:'绑定动态验证',SECURITY_RECOVER:'恢复动态验证',SECURITY_PASSWORD:'重置密码',SECURITY_FACTOR:'重置动态验证',USER_PROFILE_UPDATE:'更新个人资料',USER_ROLE_CHANGE:'变更角色',USER_STATUS_CHANGE:'变更账号状态',USER_UPDATE_MANAGED:'更新用户信息',USER_UPDATE_SELF:'修改个人信息',WORK_ORDER_ASSIGNMENT_CREATE:'派发工单',WORK_ORDER_ASSIGNMENT_ACCEPT:'确认接单',WORK_ORDER_ASSIGNMENT_REVOKE:'撤销派单',WORK_ORDER_ASSIGNMENT_DECLINE:'拒绝接单',WORK_ORDER_ASSIGNMENT_EXPIRE:'派单超时',WORK_ORDER_ACCEPTANCE_ASSIGNEE_CHANGE:'改派验收员',WORK_ORDER_ACCEPTANCE_DECISION:'提交验收结果',WORK_ORDER_REPORT_LINK:'关联故障报告',FAULT_REPORT_LINK_WORK_ORDER:'关联工单',PREDICTION_RUN_FACILITY_RISK:'运行设施风险预测',PREDICTION_RUN_REGION_FORECAST:'运行区域预测',WORK_ORDER:'工单',FAULT_REPORT:'故障报告',TECHNICIAN_QUALIFICATION:'维修资质',FAULT_CATEGORY:'故障分类',FACILITY_CATEGORY:'设施分类',REGION_GRANT:'区域授权',PREDICTION_RUN:'预测批次',FACILITY_LOCATION:'定位设施',SUCCESS:'成功',FAILURE:'失败',DENIED:'拒绝',
FACILITY:'设施',REGION:'区域',CATEGORY:'分类',CREATE:'新增',LOCATION:'位置',UPDATE:'修改',IMPORT:'导入',VALIDATE:'校验',COMMIT:'提交',REPLACE:'更换',REPLACEMENT:'更换',STATUS:'状态',RENAME_ACTION:'改名',BOUNDARY:'边界',REVOKE:'撤销',REVIEW:'审核',SUPPLEMENT:'补充',VERSION:'版本',PUBLISH:'发布',ATTACHMENT:'附件',UPLOAD:'上传',DOWNLOAD:'下载',QUALIFICATION:'资质',SET:'组合',CATALOG:'目录',SUBMIT:'提交',DISABLE:'停用',APPROVE:'通过',REJECT:'驳回',ACCEPTANCE:'验收',ASSIGNMENT:'派单',REPAIR:'维修',RECORD:'记录',ADD:'添加',SAFETY:'安全',ASSESS:'评估',START:'开始',TERMINATION:'特殊终止',REQUEST:'申请',PRIORITY:'优先级',CHANGE:'调整',LINK:'关联',CORRECT:'纠正',FAULT:'故障',ALERT:'预警',ALERTS:'预警',SECURITY:'安全验证',REGION_RENAME:'区域更名',
summary:'操作说明',workOrderNo:'工单号',reportNo:'报告号',runNo:'批次号',roundNo:'轮次',regionId:'区域编号',workOrderId:'工单内部编号',assignedToUserId:'维修员编号',reportId:'报告编号',acceptorUserId:'验收员编号',ruleVersionId:'规则版本',priority:'优先级',newStatus:'更新后状态',decision:'决定',reason:'原因',evidenceCount:'材料数',processedFacilities:'处理设施数',processedRegions:'处理区域数',attachmentId:'附件编号',assignmentId:'派单编号',byteSize:'字节数',assessmentNo:'评估编号',permissionCount:'权限数',reviewId:'审核编号',qualificationCode:'资质编码',versionNo:'版本号',totalFacilities:'设施总数',totalRegions:'区域总数',name:'名称',supplementId:'补充记录编号',granteeAdminUserId:'获授权管理员编号'}
Object.assign(dict,roleNames,{
 attemptedAccount:'尝试登录账号',attemptedId:'尝试登录用户编号',VERIFIED:'已核验',MEASURE:'处理措施',NOTE:'备注',CORRECTION:'更正记录',ALL:'全校',categoryId:'设施分类编号',previousAcceptor:'原验收人员',verifiedFacilityId:'核实设施编号',PENDING_FACILITY_VERIFICATION:'待核实设施',VERIFY_FACILITY:'核实设施',REJECTED:'已驳回',PROCESSING:'处理中',FAULT_ALERT_COMMENT:'补充预警说明',FAULT_ALERT_ESCALATE:'升级预警',FAULT_ALERT_START_PROCESSING:'开始处置预警',REPLACED:'已更换',INACTIVE:'已停用',CREDENTIAL:'证书',FORCE:'强制',FINISHED:'已完成',
 WRITE_REQUEST:'业务操作请求',USER_WRITE_FAILED:'人员操作失败',SECURITY_WRITE_FAILED:'安全验证操作失败',FACILITY_WRITE_FAILED:'设施区域操作失败',TECHNICIAN_WRITE_FAILED:'维修资质操作失败',FAULT_REPORT_WRITE_FAILED:'故障报告操作失败',PREDICTION_WRITE_FAILED:'预测预警操作失败',WORK_ORDER_WRITE_FAILED:'工单操作失败',
 WORK_ORDER_ASSIGNMENT:'维修派单',WORK_ORDER_REPAIR:'维修过程',WORK_ORDER_ACCEPTANCE:'验收与终止',WORK_ORDER_REPAIR_ATTACHMENT:'维修附件',WORK_ORDER_LINK_CORRECT:'更正关联工单',WORK_ORDER_REPAIR_RECORD_ADD:'新增维修记录',WORK_ORDER_REPAIR_SAFETY_ASSESS:'维修安全检查',WORK_ORDER_REPAIR_SUBMIT:'提交维修结果',WORK_ORDER_REPAIR_START:'开始维修',WORK_ORDER_PRIORITY_CHANGE:'调整工单优先级',WORK_ORDER_TERMINATION_REQUEST:'申请特殊终止',WORK_ORDER_TERMINATION_APPROVE:'批准特殊终止',WORK_ORDER_TERMINATION_REJECT:'驳回特殊终止',FAULT_ALERT:'故障预警',FAULT_ALERT_IGNORE:'忽略预警',FAULT_ALERT_CONFIRM:'确认预警',FAULT_ALERT_RESOLVE:'解除预警',FAULT_ALERT_FOLLOW_UP:'跟进预警',FAULT_CATEGORY_QUALIFICATION_SET_PUBLISH:'发布故障资质要求',TECHNICIAN_QUALIFICATION_CATALOG_CREATE:'新增资质项目',TECHNICIAN_QUALIFICATION_APPROVE:'通过资质审核',TECHNICIAN_QUALIFICATION_SUBMIT:'提交资质申请',TECHNICIAN_QUALIFICATION_RECORD:'资质记录',REGION_FAULT_CATEGORY:'区域故障分类',PREDICTION_RULE_VERSION:'预测规则版本',PREDICTION_RULE_VERSION_ACTIVATE:'启用预测规则',PREDICTION_RULE_VERSION_CREATE:'创建预测规则',REGION_BOUNDARY_CREATE:'发布区域边界',FACILITY_EDIT:'编辑设施',CATEGORY_EDIT:'编辑分类',FAULT_CATEGORY_VERSION_PUBLISH:'发布故障分类版本',CATEGORY_CREATE:'创建设施分类',FACILITY_STATUS:'变更设施状态',EDIT:'编辑',REQUIREMENTS:'要求',ACTIVATE:'启用',CANCEL:'取消',IGNORE:'忽略',CONFIRM:'确认',RESOLVE:'解决',
 id:'请求对象编号',userId:'目标用户编号',facilityId:'设施编号',httpStatus:'响应结果',previousAcceptorId:'原验收员编号',oldName:'原名称',targetAccount:'目标账号',targetName:'目标姓名',oldLocation:'原位置',oldRegion:'原区域编号',oldStatus:'原状态',permissions:'授予权限',previousVersionId:'原规则编号',newVersionId:'启用规则编号',clientIp:'来源 IP',browser:'浏览器标识',os:'操作系统',loginMethod:'登录验证',httpMethod:'请求方式',requestPath:'接口路径',requestId:'请求追踪号',scope:'授权范围',details:'操作内容',newAcceptorUserId:'新验收员编号',oldPriority:'原优先级',newPriority:'调整后优先级',linkId:'关联记录',sourceLinkId:'原关联记录',targetLinkId:'新关联记录',status:'状态',fromStatus:'操作前状态',toStatus:'操作后状态',actionId:'处置编号',runType:'预测类型',periodType:'统计周期',excludedFacilities:'排除设施数',isSimulation:'模拟运行',parentGrantId:'上级授权编号',qualificationType:'资质类型',qualificationId:'资质编号',globalCategoryVersionId:'分类版本编号',requirementCount:'要求数量',assignmentNo:'指派次序',previousAssignmentId:'上次指派编号',repairRoundId:'维修轮次编号',assignmentMode:'派单方式',responseDeadline:'接单截止时间',reworkDispatch:'返修派单',assessmentStatus:'安全评估',recordType:'记录类型',mediaType:'文件类型',evidenceType:'材料用途',evidenceDescription:'证据说明',
 orderStatus:'工单现状',orderPriority:'当前优先级',orderFacility:'工单设施',orderRegion:'工单区域',fault:'事件描述',description:'报告内容',location:'位置',reporter:'上报人',reviewReason:'审核依据',supplement:'补充内容',person:'涉及人员',area:'所属区域',content:'维修记录',correctionReason:'更正依据',diagnosis:'故障诊断',actionTaken:'处理措施',resultSummary:'维修结果',opinion:'处理意见',rejectReason:'驳回原因',technician:'维修人员',note:'派单备注',applicant:'申请人',requested:'申请岗位',application:'申请理由',areas:'服务区域',qualification:'资质名称',validFrom:'生效时间',validUntil:'到期时间',facility:'设施',category:'分类名称',code:'业务编码',elapsed:'耗时（毫秒）',samples:'样本总数',excluded:'排除数量',cutoff:'数据截止时间',alertNo:'预警编号',risk:'风险等级',score:'风险分数',targetType:'预警对象',targetId:'预警对象编号',occurrences:'触发次数',
 GET:'读取',PUT:'更新',PATCH:'局部修改',POST:'提交',DELETE:'删除',true:'是',false:'否',NORMAL:'普通',HIGH:'高',LOW:'低',URGENT:'紧急',MEDIUM:'中',CRITICAL:'严重',FORCED:'强制',CAMPUS:'全校',SKILL:'技能',CERTIFICATE:'证书',PENDING_DISPATCH:'待派单',DISPATCHED:'已派单',PENDING_ACCEPTANCE:'待验收',IN_PROGRESS:'维修中',REWORKING:'返修中',CLOSED:'已结单',TERMINATED:'已终止',CANCELLED:'已取消',PENDING_REVIEW:'待审核',BEGIN_REVIEW:'开始审核',UNDER_REVIEW:'审核中',CREATE_WORK_ORDER:'创建工单',LINK_EXISTING:'关联已有工单',ACCEPT:'通过',CLEARED:'检查通过',BLOCKED:'未通过',ARRIVAL:'到场证明',REPAIR_RESULT:'维修结果',ARRIVAL_CONFIRMED:'确认到场',INSPECTION:'现场检查',PENDING_CONFIRMATION:'待确认',CONFIRMED:'已确认',IGNORED:'已忽略',RESOLVED:'已解决',MONTH:'月度',WEEK:'每周',DAY:'每日',FACILITY_RISK:'设施风险',REGION_FORECAST:'区域预测',ACTIVE:'启用中',DISABLED:'已停用',SELF:'本人修改资料',MANAGED:'管理员维护资料',SELF_NAME:'修改姓名',SELF_PASSWORD_CHANGE:'本人修改密码',SERVICE_AREA:'调整服务区域',SUCCEEDED:'运行成功',FAILED:'运行失败',RUNNING:'执行中',IN_SERVICE:'在用',RETIRED:'已退役',PUBLISHED:'已发布',DRAFT:'草稿',Windows:'视窗系统',Android:'安卓系统',Macintosh:'苹果电脑系统',iPhone:'苹果手机',iPad:'苹果平板',Linux:'Linux 系统'
})
const source=['clientIp','browser','os','httpMethod','requestPath','requestId']
function fields(raw:string,network=false){
 const entries=Object.entries(JSON.parse(raw||'{}')).filter(([k,v])=>source.includes(k)===network&&v!=null&&v!==''&&k!=='workOrderNo')
 return entries.map(([k,v])=>({k,text:display(k,String(v))}))
}
function display(k:string,v:string){
 if(k==='httpStatus')return v+' · '+(({'400':'参数未通过校验','401':'身份验证失败','403':'权限不足','404':'对象不可用','409':'状态冲突','412':'版本过期','429':'请求过于频繁','500':'服务异常'} as Record<string,string>)[v]||'请求失败')
 if(['responseDeadline','validFrom','validUntil'].includes(k)&&v.includes('T')&&Number.isFinite(Date.parse(v)))return new Date(v).toLocaleString('zh-CN',{timeZone:'Asia/Shanghai'})
 if(k==='permissions')return v.split('、').map(c=>captions[c]||label(c)).join('、')
 if(k==='details')return v.replace(/^[A-Z_]+(?:->| → )?[A-Z_]*/,prefix=>prefix.replace(/[A-Z_]+/g,key=>dict[key]||key).replace('->',' → '))
 if(k==='status'&&v==='ACTIVE')return '有效'
 if(k==='reason'&&v==='Initial account authorization')return '账号初始授权'
 if(k==='mediaType')return ({'image/jpeg':'JPEG 图片','image/png':'PNG 图片','image/webp':'WebP 图片','application/pdf':'PDF 文档'} as Record<string,string>)[v]||v
 if(k==='reason')return v.replace(/^Staged (\d+) rows; original workbook not retained$/,'已暂存 $1 行，未保留原表格').replace(/^Validation revision (\d+); errors=(\d+); warnings=(\d+)$/,'第 $1 次校验，错误 $2 条，警告 $3 条')
 if(['status','orderStatus','orderPriority','priority','newStatus','oldStatus','fromStatus','toStatus','oldPriority','newPriority','decision','runType','periodType','scope','risk','targetType','recordType','evidenceType','requested','assessmentStatus','assignmentMode','qualificationType','os','httpMethod','reworkDispatch','isSimulation'].includes(k))return dict[v]||label(v)
 return v
}
function trace(key:string,value:string){
 f.value={...empty,[key]:value}
 selected.value=undefined
 void load()
}
const orderLink=(order:string)=>({path:'/admin/work-orders',query:{order}})
function label(k:string):string{
 if(!k)return '—'
 if(dict[k])return dict[k]
 const i=k.lastIndexOf('_')
 return i<0?'其他':label(k.slice(0,i))+label(k.slice(i+1))
}
function actor(r:Row){return [r.actor_name||r.display_name,r.actor_account||r.username,r.actor_user_id].filter(Boolean).join(' · ')||'系统或未登录'}
async function load(n=1){
 busy.value=true;msg.value=''
 try{data.value=await request('/admin/audit-events?'+new URLSearchParams({...f.value,page:String(n),size:String(size.value)}));page.value=n}
 catch(e){msg.value=errorMessage(e)}finally{busy.value=false}
}
onMounted(()=>load())
</script>
<template>
<section class="panel audit-view"><PageHeading>操作日志</PageHeading>
<div class="quick-terms"><button type="button" class="secondary" v-for="days in [1,-1,7,30]" :key="days" @click="range(days)" :disabled="busy">{{days===1?'今天':days===-1?'昨天':'近 '+days+' 天'}}</button></div>
<form @submit.prevent="load()">
<input v-model.trim="f.who" placeholder="操作人或尝试登录账号" aria-label="操作人">
<select v-model="f.group"><option value="">全部分类</option><option v-for="k in data?.groups" :key="k">{{k}}</option></select>
<select v-model="f.action"><option value="">全部操作</option><option v-for="k in data?.actions" :key="k" :value="k">{{label(k)}}</option></select>
<select v-model="f.object"><option value="">全部对象类型</option><option v-for="k in data?.objects" :key="k" :value="k">{{label(k)}}</option></select>
<input v-model.trim="f.target" placeholder="对象编号、工单号或报告号">
<input type="date" aria-label="起始日期" v-model="f.start" :max="f.end">
<input type="date" aria-label="截止日期" v-model="f.end" :min="f.start">
<select v-model="f.result"><option value="">全部结果</option><option value="SUCCESS">成功</option><option value="FAILURE">失败</option><option value="DENIED">拒绝</option></select>
<select v-model="f.role"><option value="">全部角色</option><option v-for="(name,key) in roleNames" :key="key" :value="key">{{name}}</option></select>
<input aria-label="来源 IP" placeholder="来源 IP（精确）" v-model.trim="f.ip">
<input aria-label="请求追踪号" placeholder="请求追踪号" v-model.trim="f.trace" style="grid-column:span 3">
<div class="button-row"><button :disabled="busy">筛选</button> <button class="secondary" type="button" @click="f={...empty};load()" :disabled="busy">重置</button></div>
</form>
<p v-if="msg" role="alert" class="error">{{msg}}</p>
<template v-if="data">
<p class="result-count">共 {{data.total}} 条 <label>每页 <select v-model.number="size" @change="load()" :disabled="busy"><option v-for="k in [15,30,50,100]" :key="k">{{k}}</option></select> 条</label></p>
<table><thead><tr><th v-for="k in ['日志编号','操作人','操作','对象类型','对象编号','结果','时间','详情']" :key="k">{{k}}</th></tr></thead>
<tbody><tr v-for="r in data.rows" :key="r.id"><td>{{r.id}}</td><td><strong>{{r.actor_name||r.display_name||"系统或未登录"}}</strong><small>{{r.actor_account||r.username}} {{r.actor_user_id?"#"+r.actor_user_id:""}}</small></td><td>{{label(r.action_code)}}</td><td>{{label(r.resource_type)}}</td><td><RouterLink v-if="r.order_no" :to="orderLink(r.order_no)">{{r.order_no}}</RouterLink><small v-if="r.order_no">{{r.resource_id?'对象 #'+r.resource_id:''}}</small><template v-else>{{r.resource_id||'—'}}</template></td><td><span :class="{ok:r.outcome==='SUCCESS'}">{{label(r.outcome)}}</span></td><td>{{r.happened}}</td><td><button class="secondary" @click="selected=r">查看详情</button></td></tr></tbody></table>
<p v-if="!data.total">没有匹配记录</p>
<Pager :page="page" :size="size" :busy="busy" :total="data.total" @change="load"/>
</template>
<DetailDialog v-if="selected" @close="selected=undefined"><article>
<header>
<div><small>操作日志　#{{selected.id}}　 /　{{label(selected.resource_type)}} {{selected.resource_id?'#'+selected.resource_id:''}}</small>
<h2>{{label(selected.action_code)}} <span :class="{ok:selected.outcome==='SUCCESS'}">{{label(selected.outcome)}}</span></h2></div>
<button class="secondary" @click="selected=undefined">关闭详情</button></header>
<div class="audit-body">
<section class="identity"><div><small>操作人{{selected.actor_name?'':'（无姓名快照）'}} · {{roleNames[selected.actor_role]||'未记录当时角色'}}</small>
<strong>{{selected.action_code==='AUTH_LOGIN'&&!selected.actor_user_id?'未通过身份验证':actor(selected)}}</strong></div><div><small>操作时间 · 北京时间</small><strong>{{selected.happened}}</strong></div></section>
<nav v-if="selected.order_no||selected.previous_order">
<RouterLink v-if="selected.previous_order" @click="selected=undefined" :to="orderLink(selected.previous_order)">原工单 {{selected.previous_order}} →</RouterLink>
<RouterLink v-if="selected.order_no" :to="orderLink(selected.order_no)" @click="selected=undefined">{{selected.previous_order?'新工单':'关联工单'}} {{selected.order_no}} →</RouterLink>
<button v-if="selected.order_no" class="secondary" @click="trace('target',selected.order_no)">追溯该工单</button></nav>
<template v-for="part in [{title:'操作时记录',items:fields(selected.info)},{title:'关联资料 · 查询时状态',items:fields(selected.related)},{title:'请求来源',items:fields(selected.info,true)}]" :key="part.title">
<section v-if="part.items.length||part.title==='请求来源'">
<h3>{{part.title}}</h3>
<dl v-if="part.items.length"><div v-for="item in part.items" :key="item.k" :class="{wide:item.text.length>24}">
<dt>{{label(item.k)}}</dt><dd><button v-if="['requestId','clientIp'].includes(item.k)" class="trace" @click="trace(item.k==='requestId'?'trace':'ip',item.text)">{{item.text}}　{{item.k==='requestId'?'查同次请求':'查同一来源'}}</button>
<template v-else>{{item.text}}</template></dd></div></dl>
<small v-else>此记录未保存请求来源，无法确定客户端地址。</small>
</section></template>
</div></article></DetailDialog>
</section></template>
<style scoped>
form{display:grid;grid-template-columns:minmax(0,1.25fr) 1fr 1.25fr 1fr minmax(155px,1fr);gap:16px;padding:20px;background:#f2f7f6;border-left:4px solid #316d67;border-radius:10px}
p select{width:auto}span{background:#ffebeb;color:#912634;padding:5px 9px;border-radius:8px;white-space:nowrap}.ok{background:#dff5ea;color:#145b40}article{padding:32px;overflow-wrap:anywhere}

.audit-view :deep(dialog.record-modal){max-width:920px}
.audit-view article{padding:0;font-size:15px}
.audit-view article button{margin:0;white-space:nowrap}
header,.identity,article nav{display:flex;align-items:center;justify-content:space-between;gap:18px}
header{position:sticky;top:0;background:white;padding:24px 32px 18px;border-bottom:1px solid #dbe7e5;z-index:1}
h2{display:flex;align-items:center;gap:14px;font-size:23px;margin:7px 0 0}
h2 span{font-size:13px}
.audit-body{padding:22px 32px 30px}
.identity{background:#edf6f3;border-radius:12px;padding:18px 22px;color:#194e4a}
.identity strong{display:block;margin-top:6px;font-variant-numeric:tabular-nums}
article small,dt{font-size:14px;color:#506b76}
article nav{margin-top:18px;flex-wrap:wrap;justify-content:flex-start}
article nav button{margin-left:auto!important}
a,.audit-view article button.trace{color:#14675f;font-weight:600;text-decoration:underline;text-underline-offset:4px}
.audit-view article button.trace{white-space:normal;overflow-wrap:anywhere;text-align:left;border:0;background:transparent;padding:0;font-size:inherit}
h3{font-size:16px;border-left:4px solid #30736a;padding-left:10px;margin:24px 0 8px}
dl{margin:0;display:grid;grid-template-columns:repeat(2,minmax(0,1fr));column-gap:28px}
dl>div{display:grid;grid-template-columns:106px 1fr;gap:10px;line-height:1.6;border-bottom:1px solid #e4ecee;padding:10px 0}
dd{margin:0;white-space:pre-wrap;min-width:0}
.wide{grid-column:1/-1}
</style>
