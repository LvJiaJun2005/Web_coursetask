export const roles = ['CAMPUS_USER', 'BUSINESS_ADMIN', 'TECHNICIAN', 'ACCEPTOR'] as const
export type Role = typeof roles[number]
export const roleNames: Record<Role, string> = {
  CAMPUS_USER: '师生用户', BUSINESS_ADMIN: '业务管理员', TECHNICIAN: '维修人员', ACCEPTOR: '验收人员',
}
export interface Session {
  permissions?:string[]
  authenticated: boolean
  userId: number | null
  displayName: string | null
  roleCode: Role | null
  expiresAt: string | null
}
export interface User {
  id: number; username: string; displayName: string; email: string | null; phone: string | null
  roleCode: Role; status: 'ACTIVE' | 'DISABLED'; rowVersion: number
}
export interface UserPage { items: User[]; total: number; page: number; size: number }
export interface Grant {
  id: number; grantorAdminUserId: number; granteeAdminUserId: number; regionId: number | null
  regionCode: string | null; regionName: string | null; permissionCodes: string[]
  validFrom: string; validTo: string | null; revokedAt: string | null; reason: string; revocationReason?: string | null; effective?: boolean
}
export class ApiError extends Error {
  constructor(public status: number, public code: string, public detail?: string) { super(code) }
}
let onUnauthorized = () => {}
export function setUnauthorizedHandler(handler: () => void) { onUnauthorized = handler }
function csrfCookie() {
  const raw = document.cookie.split(';').map(s => s.trim()).find(s => s.startsWith('XSRF-TOKEN='))
  return raw ? decodeURIComponent(raw.slice('XSRF-TOKEN='.length)) : ''
}
export async function request<T>(path: string, method = 'GET', body?: unknown, version?: number, anonymous = false, key?: string): Promise<T> {
  const headers = new Headers({ Accept: 'application/json' })
  if (method !== 'GET') {
    let token = csrfCookie()
    if (!token) { await request('/auth/csrf', 'GET', undefined, undefined, true); token = csrfCookie() }
    if (!token) throw new ApiError(0, 'CSRF_UNAVAILABLE')
    headers.set('X-XSRF-TOKEN', token)
  }
  const multipart = body instanceof FormData
  if (body !== undefined && !multipart) headers.set('Content-Type', 'application/json')
  if (key) headers.set('Idempotency-Key', key)
  if (version !== undefined) headers.set('If-Match', '"' + version + '"')
  const response = await fetch('/api' + path, {
    method, headers, credentials: 'same-origin', cache: 'no-store',
    body: body === undefined ? undefined : multipart ? body as FormData : JSON.stringify(body),
  })
  if (!response.ok) {
    const data = await response.json().catch(() => null)
    if (response.status === 401 && !anonymous) onUnauthorized()
    throw new ApiError(response.status, data?.error?.code || 'HTTP_ERROR', data?.error?.message)
  }
  if(method!=='GET'&&!path.startsWith('/auth/')&&!path.startsWith('/notifications/'))window.dispatchEvent(new Event('campus-tasks'))
  if (response.status === 204 || response.headers.get("content-length")==="0") return undefined as T
  return JSON.parse(await response.text(), (k,v)=>['name','regionName','originalRegionName','verifiedRegionName','targetRegionName','region'].includes(k)&&v==='军工路北校区（演示区）'?'军工路北校区':v) as T
}
export const api = {
  csrf: () => request('/auth/csrf'),
  security:()=>request<{core:boolean;enabled:boolean}>('/security'),
  enroll:(username:string,password:string,enrollment:'start'|'bind',code:string) =>
    request<{secret?:string;account:string;backup:string;done?:boolean}>('/auth/login','POST',{username,password,enrollment,code},undefined,true),
  factor:(action:string,body:unknown)=>request<{secret:string;account:string;backup:string}>('/security/'+action,'POST',body),
  editProfile:(body:unknown)=>request<void>('/users/me/profile','POST',body),
  session: () => request<Session>('/auth/session', 'GET', undefined, undefined, true),
  login: (username: string, password: string, remember=false,code="") => request<Session>('/auth/login', 'POST', { username, password, ...(code?{code}:{}), ...(remember?{remember}: {}) }, undefined, true),
  logout: () => request<void>('/auth/logout', 'POST'),
  users: (page: number, region?: number,role?:Role|'') => request<UserPage>('/users?' + new URLSearchParams({ page: String(page), size: '20', ...(role?{role}:{}), ...(region ? { regionId: String(region) } : {}) })),
  createUser: (body: unknown) => request<{data: User}>('/users', 'POST', body),
  updateUser: (id: number, version: number, body: unknown) => request<{data: User}>('/users/' + id, 'PATCH', body, version),
  status: (id: number, body: unknown) => request<{data: User}>('/users/' + id + '/status-changes', 'POST', body),
  role: (id: number, body: unknown) => request<{data: User}>('/users/' + id + '/role-changes', 'POST', body),
  areas:(id:number)=>request<number[]>('/users/'+id+'/service-areas'),
  saveAreas:(id:number,version:number,ids:number[])=>request('/users/'+id+'/service-areas','PATCH',ids,version),
  grantChoices:()=>request<{code:string;label:string;regionId:number|null;sourceId:number|null;validTo:string|null}[]>('/admin/region-grants/choices'),
  grants: () => request<Grant[]>('/admin/region-grants'),
  grant: (body: unknown) => request<{data: {id: number}}>('/admin/region-grants', 'POST', body),
  revoke: (id: number, reason: string) => request<{data: {id: number}}>('/admin/region-grants/' + id + '/revocations', 'POST', { reason }),
}
export function errorMessage(error: unknown, login = false): string {
  if (!(error instanceof ApiError)) return '服务连接失败，请检查网络或后端运行状态后重试。'
  if(error.status===429)return '尝试过多，请在 15 分钟后重试。'
  if(error.code==='OTP_INVALID')return '动态码无效，请核对后重试。'
  if(error.code==='OTP_REQUIRED')return '此账号已启用双重验证，请填写动态码。'
  if(error.code==='OTP_RECOVERED')return '恢复码已使用，请重新登录并绑定验证器。'
  if (error.status === 401) return login ? '账号或密码错误。' : '登录状态已失效，请重新登录。'
  if (error.status === 403) return '服务器拒绝此次操作：权限不足或安全校验未通过。请刷新后核对权限。'
  if (error.status === 404) return '资源不存在或不在授权范围内。'
  if (error.code === 'REPAIR_ATTACHMENT_QUOTA_EXCEEDED') return '每轮维修最多上传 5 张图片，累计不超过 25 MiB。'
  if (error.code === 'REPAIR_ATTACHMENT_CONFLICT') return '维修证据上传请求与已有记录冲突，请刷新维修轮次后重试。'
  if (error.code === 'REPAIR_ATTACHMENT_RATE_LIMITED') return '维修图片上传过于频繁，请稍后重试。'
  if (error.code === 'ATTACHMENT_QUOTA_EXCEEDED') return '每份报告最多 5 张图片，累计不超过 25 MiB。'
  if (error.code === 'ATTACHMENT_CONFLICT') return '附件请求与已有记录冲突，或报告已驳回；请刷新详情后重试。'
  if (error.code === 'DISPATCH_RESPONSE_EXPIRED') return '接收时限已过，派单已标记超时并退回待派发。'
  if (error.status === 409) return '记录已变更或存在冲突，请刷新列表后重试。'
  if (error.status === 428) return '缺少记录版本，请刷新列表后重试。'
  if (error.status === 429) return login ? '登录请求过于频繁，请稍后重试。' : '请求过于频繁，请稍后重试。'
  if (error.status === 413) return '上传文件超过大小限制。'
  if (error.status === 422) return error.detail || '文件内容或格式不符合要求。'
  if (error.status === 400) return '输入不符合要求，请检查表单。'
  if (error.code === 'ATTACHMENT_STORAGE_UNAVAILABLE') return '附件存储暂不可用，请稍后重试。'
  if (error.code === 'CSRF_UNAVAILABLE') return '无法初始化安全令牌，请刷新页面后重试。'
  return '操作未完成（HTTP ' + error.status + '），请核对后重试。'
}
export function parseIds(value: string): number[] {
  if (!value.trim()) return []
  const parts = value.trim().split(/[,，\s]+/)
  if (parts.some(s => !/^\d+$/.test(s) || !Number.isSafeInteger(Number(s)) || Number(s) <= 0)) throw new Error('区域 ID 必须为正整数。')
  return [...new Set(parts.map(Number))]
}
export function parsePermissions(value: string): string[] {
  const codes = value.trim() ? [...new Set(value.trim().split(/[,，\s]+/))] : []
  if (!codes.length || codes.some(s => !/^[A-Z][A-Z0-9_]{0,79}$/.test(s))) throw new Error('必须明确填写权限代码，不允许默认全部授权或通配符。')
  return codes
}

