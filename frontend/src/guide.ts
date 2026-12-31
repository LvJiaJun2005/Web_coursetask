import {shallowRef} from 'vue'
export type Lesson={path:string;group:string;title:string;steps:string[][]}
export const tour=shallowRef<Lesson>()
export function lessons(home:string,core:boolean){
 const admin=home==='/admin',user=home==='/campus',tech=home==='/technician'
 const list:Lesson[]=[]
 function add(path:string,group:string,title:string,...steps:string[]){
  list.push({path,group,title,steps:steps.map(s=>s.split('|'))})
 }
 const work='日常任务',people='人员与授权',tools='查询与管理',mine='我的账号'
 if(user){
 add('/user/reports',work,'上报一处故障',
 '[data-field=regionId]|选择上报区域|先选故障所在校区。比如北校区的路灯不亮，就选军工路北校区。',
 'fieldset|确定定位方式|知道是哪台设施就选公开设施。找不到编号时，选“暂时无法定位具体设施”。',
 '[data-field=regionId]~select,fieldset+label select,[data-field=facilityCategoryId]|选择设施种类|选择路灯、路面等种类，缩小查找范围。',
 '[data-field=facilityId],[data-field=locationText]|确认具体位置|按编号或位置选择设施。无法定位时，写清楼栋、入口和附近标志。',
 '[data-field=categoryVersionId]|选择故障分类|选最符合现象的一项。没有合适选项时，勾选显示全部故障类型。',
 '[data-field=observedAt]|核对发现时间|填入实际发现故障的时间，不能晚于当前时间。',
 '[data-field=description]|描述故障|写清现象和影响。例如“第三教学楼东门第二盏路灯夜间不亮，影响通行”。',
 'input[type=file]|补充照片|可添加现场全景和故障近照。检查预览，移除选错的照片。',
 '@暂存草稿|还没填完？|可先暂存，返回后点恢复草稿。刷新或退出会清空，请重新选择图片。',
 '@提交故障报告|确认并提交|核对无误后再点提交，成功后记下报告编号。若已有同一故障，优先查看原报告并补充说明。')
 }
 if(tech){
 add('/technician/qualifications',work,'申请维修资质','form.editor-grid label:first-of-type select|选择资质|对照证书或技能名称选择项目。','form.editor-grid label:nth-child(2) select|选择服务校区|选择资质适用的服务区域。','form.editor-grid input[maxlength="120"]|核对编号|有证书时按原件填写，无编号可跳过。','form.editor-grid label:nth-child(4) input|选择生效日期|按照证书填写开始日期。','form.editor-grid label:nth-child(5) input|设置截止日期|长期有效且非必填时可不填到期日。','form.editor-grid textarea|填写证明|写明证书名称、发证单位或能证明技能的经历。','@提交审核|提交申请|核对资质与校区后提交，回到我的资质记录查看审核结果。')
 }
 if(admin){
 add('/admin/predictions',tools,'查看设施风险和区域预测',
 '.batch-toggle|展开预测批次|如果已经能看到批次列表，直接点下一步。查看已有结果无需重新发起预测。',
 '.batch-list tbody button|打开成功批次|按类型区分设施风险和区域趋势。找到状态为成功的一行，点击查看。',
 '.metric-grid|先看数据范围|检查样本总数、已处理数量和数据截止时间，确认是要查询的那一次。',
 '.risk-counts|看风险分布|数字是该等级的对象数量。观察中表示样本不足，不能直接当成低风险。',
 '@预测快照|逐条核对|在下方表格对照设施或区域、风险等级和样本数。分数用于判断处理先后，不能当作故障概率。')
 add('/admin/predictions',tools,'查询单台设施风险历史',
 '.inline-form input[placeholder=设施名称或编号]|输入设备名称|例如输入路灯，或直接粘贴设施编号。等待下拉列表更新。',
 '.inline-form select|核对设备|按名称、编号和校区选择目标，避免选到同名设备。',
 '@查询风险历史|读取记录|点击后等待页面显示对应设备，核对校区和当前状态。',
 '.facility-result|看历史变化|对照最近的风险等级与历史分数。如果暂时没有快照，先核对当前设施和预测范围。')
 add('/admin/alerts',work,'处置故障预警',
 '.alert-list .filters|筛选待处置预警|按状态、类型和校区筛选，点击查询后继续。只想浏览可以直接下一步。',
 '.alert-row|选择预警记录|点击左侧任意一条预警，查看对应处置详情。',
 '.alert-detail details summary|核对预警依据|展开最新触发详情，核对触发原因、目标和预测快照。',
 '.action-form select|选择处置动作|根据现场核实情况选择可用动作。默认动作合适时直接下一步。',
 '.action-form textarea[required]|填写处置原因|填写核实依据或处置原因，完成后按 Tab 或点击下一步。',
 '.action-form textarea:not([required])|补充说明（可选）|如有跟进信息可在这里补充。无需补充时直接下一步。',
 '.action-form button|确认处置|点击提交会实际保存处置结果。仅学习操作时直接点击下一步。',
 '@处置时间轴|查看处置结果|查看动作、时间和处理说明，核对最新处置状态。')
 add('/admin/users',people,'查找人员与调整账号','.filters label:first-child select|选择岗位|例如选择维修人员，列表会自动更新。','.filters label:nth-child(2) select|缩小到校区|选定服务区域，可只查看该区域人员。','@查询|核对列表|按查询刷新，核对姓名和账号，防止同名误操作。','@编辑资料|打开人员资料|确认目标账号后编辑，服务区域可单独调整。','[data-guide-field=form-displayName]|修改显示名称|填入正确姓名，不会改变登录账号。','[data-guide-field=form-email]|核对邮箱|只在有权限且需要更新时填写。','[data-guide-field=form-phone]|核对手机号|核实号码后再填入。无需改动可跳过。','@提交操作|保存资料|确认账号无误后保存，返回列表核对显示名称。')
 add('/admin/grants',people,'设置管理员区域权限','@新增授权|开始授权|先查看现有授权，避免重复授予。','dialog input[type=search]|查找管理员|按姓名或账号查找接收人。','dialog form select:not([data-guide-area])|选择接收人|核对账号，避免同名误选。','dialog select[data-guide-area]|选择区域|指定该管理员实际负责的校区。','dialog input[data-start]|设置生效时间|留空表示立即生效。','dialog input[data-end]|设置失效时间|留空表示无指定截止时间。','dialog fieldset|授予权限|只勾选岗位所需权限，多选完成后点下一步。','dialog textarea|记录依据|写明授权原因、职责与期限。','dialog .check|复核变更|确认人员、区域和权限无误再勾选。','@提交授权操作|提交|点击后授权生效，只浏览教程可直接完成。')
 if(core){
 add('/admin/audit',tools,'追溯操作日志','[aria-label=操作人]|确认操作人|输入账号、姓名或用户编号。调查单笔工单时可以留空。',
 '.audit-view form select:first-of-type|选择分类|先看全流程时保留全部分类。排查异常登录可选择登录认证。',
 '.audit-view input[placeholder*=工单号]|锁定业务对象|粘贴完整工单号或报告号。查同一工单时不要限定对象类型。',
 '[aria-label=起始日期]|确定起始日期|按北京时间选择第一天。','[aria-label=截止日期]|确定截止日期|只查某天就选同一天。',
 '[aria-label="来源 IP"]|核对来源|已知地址时可精确筛选。共用网络中多人可能使用同一地址。',
 '@筛选|运行查询|点击筛选，结果按发生时间从新到旧排列。',
 '@查看详情|进入记录|根据时间和结果找到需要核查的操作，点击查看详情。',
 '.identity|核实身份|对照操作账号、角色与发生时间，再核查实际操作内容。',
 '.audit-body section:last-child|串联请求|点击追踪号可查同次请求，点击来源地址可查同一来源。历史记录可能没有来源。',
 'dialog nav a,dialog header button|核对原始业务|涉及工单时点击工单号核实流转过程，其他记录可直接关闭。')
 }
 }
 add(home+'/gis',tools,user?'从地图定位并报修':'查看校园地图与任务',
 '.site-picker select|选择校区|展开校区菜单，选择设施所在的校区。地图会移到对应位置。',
 '.map-layer-controls|先看清设施|打开设施点位。其他图层遮挡时可以暂时取消勾选，调整好后点下一步。',
 ...(user?['@地图报修|开始选点|点击地图报修，待地图进入选点模式。','.gis-map|点故障所在位置|滚轮放大地图，点一下设施附近。出现附近设施列表后继续。','.nearby-list button|选择附近设施|按名称和距离选择正确设施。进入报修表单后检查校区和设施，再填写故障分类、时间和描述。没有匹配时改用文字位置上报。']:
 ['.gis-map|查看点位|点击地图标记查看详情。设施是蓝色圆点，已派单是黄色菱形。只查看时不需要修改任何内容。']))
 add(admin?'/admin/facilities':user?'/user/facilities':home+'/public-facilities',tools,admin?'查找和维护设施档案':'查找公开设施',
 '[data-guide-field=query],.filters input[type=search]|输入关键词|输入设施编号，或名称中最有辨识度的几个字。先不用填写所有条件。',
 '.filters select|缩小查询范围|按需要选择分类和校区。已知准确编号时可保留全部，完成后点下一步。',
 '@查询|显示匹配设施|点击查询。没有记录时可重置筛选，检查名称是否正确。',
 'tbody tr td:first-child|核对设施编号|同名设备可能有多台，请同时核对位置和所属校区。',
 ...(admin?['.asset-actions summary|展开管理设施|在正确的那一行点击管理设施，展开操作菜单。','@编辑档案|编辑原有信息|点击编辑档案。更换实物、移动位置或停用时应使用对应的专门入口。','dialog [data-guide-field=form-name]|修改名称|检查名称是否准确，不需要改名可跳过。','dialog [data-guide-field=form-department]|核对责任部门|填入负责后续维护的单位。','dialog [data-guide-field=form-reason]|写明修改原因|说明哪些资料有变化，以及修改依据。','@提交设施操作|确认保存|保存后可在历史记录查看变更。']:['@重置筛选|开始下一次查询|确认找到目标后记下编号，点击重置筛选即可查其他设备。']))
 add((user?'/user':home)+'/notifications',tools,'查找消息和待办','.toolbar input[type=search]|查找消息|输入关键字或对象编号，也可以选择消息分类。','.toolbar select|选择分类|按工单进度、系统消息等类别缩小结果范围。','.toolbar input[type=checkbox]|只看未读|勾选后查看未读消息。标记已读不会处理对应任务。','@跳转查看|打开相关业务|点击消息旁的跳转查看，返回后继续浏览其他消息。')
 add(home+'/profile',mine,'修改姓名和密码','input[autocomplete=name]|修改姓名|填写显示姓名并保存，登录账号可在左侧单独修改。','@保存姓名|确认姓名|如果只修改姓名，点击保存姓名即可结束引导。只改密码请直接下一步。','@修改密码|展开修改密码|点击修改密码后再填写，切勿向他人提供密码。','.editor .password-field:first-of-type input|验证本人|输入当前密码。','.editor input[pattern]|核对动态码|如已启用动态验证，填写验证器中的六位数字。','[data-new] input,input[data-new]|设置新密码|使用至少 12 位与当前密码不同的新密码。','[data-confirm] input,input[data-confirm]|重复新密码|两次输入须完全一致。','@保存新密码|保存并重新登录|确认后所有设备需要重新登录。')
 add(home,tools,'使用工作台和待办','@我的待办|优先处理待办|有待办时点击对应数量，进入已筛选的列表。没有待办时可使用上方快捷入口。','.home-links|使用常用入口|按当前职责进入工作页面。点击页面左上角返回，可回到来源页。','.campus-aerial|打开地图|点击航拍图进入校园地图，在地图中查看设施和可用图层。')
 if(tech||home==='/acceptor')add(home+'/profile',mine,'调整服务区域','.areas h2,.areas h3|查看当前范围|查看已勾选校区。仍有负责中的任务时，部分校区不可取消。','.area-grid|调整校区|勾选可接单校区，取消不再服务的校区。至少保留一个。','@保存服务区域|保存调整|确认后立即生效，无需管理员审批。')
 if(admin)add('/admin/predictions',tools,'发起一次预测','.run-form label:first-child select|选择预测类型|想看单台设施风险就选设施风险评分，想看校区变化就选区域趋势预测。','.run-form label:nth-child(2) select|指定范围|选择全校或指定区域、设施分类。','.run-form label:nth-child(3) select|确认对象|选择具体校区或设施类别，全校范围直接下一步。','.run-form input[type=datetime-local]|核对截止时间|留空使用系统默认时间。','.run-form input[type=checkbox]|选择运行方式|仅试算时勾选模拟运行。','@提交预测任务|确认提交|正式运行会产生业务结果。提交后在批次列表查看运行状态。')
 if(user)add('/user/reports','日常任务','暂存和恢复报修草稿',
  "[data-guide-field=form-regionId]|先选校区|选择故障所在校区。还不确定具体设施时，先把地点和现象记下来。",
  "[data-guide-field=form-description]|记下现场情况|例如“图书馆南门第二盏灯闪烁”。草稿不会通知管理员。",
  "@暂存草稿|暂时离开|点击暂存草稿。不要刷新浏览器或退出账号，照片稍后需要重新选择。",
  "@恢复草稿|继续填写|回到上报页后点恢复草稿。没有这个按钮时请先确认之前是否暂存成功。",
  "input[type=file]|重新添加照片|选择现场照片。核对位置、分类和时间后，再按“上报一处故障”教程完成提交。")
 if(user)add('/user/reports','日常任务','查进度与补充说明',
  "[data-guide-field=query]|找到我的报告|输入报告编号或故障关键词，例如“路灯”。不知道编号可留空。",
  "@查询|获取结果|点击查询。没找到时先重置筛选，检查校区和状态。",
  "@查看详情|对照位置和时间|找到自己提交的那一行，点右侧查看详情。不要重复上报同一处故障。",
  "@关联工单进度|查看维修进度|已建单时这里会显示工单编号和状态。未建单时先看报告审核状态。",
  "[data-guide-field=supplementText]|补充新情况|填写新发现，例如“雨后再次出现积水”。已结束或不允许补充的报告不会显示输入框。",
  "@追加说明|发送补充|点击追加说明。看到新内容出现在补充记录后，无需再次提交。")
 if(user)add('/user/requests','我的账号','申请新的岗位',
  ".application|先看是否已申请|已有待审批记录时，直接查看下方进度。需要补充时按审核意见修改。",
  "[data-guide-field=role]|选岗位|负责现场维修选维修人员，负责核查结果选验收人员。按自己的实际职责选择。",
  ".area-options|选服务校区|勾选自己可以负责的校区。可以选多个，全部选好后点下一步。",
  ".application textarea|说明申请原因|写明所在单位、负责工作和相关经历，例如“负责北校区照明设备日常检修”。",
  "@提交申请|提交给核心管理员|核对岗位和校区后再提交。之后回到本页查看审批意见，提交不代表已获得权限。")
 if(tech)add('/technician/assignments','日常任务','确认接单',
  "@刷新|先更新派单列表|没有待接任务时无需操作。可点下一步了解接单方法。",
  "[data-guide-field=query]|找到指定工单|输入工单号或设施名称。检查故障地点、优先级和接单期限。",
  "[data-tip=accept]|接受任务|确定能按时到场再点该工单的接单按钮。无法处理时改看“拒绝派单”教程。",
  "@进入维修工作台|开始处理|从维修工作台选择刚接收的工单，再按“到场、维修与提交结果”教程操作。")
 if(tech)add('/technician/assignments','日常任务','拒绝派单',
  "[data-guide-field=query]|先缩小范围|输入完整工单号，确认列表里是你无法处理的那一单。",
  "[data-guide-field=reasons]|写清原因|在对应卡片中说明具体困难，例如“另有紧急任务，今天无法按时到场”。",
  "@拒绝派单|退回管理员|核对原因和工单号后点同一卡片的拒绝派单。管理员需要重新安排人员。")
 if(tech)add('/technician/repairs','日常任务','到场、维修与提交结果',
  "[data-guide-field=selectedWorkOrderId]|选择本次维修任务|展开下拉框，按工单号选中任务。返修时先阅读上次验收不通过的原因。",
  "@开始维修|开始本轮维修|到准备开始工作时再点击。已经创建维修轮次时，直接下一步。",
  "[data-guide-field=arrivalExplanation]|填写到场说明|实际到达后，写明位置和现场情况，例如“已到图书馆东门，确认第二盏灯不亮”。",
  "[aria-label=到场现场照片]|上传到场照片|选择能看清设施和周边位置的现场照片，等待上传成功。",
  "@手动确认到场|确认已到现场|查看上传结果，确认地点正确再点击。已经确认过可跳过。",
  ".safety-item|逐项检查安全|从上到下查看每一项，按照实际情况选择结果。需要说明时填写原因，全部核对后再点下一步。",
  "@提交安全检查|先看检查结果|点击提交。未通过时先暂停维修、排除隐患并重新检查。通过后才能继续记录。",
  "[data-guide-field=recordForm-recordType]|选择记录类型|记录检查情况选现场检查，填写实测数据选测量记录。改错请另看“更正本轮维修记录”。",
  "[data-guide-field=recordForm-content]|记录处理过程|写下发现的问题、实际采取的措施或测量结果，便于验收人员复核。",
  "@追加记录|保存本条记录|点击追加记录，再检查记录是否出现在本轮维修过程中。",
  "[aria-label=维修后图片]|上传维修完成照片|选择修复后能看清结果的照片。等待上传成功，不能用到场照片替代。",
  "[data-guide-field=submission-diagnosis]|写故障诊断|说明故障发生在什么部位、查到了什么原因。",
  "[data-guide-field=submission-actionTaken]|写处理措施|按实际操作填写维修步骤，说明更换了什么或调整了哪里。",
  "[data-guide-field=submission-resultSummary]|说明复测结果|例如“修复后连续开关三次，照明正常”。有遗留问题请如实说明。",
  "@提交维修结果|交给验收人员|确认检查通过、图片上传成功、三项文字填好后点击。状态变为待验收后，无需再次提交。")
 if(home==='/acceptor')add('/acceptor/work-orders','日常任务','完成验收或退回返修',
  "[data-guide-field=queryText]|搜索待验收工单|输入工单编号或设施名称。下方待维修完成的任务现在还不能验收。",
  "[data-tip=inspect]|打开待验收记录|在待验收列表中点击对应工单，确认设施、校区和维修轮次。",
  "@维修结果|核对修复情况|对照故障描述，阅读维修诊断、处理措施和复测结果，再核实现场情况。",
  "@维修证据|查看图片|对照到场和维修后的照片，确认拍摄的是同一处设施。",
  "@维修过程与安全记录|检查过程记录|核对维修时间、现场记录和安全检查结果。材料不足时不要直接通过。",
  ".acceptance-check|逐项作出判断|逐项选择通过、未通过或不适用。未通过和不适用要写原因。关键项不能跳过，全部完成后点下一步。",
  "[data-guide-field=opinion]|填写验收意见|写清核验方式与实际结果，例如“现场复测，灯具连续工作正常”。有问题要写出具体位置。",
  "[data-guide-field=rejectionReason]|仅返修时填写|选了未通过才会出现。写明还需处理的问题和复验要求。全部通过可跳过这步。",
  "@验收通过并关闭工单,@验收不通过|只选一个处理结果|确认合格再点击通过并结单。仍有问题则点退回返修，等重新提交后再验收。仅学习请点结束引导。")
 if(admin)add('/admin/fault-reports','日常任务','审核报告与创建工单',
  "[data-guide-field=filterStatus]|筛选报告|选择待审核与核实或对应状态。已关联、已建单的报告只供查询。",
  "[data-guide-field=query]|输入查询条件|输入报告编号或故障关键词。没有特定目标可直接下一步。",
  "@查询|查询报告|点击查询。没有结果时检查筛选状态、校区和账号的负责范围。",
  "@查看详情|打开对应报告|核对报告编号、位置、描述和照片。若状态不合适，回到上一步重新选择。",
  "[data-guide-field=reviewDecision]|选择审核动作|选择开始审核。若当前只能核实设施，请先按“核实上报设施”操作。已经在审核中的报告跳到优先级。",
  "[data-guide-field=reviewReason]|核实预填原因|确认文字符合本次实际情况，必要时改成自己的审核依据。",
  "@提交审核操作|开始审核|点击后确认状态已更新。对照候选工单的位置、时间和故障现象。已有相同故障请改用关联教程。",
  "[data-guide-field=createOrderPriority]|确定处理顺序|查看严重程度建议，结合安全风险和影响范围选择优先级。紧急程度由管理员核定。",
  "[data-guide-field=createOrderReason]|说明为什么要新建|例如“同一路段但故障设施不同，需单独维修”。不要直接填写数字占位。",
  "@创建工单并选择|创建后进入派单|确认不是重复故障后点击。记下新工单编号，再查看“选择维修人员并派单”教程。")
 if(admin)add('/admin/fault-reports','日常任务','核实上报设施',
  "[data-guide-field=filterStatus]|筛选报告|选择待审核与核实或对应状态。已关联、已建单的报告只供查询。",
  "[data-guide-field=query]|输入查询条件|输入报告编号或故障关键词。没有特定目标可直接下一步。",
  "@查询|查询报告|点击查询。没有结果时检查筛选状态、校区和账号的负责范围。",
  "@查看详情|打开对应报告|核对报告编号、位置、描述和照片。若状态不合适，回到上一步重新选择。",
  "[data-guide-field=reviewDecision]|选择核实设施|仅待核实的报告提供此操作。对照现场照片、设施种类和文字位置。",
  "[data-guide-field=verifiedFacilityId]|选择实际设施|选择同校区同类型的正确设施。没有匹配时先核查设施档案，不要随意指定。",
  "[data-guide-field=reviewReason]|填写核实依据|说明依据哪个位置、编号或现场特征确认。",
  "@提交审核操作|提交核实|等状态变为待审核后，继续审核并判断是否已有工单。")
 if(admin)add('/admin/fault-reports','日常任务','关联已有工单',
  "[data-guide-field=filterStatus]|筛选报告|选择待审核与核实或对应状态。已关联、已建单的报告只供查询。",
  "[data-guide-field=query]|输入查询条件|输入报告编号或故障关键词。没有特定目标可直接下一步。",
  "@查询|查询报告|点击查询。没有结果时检查筛选状态、校区和账号的负责范围。",
  "@查看详情|打开对应报告|核对报告编号、位置、描述和照片。若状态不合适，回到上一步重新选择。",
  "[data-guide-field=selectedExistingWorkOrder]|对照已有工单|选择审核中的报告。只有同一设施、同一处故障才选择对应活动工单。没有候选时不要随意关联。",
  "[data-guide-field=linkReason]|写关联依据|例如“设施编号和破损位置均一致，已安排维修”。不要只写“重复”。",
  "@确认关联已有工单|确认关联|点击后检查关联工单编号。关联不会另建维修任务。",
  "@去工单管理|打开对应工单|点击进入工单管理，核对关联报告和维修进度。")
 if(admin)add('/admin/fault-reports','日常任务','驳回故障报告',
  "[data-guide-field=filterStatus]|筛选报告|选择待审核与核实或对应状态。已关联、已建单的报告只供查询。",
  "[data-guide-field=query]|输入查询条件|输入报告编号或故障关键词。没有特定目标可直接下一步。",
  "@查询|查询报告|点击查询。没有结果时检查筛选状态、校区和账号的负责范围。",
  "@查看详情|打开对应报告|核对报告编号、位置、描述和照片。若状态不合适，回到上一步重新选择。",
  "[data-guide-field=reviewDecision]|选择驳回|先确认报告确实不符合受理条件。相同故障已有工单时优先关联。",
  "[data-guide-field=reviewReason]|写审核依据|根据实际发现修改预填原因。",
  "[data-guide-field=internalNote]|补充内部说明|只供管理员查看，不需要补充时可直接跳过。",
  "[data-guide-field=publicRejectReason]|写给上报人|说明哪里不清楚、下次需要补充什么，不要写内部人员信息。",
  "@提交审核操作|确认驳回|提交后检查状态是否已驳回。仅学习时不要点击业务按钮。")
 if(admin)add('/admin/work-orders','日常任务','选择维修人员并派单',
  "[data-guide-field=query]|找到工单|输入完整工单号。没有编号可按校区和状态缩小范围。",
  "@查询|执行查询|检查列表中的工单编号和设施名称。结果为空时先检查原来的筛选条件。",
  "@查看详情|核实工单|点击对应行的查看详情。核对区域、故障描述和当前处理状态。",
  "@派单管理|查看派单条件|选择待派单工单的派单管理标签。先看必需资质。没有候选时检查人员服务区域和有效资质。",
  "[data-tip=dispatch] tbody button|选维修人员|对比符合条件人员的活动工单数。点击合适人选旁的选择按钮，确认显示已选择。",
  "[data-guide-field=assignmentMode]|选择派单方式|一般选普通派单。强制派单仍需对方确认，不能代替接单。",
  "[data-guide-field=assignmentNote]|写给维修人员|例如“请从东门进入，联系现场值班室”。无补充要求可跳过。",
  "@创建派单|发送任务|检查人员和地点再提交。已派单表示等待接单，可在派单尝试历史查看结果。")
 if(admin)add('/admin/work-orders','日常任务','撤销改派或安排返修',
  "[data-guide-field=query]|找到工单|输入完整工单号。没有编号可按校区和状态缩小范围。",
  "@查询|执行查询|检查列表中的工单编号和设施名称。结果为空时先检查原来的筛选条件。",
  "@查看详情|核实工单|点击对应行的查看详情。核对区域、故障描述和当前处理状态。",
  "@派单管理|检查当前指派|找到已派单或返修中的工单，先看上次处理情况和返修原因。",
  "[data-tip=dispatch] tbody button|选本轮负责人|改派时选择新的合适人员。返修时根据问题选择本轮实际负责人。",
  "[data-guide-field=assignmentMode]|确认派单方式|先考虑普通派单，按实际情况决定是否需要强制派单。",
  "[data-guide-field=assignmentReason]|写明变更原因|改派说明原人员为什么无法继续，返修说明上次哪些问题未解决。",
  "@撤销当前派单,@创建返修派单|确认本轮指派|只点击当前状态下显示的操作。提交后查看历史中的新一轮记录。")
 if(admin)add('/admin/work-orders','日常任务','调整工单优先级',
  "[data-guide-field=query]|找到工单|输入完整工单号。没有编号可按校区和状态缩小范围。",
  "@查询|执行查询|检查列表中的工单编号和设施名称。结果为空时先检查原来的筛选条件。",
  "@查看详情|核实工单|点击对应行的查看详情。核对区域、故障描述和当前处理状态。",
  "@优先级调整|查看原优先级|比较当前优先级与现场影响。已结束工单可能不再允许调整。",
  "[data-guide-field=nextPriority]|选择新优先级|选择与当前实际影响相符的级别。与原级别相同时无需保存。",
  "[data-guide-field=priorityReason]|说明变化|填写新发现及影响，例如“积水已蔓延至主要通道”。",
  "@保存优先级调整|保存并核对|核对新等级和原因后保存，在调整历史中查看本次记录。")
 if(admin)add('/admin/acceptance','日常任务','指派验收与改派',
  "[data-guide-field=selectedState]|选择任务范围|维修完成后选择待验收的指派与改派。申请或审批终止时选择特殊终止。",
  "[data-guide-field=queryText]|查找指定任务|输入工单号或设施名称，留空显示该范围内全部任务。",
  "@查询|更新列表|点击查询，再检查左侧记录的工单号和状态。",
  "[data-tip=order]|选中任务|点击左侧对应卡片，在右侧核对设施、状态和当前负责人。",
  "[data-tip=assign] tbody button|选择验收人员|只会出现负责该区域的合适人员。比较待验收量，点击合适人员旁的选择按钮。",
  "[data-guide-field=assignmentReason]|改派时填写|核对预填依据或写明更换原因。首次指派没有此输入框时直接继续。",
  "@指派验收人员,@改派验收人员|确认负责人|点击后核对当前负责人的姓名。指派完成后由验收人员实际检查。")
 if(admin)add('/admin/acceptance','日常任务','申请特殊终止',
  "[data-guide-field=selectedState]|选择任务范围|维修完成后选择待验收的指派与改派。申请或审批终止时选择特殊终止。",
  "[data-guide-field=queryText]|查找指定任务|输入工单号或设施名称，留空显示该范围内全部任务。",
  "@查询|更新列表|点击查询，再检查左侧记录的工单号和状态。",
  "[data-tip=order]|选中任务|点击左侧对应卡片，在右侧核对设施、状态和当前负责人。",
  "[data-guide-field=terminationReason]|说明为什么无法继续|只在不能按正常流程完成时申请。写明原因与已采取的措施。没有申请入口时先核对工单状态。",
  "[data-guide-field=terminationEvidence]|列出可以复核的证据|说明现场核查情况、相关记录及证明所在位置。",
  "@提交特殊终止申请|交给审批人|再次核对工单号。提交申请不等于已终止，随后在该单查看审批结果。")
 if(admin)add('/admin/acceptance','日常任务','审批特殊终止',
  "[data-guide-field=selectedState]|选择任务范围|维修完成后选择待验收的指派与改派。申请或审批终止时选择特殊终止。",
  "[data-guide-field=queryText]|查找指定任务|输入工单号或设施名称，留空显示该范围内全部任务。",
  "@查询|更新列表|点击查询，再检查左侧记录的工单号和状态。",
  "[data-tip=order]|选中任务|点击左侧对应卡片，在右侧核对设施、状态和当前负责人。",
  "[data-guide-field=decisionReason]|填写审批意见|查看申请人、原因和证据。核实后记录依据。无审批资格或没有待审申请时无法操作。",
  "@批准终止,@拒绝申请|选择一种决定|证据充分且符合条件才批准。需要继续处理时选择拒绝并说明原因。只学习时点结束引导。")
 if(admin)add('/admin/users','人员与授权','创建用户',
  "@创建用户|打开创建窗口|先确认人员没有现成账号，再点右上角创建用户。",
  "[data-guide-field=form-username]|设置登录账号|使用 4 至 20 位字母、数字或下划线。账号不可重复。",
  "[data-guide-field=form-displayName]|填写显示名称|填写便于同事识别的姓名，显示名称和登录账号可以不同。",
  "[data-guide-field=form-email]|填邮箱|有需要时填有效邮箱。没有可跳过。",
  "[data-guide-field=form-phone]|填手机号|核对号码归属，避免误填同事的信息。非必填可跳过。",
  "[data-guide-field=form-password]|设置初始密码|按页面要求填写至少 12 位密码。不要把密码写入备注或审核意见。",
  "[data-guide-field=form-roleCode]|选目标岗位|普通报修选择师生用户，现场维修和专业验收各有独立岗位。",
  "dialog fieldset:has([data-guide-field=form-regions])|选择负责区域|非师生用户至少勾选一个区域。可以多选，完成后点下一步。",
  "dialog fieldset:has([data-guide-field=form-permissions])|设置管理权限|仅业务管理员需要。按职责选择权限，确认每一项确有需要。其他角色跳过。",
  "@提交操作|创建账号|保存后按选择的角色查询，核对新账号和服务范围。")
 if(admin)add('/admin/users','人员与授权','变更用户角色',
  "[data-guide-field=roleFilter]|先找原角色|按对方现在的岗位筛选，再核对账号、姓名和编号。",
  "@角色变更|打开目标人员|在正确的那一行点角色变更。角色将被替换，请先核对原岗位任务。",
  "[data-guide-field=form-roleCode]|选目标岗位|普通报修选择师生用户，现场维修和专业验收各有独立岗位。",
  "dialog fieldset:has([data-guide-field=form-regions])|选择负责区域|非师生用户至少勾选一个区域。可以多选，完成后点下一步。",
  "dialog fieldset:has([data-guide-field=form-permissions])|设置管理权限|仅业务管理员需要。按职责选择权限，确认每一项确有需要。其他角色跳过。",
  "[data-guide-field=form-reason]|说明调岗依据|写明调岗原因和新的职责范围。",
  "[data-guide-field=form-confirmed]|最后复核|确认目标人员、角色和区域均正确才勾选。",
  "@提交操作|保存变更|提醒对方重新登录，再检查新角色下的菜单。")
 if(core)add('/admin/users','人员与授权','重置其他用户的密码',
  "[data-guide-field=roleFilter]|先定位人员|筛选对方的角色，核对姓名和登录账号。修改自己的密码请前往个人中心。",
  "@重置密码|选择目标账号|核实申请人身份，再点击对应行的重置密码。再次核对弹窗标题中的账号。",
  "[data-guide-field=replacement]|设置对方的新密码|至少 12 位，最多 72 字节。请通过安全渠道单独告知本人。",
  "[data-guide-field=own]|验证你的身份|输入你自己的核心管理员密码，不要向对方索取密码。",
  "[data-guide-field=otp]|输入动态码|在自己的验证器中找到本平台的六位数字，在有效期内输入。",
  "@确认重置|确认重置密码|所有旧会话会失效。提醒对方使用新密码登录并及时修改。")
 if(core)add('/admin/users','人员与授权','管理员丢失验证器',
  "[data-guide-field=roleFilter]|找到管理员|选择业务管理员。先核实本人身份和设备丢失情况，不能仅凭口头请求重置。",
  "@重置验证器|核对解除对象|在目标管理员一行点击重置验证器，核对弹窗标题中的账号。这不会修改密码。",
  "[data-guide-field=own]|验证你的身份|输入你自己的核心管理员密码，不要向对方索取密码。",
  "[data-guide-field=otp]|输入动态码|在自己的验证器中找到本平台的六位数字，在有效期内输入。",
  "@确认重置|解除旧绑定|点击后旧会话失效。提醒对方重新登录，并按提示绑定新验证器。")
 if(core)add('/admin/invite','人员与授权','管理注册推荐码',
  ".invite-code|查看已有推荐码|已有推荐码时点显示，查看后再次隐藏。首次未生成可跳过。只发给允许注册的人员。",
  "[data-guide-field=password]|输入自己的管理员密码|仅在需要重新生成、暂停或恢复注册时进行验证。只查看现有码无需修改。",
  "[data-guide-field=code]|输入六位动态码|打开已绑定的验证器，输入当前显示的六位数字。",
  "@生成推荐码,@重新生成,@暂停注册,@恢复注册|只选所需操作|生成新码会立即使旧码失效。临时停止注册请点暂停，要重新开放请点恢复。已注册账号不受影响。")
 if(core)add('/admin/requests','人员与授权','审批角色申请',
  "[data-guide-field=state]|显示待审批|在状态栏选待审批。没有结果时可切换到全部状态查看历史。",
  "[data-guide-field=query]|按人员缩小范围|输入账号或姓名。留空可查看全部匹配申请。",
  "@查看详情|核对申请人|在申请人所在行点击查看详情。核对当前身份、岗位和申请理由。",
  ".region-choice|复核每个校区|只保留对方实际负责的校区。可勾选多个，完成后点下一步。",
  "dialog textarea|填写审批意见|通过时说明核实依据。缺材料时写清还需要什么，驳回时说明具体原因。",
  ".review-actions|选择处理结果|只选一项。需调查时先转审核中，缺材料时退回补充。确认通过会实际变更岗位。")
 if(admin)add('/admin/technician-qualifications','人员与授权','设置维修资质要求',
  "[data-guide-field=selectedGlobalVersion]|选故障分类版本|核对故障名称和版本。修改前确认这一类维修实际需要哪些能力。",
  "[data-guide-field=requirementLevels]|设置每项要求|按行选择。缺少必需资质就不能派单，优先资质只影响推荐。逐项检查后点下一步。",
  "[data-guide-field=requirementReason]|记录调整理由|例如“照明回路检修需具备对应检修能力”。取消要求也要写明依据。",
  "@保存并发布要求|发布新要求|核实选择后再点。发布后请在新工单中检查派单条件。")
 if(admin)add('/admin/technician-qualifications/pending','人员与授权','审核维修资质',
  "table thead|认识审核列表|已进入待审核资质页。先看表头，确认人员、资质项目和适用区域。没有待审申请时无需操作。",
  "tbody tr td:first-child|核实对应人员|核对姓名和编号，避免同名误审。再查看同一行的证书、有效期和证明信息。",
  "[data-guide-field=reviewReasons]|填核验依据|在对应申请的输入框写明核验方式和结论。证据不足时明确需要补交的材料。",
  "@核验通过,@驳回|在同一行作出决定|材料符合要求才点核验通过。需要退回时点驳回。通过后可到维修人员有效资质页查看。")
 if(admin)add('/admin/technician-qualifications/verified','人员与授权','维护维修人员有效资质',
  "@添加资质|开始录入|新资质请点添加资质，已有资质无需重复添加。",
  "[data-guide-field=person]|选择人员|按姓名和编号确认目标维修人员。",
  "[data-guide-field=area]|选择服务区域|选择资质适用的校区。缺少目标校区时先检查人员的服务区域。",
  "[data-guide-field=skill]|指定资质|选择对应技能或证书，确认与证明文件一致。",
  "[data-guide-field=number]|填写证书编号|按原件录入，不适用时按页面要求留空。",
  "[data-guide-field=until]|选择截止日期|以证书标注的到期日为准。长期有效且允许留空时可跳过。",
  "[data-guide-field=reason]|填写核验依据|记录核对了哪些证明及核验结果。",
  "@确认添加|保存资质|提交后回到列表，按姓名查询，复核校区和有效期。")
 if(admin)add('/admin/technician-qualifications/verified','人员与授权','撤销失效资质',
  "@编辑|找到目标维修人员|核对姓名和校区后，点对应行的编辑。",
  "@撤销|选中失效项目|在编辑窗口中核对资质名称和区域，点击该项旁的撤销。",
  "[data-guide-field=reason]|说明原因|写明证书失效或授权调整的具体依据。",
  "@确认撤销|确认影响|撤销可能影响后续派单资格。确认无误后再点击。")
 if(admin)add('/admin/facilities/imports','查询与管理','批量导入设施',
  "@下载 Excel 模板|下载空表|用页面提供的模板填写，一行一台设施。保留表头和工作表结构。",
  "input[type=file]|选择填写好的文件|选择保存好的表格，确认文件名无误。",
  "@上传并暂存|暂存本批|点击上传。此时还没有正式创建设施。",
  "@执行预校验|检查错误|查看校验结果。如有阻断错误，按行号修正文件后重新上传，不能强行导入。",
  "[data-guide-field=reason]|说明导入来源|写清数据来自哪次盘点、覆盖哪些区域。",
  "[data-guide-field=warningsAccepted]|核对警告|仅有警告时才会出现。逐条核实后勾选；无警告直接下一步。",
  "[data-guide-field=confirmed]|确认批次|核对设施数量，确保没有导入过相同批次，再勾选确认。",
  "@确认整批导入|正式写入|成功后进入设施档案，抽查编号、校区和位置。仅学习请点结束引导。")
 if(admin)add('/admin/facilities','查询与管理','新增设施档案',
  "@新增设施|打开空白档案|先按名称查询，确认档案中没有这台设施，再点击新增设施。",
  "[data-guide-field=form-name]|写名称|使用便于现场识别的名称，例如“图书馆东门路灯 02”。",
  "[data-guide-field=form-categoryId]|选设施分类|选择设施本身的类型，例如路灯。这里不填写故障原因。",
  "[data-guide-field=form-installedOn]|核对安装日期|按安装记录填写，未知可跳过。",
  "[data-guide-field=form-department]|填责任部门|写实际负责维护的单位名称。",
  "[data-guide-field=form-publicVisible]|选择是否公开|勾选后供普通用户查找。按管理要求选择，保持原值可直接下一步。",
  "[data-guide-field=form-regionId]|选所属校区|根据安装位置选择管理区域。",
  "[data-guide-field=form-locationText]|描述位置|写清楼栋、方向和附近标志，方便维修人员找到。",
  "[data-guide-field=form-longitude]|选填经度|有实测坐标才填写。没有数据可跳过坐标步骤，后续再补录。",
  "[data-guide-field=form-latitude]|选填纬度|和经度成对录入，不要交换顺序。",
  "[data-guide-field=form-source]|说明坐标来源|例如现场采集。没有坐标时无需填写。",
  "[data-guide-field=form-collectedAt]|选择采集时间|填实际测量时间。未采集时跳过。",
  "[data-guide-field=form-accuracy]|记录精度|如有误差说明，请按测量记录填写。",
  "[data-guide-field=form-verified]|核实点位|只有核实位置无误且在所属区域边界内才勾选。",
  "[data-guide-field=form-reason]|写新增依据|例如“本月东门照明改造新增设备”。",
  "@提交设施操作|保存后查找|点击提交。回到设施档案，按名称查找并记下设施编号。")
 if(admin)add('/admin/facilities','查询与管理','停用或恢复设施',
  "[data-guide-field=query]|定位设施|输入完整编号，避免误改同名设备。",
  "@查询|核实结果|对照列表中的校区、名称和当前状态。",
  ".asset-actions summary|展开管理设施|在目标行点击管理设施。",
  "@状态变更|打开状态窗口|找到目标行再点击。没有按钮时检查权限或设施是否已更换。",
  "[data-guide-field=form-status]|选择目标状态|暂时不能使用选停用，重新投入使用选恢复在用。",
  "[data-guide-field=form-reason]|填写原因|说明现场依据和变动原因。",
  "[data-guide-field=form-confirmed]|复核编号|核对目标和状态后勾选确认。",
  "@提交设施操作|提交后核查|点击提交，再通过历史记录检查这次变更。")
 if(admin)add('/admin/regions','查询与管理','维护区域与设施分类',
  "@新增区域,@新增分类|先决定要添加什么|新校区或下属地块点新增区域，设备种类点新增分类。一次只选一个。",
  "[data-guide-field=form-code]|设置唯一编码|按输入框要求填写编码，先与现有目录对照，避免重复。",
  "[data-guide-field=form-parent]|选上级|新区域选择其所属范围。没有上级的顶层设施分类按页面提示留空。",
  "[data-guide-field=form-name]|填写名称|输入界面中要显示的名称，例如“室外照明”。",
  "[data-guide-field=form-reason]|说明新增依据|记录新增目的和适用范围。",
  "@提交目录操作|保存目录|提交后在对应目录确认层级和名称。")
 if(admin)add('/admin/fault-categories','查询与管理','管理故障分类',
  "@新增全局分类|添加全局故障类型|检查现有分类是否包含同一故障。只有缺少对应类型时才新增。",
  "[data-guide-field=form-code]|输入分类编码|以大写字母开头，后续使用大写字母、数字或下划线，共 2 至 64 位。",
  "[data-guide-field=form-parentId]|选择上级分类|例如路灯故障可归入照明问题。顶层按页面要求留空。",
  "[data-guide-field=form-name]|输入具体故障名称|例如“灯具间歇闪烁”，便于上报人按现象选择。",
  "[data-guide-field=form-severityReference]|填写严重程度|按通常影响范围填写，供管理员建单时参考。",
  "[data-guide-field=form-reason]|填写调整原因|写明新增这个故障类型的依据。",
  "@提交分类变更|保存后复核|点击后在全局分类中检查名称和版本。")
 add(home+'/profile','我的账号','修改登录账号',
  "@修改登录账号|先确认当前账号|核对用户编号和现在使用的账号。只想改显示姓名请用“修改姓名和密码”教程。",
  "[data-guide-field=account]|填新账号|输入 4 至 20 位数字、英文字母或下划线，不能和已有账号重复。",
  "@下一步|检查新账号|点击页面表单中的下一步进入身份验证。若提示重复，换一个账号。",
  "[data-guide-field=pass]|输入当前密码|填写自己现在使用的登录密码。",
  "[data-guide-field=code]|管理员核对动态码|仅管理员需要填写验证器中的六位数字。其他人跳过。",
  "@确认修改|保存新账号|提交后所有设备要重新登录，请事先记住新账号。")
 if(tech||home==='/acceptor')add(home+'/history','查询与管理',tech?'查询维修历史':'查询验收历史',
  "table thead|先看表头|根据时间和工单编号找到自己处理过的任务。没有历史时可直接结束。",
  "@查看详情|打开记录|点击对应行的查看详情，检查工单编号是否正确。",
  "dialog .editor p|回看处理情况|核对记录说明和处理结果。需要处理新任务时请返回待办列表。",
  "@关闭|返回历史|关闭后可继续查看其他记录。")
 if(user)add('/user/reports',work,'找不到设施时怎样报修',
 '[data-field=regionId]|先确定校区|选择故障实际发生的校区。不要随意选一台别的设施。',
 'input[value=location]|改用位置描述|勾选暂时无法定位具体设施。已经选中时点下一步。',
 '[data-field=facilityCategoryId]|选择设施类型|例如路灯、路面或排水口。选择最接近的一类。',
 '[data-field=locationText]|写出别人能找到的地点|例如“第三教学楼南门向东约十米，靠停车棚一侧”。',
 '[data-field=categoryVersionId]|选择故障|按现场看到的现象选择分类。',
 '[data-field=observedAt]|核对时间|填写发现故障的实际时间。',
 '[data-field=description]|补充现象|描述故障范围及影响，不要只写“坏了”。',
 'input[type=file]|选照片|如有现场照片，优先上传能看清周围标志的全景图。',
 '@提交故障报告|提交后等待核实|点击提交后到我的报告查看进度。管理员需要先核实具体设施。')
 if(admin)add('/admin/users',people,'停用或恢复账号',
 '[data-guide-field=roleFilter]|按角色查找|选择目标人员当前的角色，核对账号和编号。',
 '@停用,@启用,@恢复|检查操作对象|找到目标所在行，根据当前状态选择停用或恢复操作。',
 '[data-guide-field=form-reason]|写明原因|填写停用依据或恢复条件。变更会使原登录会话失效。',
 '[data-guide-field=form-confirmed]|确认对象|复核人员账号和操作方向后才勾选。',
 '@提交操作|提交状态变更|点击后检查列表中的账号状态。只学习时请点结束引导。')
 if(admin)add('/admin/facilities',tools,'变更设施位置',
 '[data-guide-field=query]|搜索原档案|输入设施编号，确认移动的是原来这台设备。','@查询|找到原位置|点击查询并核对旧位置。','.asset-actions summary|展开操作菜单|点击对应行的管理设施。','@位置变更|进入位置变更|确认窗口中的设备编号。',
 '[data-guide-field=form-regionId]|检查管理区域|如有跨区变更，选择正确区域。区域被锁定时按当前授权处理。',
 '[data-guide-field=form-locationText]|输入新地点|写明楼栋、楼层和附近标志。','[data-guide-field=form-longitude]|输入经度|使用新位置实测值。','[data-guide-field=form-latitude]|输入纬度|与上一步成对填写。','[data-guide-field=form-source]|填写来源|说明坐标来自何处。','[data-guide-field=form-collectedAt]|选择采集时间|按实际测量时间填写。','[data-guide-field=form-accuracy]|补充精度|记录可能的偏差。','[data-guide-field=form-verified]|检查坐标|确认区域正确且坐标已经核实才勾选。','[data-guide-field=form-reason]|写明迁移依据|说明为什么移动或纠正位置。','@提交设施操作|确认变更|核对原位置和新位置，保存后可到地图检查。')
 if(tech)add('/technician/repairs',work,'更正本轮维修记录',
 '[data-guide-field=selectedWorkOrderId]|选择维修中的工单|选择需要修正的这一轮任务。已提交的轮次不能在这里继续编辑。',
 '[data-guide-field=recordForm-recordType]|选择更正原记录|在记录类型中选择更正原记录，下方会出现两个新字段。',
 '[data-guide-field=recordForm-content]|写正确内容|例如“实际测量值为 12，单位为伏”。使用真实复核值。',
 '[data-correct-record]|选择写错的原记录|按原来的编号和记录类型选择，不能更正接单或开始维修记录。',
 '[data-correct-reason]|写更正原因|例如“复核时发现原记录单位填写错误”。',
 '@追加记录|保留更正依据|核对内容后追加。原记录会保留，请查看新增的更正记录。')
 const order=[work,people,tools,mine]
 const first=admin?'审核报告与创建工单':tech?'确认接单':user?'上报一处故障':'完成验收或退回返修'
 return list.sort((a,b)=>order.indexOf(a.group)-order.indexOf(b.group)||Number(b.title===first)-Number(a.title===first))
}