export interface RegionEntry {id:number; code:string; name:string; parentId:number|null; status:string; rowVersion:number; leaf:boolean}
export type CategoryEntry = RegionEntry
export interface Facility {
  id:number; facilityNo:string; name:string; categoryId:number; categoryName:string; regionName:string;
  locationText:string; status:'ACTIVE'|'DISABLED'|'RETIRED'; longitude:number|null; latitude:number|null; verification:string;
  regionId?:number; categoryVersionId?:number; installedOn?:string|null; responsibleDepartment?:string; internalNote?:string|null;
  publicVisible?:boolean; rowVersion?:number; source?:string; collectedAt?:string|null; accuracyNote?:string|null; qualityIssue?:string|null
}
export interface FacilityPage {items:Facility[];total:number;page:number;size:number}
type Receipt={data:{id:number}}
export const catalog={
  regions:()=>request<RegionEntry[]>('/regions'),
  regionCreate:(body:unknown,key:string)=>request<Receipt>('/regions','POST',body,undefined,false,key),
  regionRename:(id:number,version:number,body:unknown)=>request<Receipt>('/regions/'+id,'PATCH',body,version),
  regionHistory:(id:number)=>request<unknown[]>('/regions/'+id+'/history'),
  boundaries:(id:number)=>request<unknown[]>('/regions/'+id+'/boundary-versions'),
  boundaryCreate:(id:number,body:unknown,key:string)=>request<Receipt>('/regions/'+id+'/boundary-versions','POST',body,undefined,false,key),
  categories:(management=false)=>request<CategoryEntry[]>('/facility-categories?management='+management),
  categoryCreate:(body:unknown,key:string)=>request<Receipt>('/facility-categories','POST',body,undefined,false,key),
  categoryEdit:(id:number,version:number,body:unknown)=>request<Receipt>('/facility-categories/'+id,'PATCH',body,version),
  categoryHistory:(id:number)=>request<unknown[]>('/facility-categories/'+id+'/history'),
  facilities:(params:URLSearchParams)=>request<FacilityPage>('/facilities?'+params),
  facility:(id:number,view:string)=>request<Facility>('/facilities/'+id+'?view='+view),
  facilityCreate:(body:unknown,key:string)=>request<Receipt>('/facilities','POST',body,undefined,false,key),
  facilityEdit:(id:number,version:number,body:unknown)=>request<Receipt>('/facilities/'+id,'PATCH',body,version),
  facilityLocation:(id:number,version:number,body:unknown,key:string)=>request<Receipt>('/facilities/'+id+'/location-records','POST',body,version,false,key),
  facilityStatus:(id:number,version:number,body:unknown)=>request<Receipt>('/facilities/'+id+'/status-changes','POST',body,version),
  facilityReplace:(id:number,version:number,body:unknown,key:string)=>request<Receipt>('/facilities/'+id+'/replacements','POST',body,version,false,key),
  facilityHistory:(id:number)=>request<{archive:unknown[];regions:unknown[];locations:unknown[];replacements:unknown[]}>('/facilities/'+id+'/history'),
}

export const importHeaders=['设施名称','设施分类编码','区域编码','文字位置','安装日期','责任部门','内部备注','允许公开','生命周期','经度','纬度','坐标来源','采集时间','精度说明'] as const
export interface ImportBatch {
  id:number; actorId:number; fileDigest:string; status:'UPLOADED'|'INVALID'|'READY'|'COMMITTED';
  rowCount:number; validationRevision:number; errorCount:number; warningCount:number; successCount:number;
  createdAt:string; validatedAt:string|null; committedAt:string|null; commitReason:string|null
}
export interface ImportIssue {field:string;code:string;severity:'ERROR'|'WARNING';message:string}
export interface ImportPreview {
  rowNumber:number;name:string;categoryCode:string;regionCode:string;locationText:string;status:string;publicVisible:string;
  suppliedValues:string[];issues:ImportIssue[]
}
export interface ImportDetail {
  batch:ImportBatch; preview:ImportPreview[];
  validationHistory:{revision:number;errorCount:number;warningCount:number;recordedAt:string}[];
  results:{rowNumber:number;facilityId:number;facilityNo:string}[]
}
export interface ImportPage {items:ImportBatch[];total:number;page:number;size:number}
export interface ImportConfirmation {validationRevision:number;confirmed:boolean;acceptWarnings:boolean;reason:string}
export const facilityImports={
  async template():Promise<Blob>{
    const response=await fetch('/api/facility-imports/template',{credentials:'same-origin',cache:'no-store'})
    if(!response.ok){
      if(response.status===401)onUnauthorized()
      const data=await response.json().catch(()=>null)
      throw new ApiError(response.status,data?.error?.code||'HTTP_ERROR',data?.error?.message)
    }
    return response.blob()
  },
  upload:(file:File,key:string)=>{
    const form=new FormData();form.append('file',file)
    return request<Receipt>('/facility-imports','POST',form,undefined,false,key)
  },
  list:(page=1)=>request<ImportPage>('/facility-imports?page='+page+'&size=20'),
  detail:(id:number)=>request<ImportDetail>('/facility-imports/'+id),
  validate:(id:number)=>request<ImportDetail>('/facility-imports/'+id+'/validation','POST'),
  commit:(id:number,body:ImportConfirmation,key:string)=>request<ImportDetail>('/facility-imports/'+id+'/commit','POST',body,undefined,false,key),
}


export type FaultReportStatus = 'PENDING_FACILITY_VERIFICATION'|'PENDING_REVIEW'|'UNDER_REVIEW'|'LINKED_TO_WORK_ORDER'|'REJECTED'
export interface FaultCategoryOption {
  id:number;code:string;level:number;parentId:number|null;categoryVersionId:number;version:number;name:string;
  globalCategoryVersionId?:number;globalCategoryId?:number;globalCategoryCode?:string;globalCategoryName?:string;
  severityReference?:string
}
export interface FaultCategoryManaged {
  id:number;regionId?:number;code:string;level:number;parentId:number|null;currentVersion:number;
  rowVersion:number;status:'ACTIVE'|'DISABLED';name:string;severityReference?:string|null;
  globalCategoryVersionId?:number;reason:string
}
export interface ReportRegion {id:number;code:string;name:string;parentId:number|null}
export interface FaultReportSummary {
  linkType?:string|null
  id:number;reportNo:string;submittedAt:string;observedAt:string;originalRegionId:number;originalRegionName:string;
  originalFacilityId:number|null;originalFacilityNo?:string|null;originalFacilityName?:string|null;
  verifiedFacilityId:number|null;verifiedFacilityNo?:string|null;verifiedFacilityName?:string|null;
  facilityCategoryId:number|null;facilityCategoryName?:string|null;globalCategoryVersionId:number;globalCategoryName:string;
  regionCategoryVersionId:number|null;regionCategoryName?:string|null;locationText:string|null;componentText:string|null;
  description:string;status:FaultReportStatus;rowVersion:number;verifiedRegionId:number|null;
  verifiedRegionCategoryVersionId:number|null
}
export interface FaultReportPage {items:FaultReportSummary[];total:number;page:number;size:number}
export interface FaultReportAttachment {
  id:number;fileName:string;mediaType:'image/jpeg'|'image/png';byteSize:number;width:number;height:number;createdAt:string
}
export interface FaultReportDetail extends FaultReportSummary {
  severityReference?:string|null;
  reporterDisplayName?:string;
  supplements:{id:number;content:string;createdAt:string;actorDisplayName?:string}[];
  reviews:{id:number;decision:string;oldStatus?:string;newStatus:string;reason?:string;internalNote?:string;
    publicRejectReason?:string|null;beforeValues?:Record<string,unknown>;afterValues?:Record<string,unknown>;
    createdAt:string;actorDisplayName?:string}[];
  workOrder?:{id:number;workOrderNo:string;status:string;priority:string;createdAt:string}|null;
}
export interface FaultReportCreate {
  facilityId:number|null;regionId:number|null;facilityCategoryId:number|null;globalCategoryVersionId:number|null;
  regionCategoryVersionId:number|null;observedAt:string;locationText:string|null;componentText:string|null;description:string
}
export interface FaultReportReview {
  decision:'BEGIN_REVIEW'|'VERIFY_FACILITY'|'REJECT';reason:string;internalNote?:string|null;
  publicRejectReason?:string|null;verifiedFacilityId?:number|null
}
type DataEnvelope<T>={data:T}
export interface WorkOrderCandidate {
  workOrderId:number;workOrderNo:string;status:string;priority:'NORMAL'|'HIGH'|'URGENT';
  createdAt:string;eventDescription:string;facilityNo:string;facilityName:string;linkedReportCount:number;
  timeDistanceSeconds:number
}
export interface WorkOrderPage {
  items:{id:number;workOrderNo:string;facilityId:number;facilityNo:string;facilityName:string;
    regionId:number;regionName:string;facilityCategoryId:number;facilityCategoryName:string;
    faultCategoryId:number;faultCategoryCode:string;faultCategoryName:string;
    priority:'NORMAL'|'HIGH'|'URGENT';status:string;acceptanceUserId:number|null;
    linkedReportCount:number;createdAt:string;updatedAt:string;rowVersion:number}[];
  total:number;page:number;size:number
}
export interface WorkOrderLinkView {
  linkId:number;reportId:number;reportNo:string;reporterUserId:number;reporterName:string;
  submittedAt:string;observedAt:string;description:string;reportStatus:FaultReportStatus;
  reportRowVersion:number;linkType:string;linkStatus:'ACTIVE'|'REVOKED';linkReason:string;
  linkedAt:string;linkedByName:string;revokedAt:string|null;revokeReason:string|null
}
export interface WorkOrderDetail {
  id:number;workOrderNo:string;facilityId:number;facilityNo:string;facilityName:string;
  regionId:number;regionName:string;facilityCategoryId:number;facilityCategoryName:string;faultCategoryId:number;
  faultCategoryCode:string;faultCategoryName:string;globalCategoryVersionId:number;
  regionCategoryVersionId:number|null;eventDescription:string;priority:'NORMAL'|'HIGH'|'URGENT';
  status:string;createdBy:number;createdByName:string;technicianUserId:number|null;technicianName:string|null;
  acceptanceUserId:number|null;acceptanceName:string|null;createdAt:string;updatedAt:string;rowVersion:number;
  reportLinks:WorkOrderLinkView[];
  priorityHistory:{id:number;oldPriority:string;newPriority:string;reason:string;createdAt:string;actorName:string}[];
  linkCorrections:{id:number;reportId:number;reportNo:string;sourceWorkOrderId:number;sourceWorkOrderNo:string;
    targetWorkOrderId:number;targetWorkOrderNo:string;reason:string;createdAt:string;actorName:string}[];
  events:{id:number;eventCode:string;details:Record<string,unknown>;createdAt:string;actorName:string}[]
}
export interface AcceptanceAssignee {activeTaskCount:number;id:number;displayName:string}
export interface DispatchCandidate {
  qualifications:string|null;missing:string|null;
  id:number;username:string;displayName:string;status:'ACTIVE';activeTaskCount:number;
  qualificationAssessment:'NOT_REQUIRED'|'MATCHED'|'MISSING'|'NOT_CONFIGURED'|string;
  requiredQualificationCount:number;matchedRequiredQualificationCount:number;
  preferredQualificationCount:number;matchedPreferredQualificationCount:number
}
export interface DispatchCandidateResult {
  requirements:{name:string;level:string}[];
  workOrderId:number;workOrderNo:string;status:string;normalFailureCount:number;
  forceDispatchRecommended:boolean;qualificationAssessmentConfigured:boolean;qualificationRequirementSetId:number|null;candidates:DispatchCandidate[]
}
export interface WorkOrderAssignment {
  id:number;assignmentNo:number;assignmentMode:'NORMAL'|'FORCED';status:'PENDING_RESPONSE'|'ACCEPTED'|'DECLINED'|'EXPIRED'|'REVOKED';
  assignedAt:string;responseDeadline:string|null;respondedAt:string|null;responseReason:string|null;
  resolvedAt:string|null;resolutionReason:string|null;note:string|null;assignedByName:string;assignedToName:string
}
export interface WorkOrderAssignmentHistory {
  workOrderId:number;normalFailureCount:number;forceDispatchRecommended:boolean;items:WorkOrderAssignment[]
}
export interface TechnicianAssignment {
  reworkReason?:string|null;
  assignmentId:number;workOrderId:number;workOrderRowVersion:number;assignmentNo:number;assignmentMode:'NORMAL'|'FORCED';
  assignmentStatus:'PENDING_RESPONSE'|'ACCEPTED';assignedAt:string;responseDeadline:string|null;note:string|null;
  workOrderNo:string;workOrderStatus:string;priority:'NORMAL'|'HIGH'|'URGENT';eventDescription:string;
  facilityNo:string;facilityName:string;regionName:string
}
export interface DispatchAssignmentResult {
  id:number;workOrderId:number;assignmentNo:number;assignmentMode:'NORMAL'|'FORCED';status:string;
  technicianUserId:number;responseDeadline:string|null;respondedAt:string|null;responseReason:string|null;
  workOrderNo:string;workOrderStatus:string;normalFailureCount:number;forceDispatchRecommended:boolean;rowVersion?:number
}
export interface TechnicianQualificationCatalogItem {
  id:number;qualificationCode:string;qualificationType:'SKILL'|'CERTIFICATE';name:string;description:string|null;
  requiresExpiry:boolean;status:'ACTIVE'|'DISABLED';rowVersion:number
}
export interface TechnicianServiceRegion {id:number;code:string;name:string}
export interface TechnicianQualificationRecord {
  id:number;regionId:number;regionName:string;qualificationCode:string;qualificationName:string;
  qualificationType:'SKILL'|'CERTIFICATE';credentialNumber:string|null;validFrom:string;validUntil:string|null;
  evidenceDescription:string;status:'PENDING'|'VERIFIED'|'REJECTED'|'REVOKED';rowVersion:number;submittedAt:string;
  updatedAt?:string;lastDecision:'APPROVE'|'REJECT'|'REVOKE'|null
}
export interface TechnicianQualificationReviewRecord extends TechnicianQualificationRecord {
  technicianUserId:number;technicianName:string
}
export interface QualificationRequirement {
  qualificationId:number;qualificationCode:string;qualificationName:string;requirementLevel:'REQUIRED'|'PREFERRED'
}
export interface QualificationRequirementSet {
  id:number;setId:number;globalCategoryVersionId:number;versionNo:number;setVersion:number;
  status:'CURRENT'|'RETIRED';reason:string;createdAt:string;requirements:QualificationRequirement[]
}
export interface TechnicianRepairTask {
  reworkReason?:string|null;
  workOrderId:number;workOrderNo:string;workOrderStatus:'IN_PROGRESS'|'PENDING_ACCEPTANCE';workOrderRowVersion:number;
  priority:'NORMAL'|'HIGH'|'URGENT';eventDescription:string;facilityNo:string;facilityName:string;regionName:string;
  repairRoundId:number;roundNo:number;roundStatus:'IN_PROGRESS'|'SUBMITTED';roundRowVersion:number;
  startedAt:string;submittedAt:string|null
}
export interface RepairRecord {
  id:number;workOrderId:number;repairRoundId:number;recordType:string;content:string;
  metadata:Record<string,unknown>;correctsRecordId:number|null;correctionReason:string|null;actorId:number;createdAt:string
}
export interface RepairSubmission {
  id:number;workOrderId:number;repairRoundId:number;diagnosis:string;actionTaken:string;resultSummary:string;submittedAt:string
}
export interface RepairRound {
  id:number;workOrderId:number;roundNo:number;assignmentId:number;technicianUserId:number;
  status:'IN_PROGRESS'|'SUBMITTED'|'ACCEPTED'|'REWORK_REQUIRED'|'CANCELLED';
  startedAt:string;submittedAt:string|null;rowVersion:number;records:RepairRecord[];submission:RepairSubmission|null;
  safetyAssessment:SafetyAssessment|null
}
export interface SafetyChecklistItem {
  itemCode:string;label:string;critical:boolean;sortOrder:number
}
export interface SafetyCheckResult {
  itemCode:string;label:string;critical:boolean;outcome:'PASS'|'FAIL'|'NOT_APPLICABLE';explanation:string|null
}
export interface SafetyAssessment {
  id:number;workOrderId:number;repairRoundId:number;technicianUserId:number;assessmentNo:number;
  assessmentStatus:'BLOCKED'|'CLEARED';checks:SafetyCheckResult[];checkedAt:string
}
export interface RepairAttachment {
  id:number;repairRoundId:number;evidenceType:'ARRIVAL'|'REPAIR_RESULT';fileName:string;
  mediaType:'image/jpeg'|'image/png';byteSize:number;width:number;height:number;createdAt:string
}
export interface AcceptanceCheckItem {
  itemCode:string;label:string;critical:boolean;sortOrder:number
}
export interface AcceptanceCheckAnswer {
  itemCode:string;result:'PASS'|'FAIL'|'NOT_APPLICABLE';note:string|null
}
export interface AcceptancePendingItem {
  workOrderId:number;workOrderNo:string;facilityNo:string;facilityName:string;regionName:string;
  priority:string;status:string;rowVersion:number;eventDescription:string;acceptanceAssignmentId:number;
  repairRoundId:number;roundNo:number;submittedAt:string;diagnosis:string;actionTaken:string;
  resultSummary:string;technicianName:string
}
export interface AcceptanceAssignment {
  id:number;workOrderId:number;assignmentNo:number;acceptorUserId:number;acceptorName:string;
  assignedBy:number;assignedByName?:string;assignedAt:string;reason:string;status:string;
  endedBy:number|null;endedByName?:string|null;endedAt:string|null;endReason:string|null
}
export interface AcceptanceDecision {
  id:number;workOrderId:number;repairRoundId:number;roundNo:number;acceptanceAssignmentId:number;
  acceptorUserId:number;acceptorName:string;decision:'ACCEPT'|'REJECT';opinion:string;
  rejectionReason:string|null;checks:AcceptanceCheckAnswer[];workOrderRowVersion:number;decidedAt:string
}
export interface AcceptanceDetail {
  workOrderId:number;workOrderNo:string;regionId:number;status:string;rowVersion:number;
  technicianId:number|null;originalAcceptorId:number;
  activeAssignment:AcceptanceAssignment|null;
  latestRound:{id:number;roundNo:number;technicianUserId:number;technicianName:string;status:string;
    rowVersion:number;startedAt:string;submittedAt:string|null;diagnosis:string|null;
    actionTaken:string|null;resultSummary:string|null}|null;
  checkItems:AcceptanceCheckItem[];decisions:AcceptanceDecision[]
}
export interface TerminationRequest {
  id:number;workOrderId:number;workOrderNo:string;requestedBy:number;requesterName:string;
  requestedAt:string;requestedStatus:string;requestedWorkOrderRowVersion:number;
  reason:string;evidenceDescription:string;status:'PENDING'|'APPROVED'|'REJECTED';
  decidedBy:number|null;deciderName:string|null;decidedAt:string|null;decisionReason:string|null;
  decidedWorkOrderStatus:string|null;decidedWorkOrderRowVersion:number|null
}
export interface NotificationItem {
  orderId?:number;reportId?:number;
  id:number;categoryCode:'WORK_ORDER_PROGRESS'|'SYSTEM';notificationCode:string;title:string;message:string;
  resourceType:'WORK_ORDER'|'WORK_ORDER_ASSIGNMENT'|'FAULT_ALERT'|'FAULT_REPORT';resourceId:number;createdAt:string;readAt:string|null;changed?:boolean
}
export interface NotificationPage {total:number;items:NotificationItem[];unreadCount:number;page:number;size:number}
export const faultReports={
  regions:()=>request<DataEnvelope<ReportRegion[]>>('/report-options/regions'),
  options:(regionId?:number)=>request<DataEnvelope<FaultCategoryOption[]>>('/fault-categories'+(regionId===undefined?'':'?regionId='+regionId)),
  list:(params:URLSearchParams)=>request<DataEnvelope<FaultReportPage>>('/fault-reports?'+params.toString()),
  detail:(id:number)=>request<DataEnvelope<FaultReportDetail>>('/fault-reports/'+id),
  create:(body:FaultReportCreate,key:string)=>request<DataEnvelope<{id:number;reportNo:string}>>('/fault-reports','POST',body,undefined,false,key),
  supplement:(id:number,content:string,key:string)=>request<DataEnvelope<{id:number}>>('/fault-reports/'+id+'/supplements','POST',{content},undefined,false,key),
  review:(id:number,version:number,body:FaultReportReview,key:string)=>request<DataEnvelope<{id:number;status:FaultReportStatus;rowVersion:number}>>('/fault-reports/'+id+'/reviews','POST',body,version,false,key),
  attachments:(id:number)=>request<DataEnvelope<FaultReportAttachment[]>>('/fault-reports/'+id+'/attachments'),
  uploadAttachment:(id:number,file:File,key:string)=>{
    const form=new FormData();form.append('file',file)
    return request<DataEnvelope<FaultReportAttachment>>('/fault-reports/'+id+'/attachments','POST',form,undefined,false,key)
  },
  async downloadAttachment(reportId:number,attachmentId:number):Promise<Blob>{
    const response=await fetch('/api/fault-reports/'+reportId+'/attachments/'+attachmentId+'/content',{
      credentials:'same-origin',cache:'no-store',headers:{Accept:'image/jpeg,image/png'}
    })
    if(!response.ok){
      const data=await response.json().catch(()=>null)
      if(response.status===401)onUnauthorized()
      throw new ApiError(response.status,data?.error?.code||'HTTP_ERROR',data?.error?.message)
    }
    return response.blob()
  },
  managedGlobal:()=>request<DataEnvelope<FaultCategoryManaged[]>>('/admin/fault-categories/global'),
  managedRegional:(regionId:number)=>request<DataEnvelope<FaultCategoryManaged[]>>('/admin/regions/'+regionId+'/fault-categories'),
  createGlobal:(body:unknown,key:string)=>request<DataEnvelope<{id:number}>>('/admin/fault-categories/global','POST',body,undefined,false,key),
  publishGlobal:(id:number,version:number,body:unknown,key:string)=>request<DataEnvelope<{id:number}>>('/admin/fault-categories/global/'+id+'/versions','POST',body,version,false,key),
  createRegional:(regionId:number,body:unknown,key:string)=>request<DataEnvelope<{id:number}>>('/admin/regions/'+regionId+'/fault-categories','POST',body,undefined,false,key),
  publishRegional:(regionId:number,id:number,version:number,body:unknown,key:string)=>request<DataEnvelope<{id:number}>>('/admin/regions/'+regionId+'/fault-categories/'+id+'/versions','POST',body,version,false,key),
}
export const notifications={
  list:(unreadOnly=false,page=1,size=20,search='',category='')=>
    request<DataEnvelope<NotificationPage>>('/notifications?unreadOnly='+unreadOnly+'&page='+page+'&size='+size+'&search='+encodeURIComponent(search)+'&category='+encodeURIComponent(category)),
  markRead:(id:number)=>
    request<DataEnvelope<NotificationItem>>('/notifications/'+id+'/read','POST',{}),
}

export const technicianQualifications={
  catalog:()=>request<DataEnvelope<TechnicianQualificationCatalogItem[]>>('/technician-qualifications'),
  createCatalog:(body:{code:string;type:'SKILL'|'CERTIFICATE';name:string;description:string|null;requiresExpiry:boolean},key:string)=>
    request<DataEnvelope<{id:number}>>('/technician-qualifications','POST',body,undefined,false,key),
  disableCatalog:(id:number,version:number,body:{reason:string;confirmed:boolean},key:string)=>
    request<DataEnvelope<TechnicianQualificationCatalogItem>>('/technician-qualifications/'+id+'/status-changes','POST',body,version,false,key),
  serviceRegions:(technicianId:number)=>request<DataEnvelope<TechnicianServiceRegion[]>>('/technicians/'+technicianId+'/service-regions'),
  records:(technicianId:number)=>request<DataEnvelope<TechnicianQualificationRecord[]>>('/technicians/'+technicianId+'/qualifications'),
  submit:(technicianId:number,body:{qualificationId:number;regionId:number;credentialNumber:string|null;validFrom:string;validUntil:string|null;evidenceDescription:string},key:string)=>
    request<DataEnvelope<TechnicianQualificationRecord>>('/technicians/'+technicianId+'/qualifications','POST',body,undefined,false,key),
  technicians:()=>request<DataEnvelope<{id:number;name:string;regionId:number;regionName:string}[]>>('/technician-qualification-records/technicians'),
  grant:(body:{technicianId:number;qualificationId:number;regionId:number;credentialNumber:string;reason:string;validUntil:string},key:string)=>request('/technician-qualification-records/grants','POST',body,undefined,false,key),
  verified:()=>request<DataEnvelope<Pick<TechnicianQualificationReviewRecord,'id'|'rowVersion'|'regionId'|'technicianName'|'technicianUserId'|'regionName'|'qualificationName'|'validUntil'>[]>>('/technician-qualification-records/verified'),
  pending:()=>request<DataEnvelope<TechnicianQualificationReviewRecord[]>>('/technician-qualification-records/pending'),
  review:(id:number,version:number,body:{decision:'APPROVE'|'REJECT'|'REVOKE';reason:string},key:string)=>
    request<DataEnvelope<TechnicianQualificationRecord>>('/technician-qualification-records/'+id+'/reviews','POST',body,version,false,key),
  requirements:(globalCategoryVersionId:number)=>
    request<DataEnvelope<QualificationRequirementSet[]>>('/fault-category-versions/'+globalCategoryVersionId+'/qualification-requirements'),
  replaceRequirements:(globalCategoryVersionId:number,version:number,body:{reason:string;requirements:{qualificationId:number;requirementLevel:'REQUIRED'|'PREFERRED'}[]},key:string)=>
    request<DataEnvelope<QualificationRequirementSet>>('/fault-category-versions/'+globalCategoryVersionId+'/qualification-requirements','PUT',body,version,false,key),
}

export const repairs={
  rounds:(workOrderId:number)=>request<DataEnvelope<{workOrderId:number;workOrderStatus:string;items:RepairRound[]}>>('/work-orders/'+workOrderId+'/repair-rounds'),
  start:(workOrderId:number,version:number,key:string)=>
    request<DataEnvelope<RepairRound>>('/work-orders/'+workOrderId+'/repair-rounds/current/start','POST',{},version,false,key),
  records:(roundId:number)=>request<DataEnvelope<RepairRecord[]>>('/repair-rounds/'+roundId+'/records'),
  addRecord:(roundId:number,body:{recordType:string;content:string;arrivalMethod?:'GPS'|'MANUAL';arrivalExplanation?:string;
    arrivalEvidenceAttachmentId?:number;correctsRecordId?:number;correctionReason?:string},key:string)=>
    request<DataEnvelope<RepairRecord>>('/repair-rounds/'+roundId+'/records','POST',body,undefined,false,key),
  safetyChecklist:(roundId:number)=>
    request<DataEnvelope<{items:SafetyChecklistItem[];latestAssessment:SafetyAssessment|null}>>('/repair-rounds/'+roundId+'/safety-checklist'),
  submitSafety:(roundId:number,checks:{itemCode:string;outcome:'PASS'|'FAIL'|'NOT_APPLICABLE';explanation?:string}[],key:string)=>
    request<DataEnvelope<SafetyAssessment>>('/repair-rounds/'+roundId+'/safety-assessments','POST',{checks},undefined,false,key),
  attachments:(roundId:number)=>request<DataEnvelope<RepairAttachment[]>>('/repair-rounds/'+roundId+'/attachments'),
  uploadAttachment:(roundId:number,file:File,evidenceType:'ARRIVAL'|'REPAIR_RESULT',key:string)=>{
    const form=new FormData();form.append('file',file);form.append('evidenceType',evidenceType)
    return request<DataEnvelope<RepairAttachment>>('/repair-rounds/'+roundId+'/attachments','POST',form,undefined,false,key)
  },
  async downloadAttachment(roundId:number,attachmentId:number):Promise<Blob>{
    const response=await fetch('/api/repair-rounds/'+roundId+'/attachments/'+attachmentId+'/content',{
      credentials:'same-origin',cache:'no-store',headers:{Accept:'image/jpeg,image/png'}
    })
    if(!response.ok){
      const data=await response.json().catch(()=>null)
      if(response.status===401)onUnauthorized()
      throw new ApiError(response.status,data?.error?.code||'HTTP_ERROR',data?.error?.message)
    }
    return response.blob()
  },
  submit:(roundId:number,version:number,body:{diagnosis:string;actionTaken:string;resultSummary:string},key:string)=>
    request<DataEnvelope<RepairSubmission>>('/repair-rounds/'+roundId+'/submissions','POST',body,version,false,key),
}
export const acceptance={
  pending:()=>request<DataEnvelope<AcceptancePendingItem[]> & {waiting?:{workOrderId:number;workOrderNo:string;regionName:string;facilityName:string;description:string;status:string}[]}>('/acceptor/work-orders'),
  detail:(id:number)=>request<DataEnvelope<AcceptanceDetail>>('/work-orders/'+id+'/acceptance'),
  decide:(id:number,version:number,body:{decision:'ACCEPT'|'REJECT';opinion:string;rejectionReason:string|null;checks:AcceptanceCheckAnswer[]},key:string)=>
    request<DataEnvelope<AcceptanceDecision>>('/work-orders/'+id+'/acceptance-decisions','POST',body,version,false,key),
  eligibleAcceptors:(id:number)=>request<DataEnvelope<AcceptanceAssignee[]>>('/work-orders/'+id+'/acceptance-eligible-users'),
  assignments:(id:number)=>request<DataEnvelope<AcceptanceAssignment[]>>('/work-orders/'+id+'/acceptance-assignments'),
  changeAssignee:(id:number,body:{acceptanceUserId:number;reason:string},version:number,key:string)=>
    request<DataEnvelope<AcceptanceAssignment>>('/work-orders/'+id+'/acceptance-assignments','POST',body,version,false,key),
  decisions:(id:number)=>request<DataEnvelope<AcceptanceDecision[]>>('/work-orders/'+id+'/acceptance-decisions'),
  requestTermination:(id:number,version:number,body:{reason:string;evidenceDescription:string},key:string)=>
    request<DataEnvelope<TerminationRequest>>('/work-orders/'+id+'/termination-requests','POST',body,version,false,key),
  terminations:(id:number)=>request<DataEnvelope<TerminationRequest[]>>('/work-orders/'+id+'/termination-requests'),
  decideTermination:(requestId:number,version:number,body:{decision:'APPROVE'|'REJECT';reason:string},key:string)=>
    request<DataEnvelope<TerminationRequest>>('/work-order-termination-requests/'+requestId+'/decisions','POST',body,version,false,key),
}
export const workOrders={
  candidates:(reportId:number)=>request<DataEnvelope<WorkOrderCandidate[]>>('/fault-reports/'+reportId+'/duplicate-candidates'),
  acceptors:(regionId:number)=>request<DataEnvelope<AcceptanceAssignee[]>>('/work-order-assignees?regionId='+regionId),
  list:(params:URLSearchParams)=>request<DataEnvelope<WorkOrderPage>>('/work-orders?'+params.toString()),
  detail:(id:number)=>request<DataEnvelope<WorkOrderDetail>>('/work-orders/'+id),
  create:(body:{reportId:number;priority:string;reason:string;reviewedCandidateIds:number[]},version:number,key:string)=>
    request<DataEnvelope<WorkOrderDetail>>('/work-orders','POST',body,version,false,key),
  linkExisting:(workOrderId:number,body:{reportId:number;reason:string},version:number,key:string)=>
    request<DataEnvelope<{id:number;workOrderId:number;reportId:number}>>('/work-orders/'+workOrderId+'/report-links','POST',body,version,false,key),
  correctLink:(linkId:number,body:{targetWorkOrderId:number;reason:string},version:number,key:string)=>
    request<DataEnvelope<{id:number;reportId:number;sourceWorkOrderId:number;targetWorkOrderId:number}>>('/work-order-report-links/'+linkId+'/corrections','POST',body,version,false,key),
  changePriority:(id:number,body:{newPriority:string;reason:string},version:number,key:string)=>
    request<DataEnvelope<{id:number;workOrderId:number;oldPriority:string;newPriority:string;rowVersion:number}>>('/work-orders/'+id+'/priority-changes','POST',body,version,false,key),
  dispatchCandidates:(id:number)=>request<DataEnvelope<DispatchCandidateResult>>('/work-orders/'+id+'/dispatch-candidates'),
  assignments:(id:number)=>request<DataEnvelope<WorkOrderAssignmentHistory>>('/work-orders/'+id+'/assignments'),
  createAssignment:(id:number,body:{technicianUserId:number;assignmentMode:'NORMAL'|'FORCED';note:string|null;reason:string|null;responseDeadline?:string|null},version:number,key:string)=>
    request<DataEnvelope<DispatchAssignmentResult>>('/work-orders/'+id+'/assignments','POST',body,version,false,key),
  myAssignments:()=>request<DataEnvelope<TechnicianAssignment[]>>('/technician/assignments'),
  myRepairs:()=>request<DataEnvelope<TechnicianRepairTask[]>>('/technician/repairs'),
  respond:(workOrderId:number,assignmentId:number,body:{decision:'ACCEPT'|'DECLINE';reason?:string|null},key:string)=>
    request<DataEnvelope<DispatchAssignmentResult>>('/work-orders/'+workOrderId+'/assignments/'+assignmentId+'/response','POST',body,undefined,false,key),
}


export interface GisGeometry {
  type: string
  coordinates?: unknown
  geometries?: GisGeometry[]
}
export interface GisFeature {
  type: 'Feature'
  id?: number | string
  geometry: GisGeometry | null
  properties: Record<string, unknown>
}
export interface GisFeatureCollection {
  type: 'FeatureCollection'
  features: GisFeature[]
}
export interface GisMapData {
  generatedAt: string
  roleCode: Role
  filters: Record<string, unknown>
  boundaries: GisFeatureCollection
  facilities: GisFeatureCollection
  workOrders: GisFeatureCollection
  dataQualityIssues: GisFeatureCollection
  summary: {
    boundaryCount: number
    facilityCount: number
    verifiedFacilityCount?: number
    unverifiedFacilityCount?: number
    workOrderCount: number
    openDataQualityIssueCount?: number
  }
  basemap: { mode: string; externalTiles: boolean; notice: string }
}
export interface GisHeatmapRegion {
  regionId: number
  regionCode: string
  regionName: string
  boundaryVersionId: number | null
  boundaryVersion: number | null
  boundaryEffectiveFrom: string | null
  currentBoundaryVersion: boolean
  geometry: GisGeometry | null
  eventCount: number | null
  affectedFacilityCount: number | null
  inServiceFacilityCount: number | null
  eventRatePer100Facilities: number | null
  monthlyPer100: number | null
  openWorkOrderCount: number | null
  coordinateCoveragePercent?: number | null
  coordinateVerifiedCount?: number | null
  coordinateFacilityCount?: number | null
  suppressed: boolean
  eventCountSuppressed: boolean
  affectedFacilityCountSuppressed: boolean
  openWorkOrderCountSuppressed: boolean
  suppressionLabel: string | null
  value: number | null
  heatLevel: string
}
export interface GisHeatmapData {
  density?: {lat:number;lng:number;weight:number}[]
  generatedAt: string
  period: { from: string; to: string; semantics: string; timeZone: string }
  metric: string
  thresholds: number[]
  regions: GisHeatmapRegion[]
  faultCategoryDistribution: { categoryName: string; eventCount: number }[]
  trend: { bucket: string; eventCount: number | null }[]
  summary: {
    totalEventCount: number | null
    totalOpenWorkOrderCount: number | null
    aggregateEventRatePer100Facilities: number | null
    totalMetricValue: number | null
    metricLabel: string
    suppressedRegionCount: number
    coordinateCoveragePercent?: number
    metric: string
    unit: string
  }
  notice: string
}
export const gis = {
  map: (params = new URLSearchParams()) => {
    const query = params.toString()
    return request<{ data: GisMapData }>('/gis/map-data' + (query ? '?' + query : ''))
  },
  heatmap: (params = new URLSearchParams()) =>
    request<{ data: GisHeatmapData }>('/gis/heatmap?' + params.toString()),
  regionStatistics: (regionId: number, params = new URLSearchParams()) => {
    const query = params.toString()
    return request<{ data: GisHeatmapData }>(`/gis/regions/${encodeURIComponent(String(regionId))}/statistics` +
      (query ? '?' + query : ''))
  },
  nearby: (longitude: number, latitude: number, radiusMeters = 3000) =>
    request<{ data: { facilityNo: string; name: string; longitude: number; latitude: number; distanceMeters: number }[] }>(
      '/gis/nearby?' + new URLSearchParams({
        longitude: String(longitude), latitude: String(latitude), radiusMeters: String(radiusMeters),
      }).toString()),
  dataQuality: (regionId?: number) =>
    request<{ data: Record<string, unknown>[] }>('/gis/data-quality' +
      (regionId === undefined ? '' : '?regionId=' + encodeURIComponent(String(regionId)))),
}


export type PredictionRunType = 'FACILITY_RISK' | 'REGION_FORECAST'
export type PredictionScopeType = 'ALL' | 'REGION' | 'FACILITY_CATEGORY'
export type PredictionRiskLevel = 'OBSERVING' | 'LOW' | 'MEDIUM' | 'HIGH' | 'CRITICAL'
export type PredictionRunStatus = 'QUEUED' | 'RUNNING' | 'SUCCEEDED' | 'FAILED'

export interface PredictionRun {
  id: number
  runNo: string
  runType: PredictionRunType
  runSource: 'MANUAL' | 'SCHEDULED' | string
  scopeType: PredictionScopeType
  scopeRegionId: number | null
  scopeRegionIds: number[]
  scopeFacilityCategoryId: number | null
  dataCutoffAt: string
  periodType: string
  ruleVersionId: number
  isSimulation: boolean
  status: PredictionRunStatus
  totalSampleCount: number
  processedCount: number
  excludedCount: number
  elapsedMs: number | null
  errorSummary: string | null
  createdAt: string
  startedAt: string | null
  finishedAt: string | null
}
export interface PredictionRunDetail extends PredictionRun {
  snapshotCount: number
  riskLevelCounts: Record<string, number>
}
export interface PredictionSnapshot {
  id: number
  snapshotType: PredictionRunType
  facilityId: number | null
  regionId: number | null
  facilityCategoryId: number | null
  periodType: string
  periodStart: string
  periodEnd: string
  dataCutoffAt: string
  sampleCount: number
  observationDays: number
  features: Record<string, unknown>
  featureScores: Record<string, unknown>
  weights: Record<string, unknown>
  missingFeatures: string[]
  riskScore: number | null
  riskLevel: PredictionRiskLevel | null
  dataQualityStatus: 'SUFFICIENT' | 'INSUFFICIENT' | string
  forecastValue: number | null
  previousPeriodValue: number | null
  mae: number | null
  baselineMae: number | null
  actualPeriods: unknown[]
  forecastDetails: Record<string, unknown>
  ruleVersionId: number
  isSimulation: boolean
  createdAt: string
}
export interface FacilityPrediction {
  facilityId: number
  regionId: number
  facilityNo: string
  name: string
  facilityCategoryId: number
  status: string
  riskHistory: PredictionSnapshot[]
  latestRisk: PredictionSnapshot | null
}
export interface PredictionRuleVersion {
  id: number
  versionNo: number
  name: string
  description: string | null
  ruleConfig: Record<string, unknown>
  createdBy: number | null
  createdByName: string | null
  reason: string
  createdAt: string
  active: boolean
  activatedAt: string | null
}
export interface PredictionRulePage {
  items: PredictionRuleVersion[]
  total: number
  page: number
  size: number
}
export interface CreatePredictionRunRequest {
  runType: PredictionRunType
  scopeType: PredictionScopeType
  regionId: number | null
  facilityCategoryId: number | null
  dataCutoffAt: string | null
  simulation: boolean
}
export interface SimulationAlertPreview {
  previewId: string
  runId: number
  snapshotId: number
  alertType: 'FACILITY_HIGH_RISK' | 'FACILITY_REPEAT_FAULT' | 'REGION_TREND_ANOMALY' | 'REGION_HIGH_RATE'
  targetType: 'FACILITY' | 'REGION'
  targetId: number
  targetRegionId: number
  facilityCategoryId: number | null
  faultCategoryId: number | null
  riskLevel: PredictionRiskLevel
  riskScore: number | null
  ruleVersionId: number
  explanation: string
  details: Record<string, unknown>
  isSimulation: true
  persisted: false
  notificationsSent: false
}
export interface SimulationAlertPreviewResult {
  isSimulation: true
  persisted: false
  notificationsSent: false
  totalSnapshots: number
  truncated: boolean
  items: SimulationAlertPreview[]
  message: string
}
export interface FaultAlert {
  id: number
  alertNo: string
  deduplicationKey: string
  targetType: 'FACILITY' | 'REGION'
  targetId: number
  targetRegionId: number
  targetRegionName: string
  facilityCategoryId: number | null
  faultCategoryId: number | null
  alertType: 'FACILITY_HIGH_RISK' | 'FACILITY_REPEAT_FAULT' | 'REGION_TREND_ANOMALY' | 'REGION_HIGH_RATE'
  status: 'PENDING_CONFIRMATION' | 'CONFIRMED' | 'PROCESSING' | 'RESOLVED' | 'IGNORED'
  riskScore: number | null
  riskLevel: PredictionRiskLevel
  triggerDetails: Record<string, unknown>
  ruleVersionId: number
  latestSnapshotId: number | null
  lastPredictionRunId: number
  previousAlertId: number | null
  firstTriggeredAt: string
  lastTriggeredAt: string
  occurrenceCount: number
  consecutiveBelowThresholdRuns: number
  resolvedAt: string | null
  ignoredAt: string | null
  createdAt: string
  updatedAt: string
}
export interface FaultAlertPage {
  items: FaultAlert[]
  total: number
  page: number
  size: number
}
export interface FaultAlertAction {
  id: number
  actionType: 'SYSTEM_TRIGGERED' | 'SYSTEM_REFRESH' | 'RESOLUTION_REVIEW_REQUIRED' |
    'CONFIRM' | 'START_PROCESSING' | 'RESOLVE' | 'IGNORE' | 'ESCALATE' | 'COMMENT'
  fromStatus: FaultAlert['status'] | null
  toStatus: FaultAlert['status'] | null
  reason: string
  actionNote: string | null
  actorId: number | null
  actorName: string | null
  createdAt: string
}
export interface FaultAlertSnapshot {
  id: number
  runId: number
  predictionSnapshotId: number | null
  riskScore: number | null
  riskLevel: PredictionRiskLevel
  triggerDetails: Record<string, unknown>
  snapshotAt: string
}
export interface CreatePredictionRuleRequest {
  name: string
  description: string | null
  ruleConfig: Record<string, unknown>
  reason: string
}
export interface ActivatePredictionRuleRequest {
  expectedActiveVersionId: number
  reason: string
  confirmed: boolean
}
export interface FaultAlertActionRequest {
  actionType: 'CONFIRM' | 'START_PROCESSING' | 'RESOLVE' | 'IGNORE' | 'ESCALATE' | 'COMMENT'
  reason: string
  note: string | null
}

export const predictionRuns = {
  mapRisk:()=>request<DataEnvelope<{facilityId:number;riskLevel:string;riskScore:number|null;observationDays:number|null}[]>>('/fault-predictions/map-risk'),
  list: (limit = 50) =>
    request<DataEnvelope<PredictionRun[]>>('/fault-predictions/runs?limit=' + encodeURIComponent(String(limit))),
  detail: (runId: number) =>
    request<DataEnvelope<PredictionRunDetail>>('/fault-predictions/runs/' + runId),
  snapshots: (runId: number, riskLevel?: PredictionRiskLevel, limit = 100, offset = 0) => {
    const params = new URLSearchParams({ limit: String(limit), offset:String(offset) })
    if (riskLevel) params.set('riskLevel', riskLevel)
    return request<DataEnvelope<PredictionSnapshot[]>>('/fault-predictions/runs/' + runId + '/snapshots?' + params.toString())
  },
  alertPreviews: (runId: number) =>
    request<DataEnvelope<SimulationAlertPreviewResult>>('/fault-predictions/runs/' + runId + '/alert-previews'),
  create: (body: CreatePredictionRunRequest, key: string) =>
    request<DataEnvelope<PredictionRunDetail>>('/fault-predictions/runs', 'POST', body, undefined, false, key),
  facility: (facilityId: number, limit = 20) =>
    request<DataEnvelope<FacilityPrediction>>('/fault-predictions/facilities/' + facilityId + '?limit=' + encodeURIComponent(String(limit))),
}
export const predictionRules = {
  list: (page = 1, size = 20) =>
    request<DataEnvelope<PredictionRulePage>>('/prediction-rule-versions?page=' + page + '&size=' + size),
  active: () => request<DataEnvelope<PredictionRuleVersion>>('/prediction-rule-versions/active'),
  create: (body: CreatePredictionRuleRequest) =>
    request<DataEnvelope<PredictionRuleVersion>>('/prediction-rule-versions', 'POST', body),
  activate: (versionId: number, body: ActivatePredictionRuleRequest) =>
    request<DataEnvelope<PredictionRuleVersion>>('/prediction-rule-versions/' + versionId + '/activations', 'POST', body),
}
export const faultAlerts = {
  list: (params = new URLSearchParams()) =>
    request<DataEnvelope<FaultAlertPage>>('/fault-alerts?' + params.toString()),
  detail: (alertId: number) => request<DataEnvelope<FaultAlert>>('/fault-alerts/' + alertId),
  actions: (alertId: number) => request<DataEnvelope<FaultAlertAction[]>>('/fault-alerts/' + alertId + '/actions'),
  snapshots: (alertId: number) => request<DataEnvelope<FaultAlertSnapshot[]>>('/fault-alerts/' + alertId + '/snapshots'),
  act: (alertId: number, body: FaultAlertActionRequest, key: string) =>
    request<DataEnvelope<FaultAlertAction>>('/fault-alerts/' + alertId + '/actions', 'POST', body, undefined, false, key),
}

export const personalHistory=(kind:'repair'|'acceptance')=>request<{data:{id:number;number:string;region:string;facility:string;happened:string;note:string;outcome:string;description:string;facilityNo:string;submittedAt?:string;rejectionReason?:string}[]}>('/my-'+kind+'-history')
export const reportNearby=(longitude:number,latitude:number)=>request<{data:{id:number;regionId:number;name:string;locationText:string;distanceMeters:number}[]}>('/gis/report-nearby?longitude='+longitude+'&latitude='+latitude)
