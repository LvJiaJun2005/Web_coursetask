export const taskLinks = {
  reports:{title:'待审核报告',path:'/admin/fault-reports?status=TODO'},
  orders:{title:'待派单与返修',path:'/admin/work-orders?status=TODO_DISPATCH'},
  acceptance:{title:'验收指派与终止审批',path:'/admin/acceptance?todo=1'},
  alerts:{title:'待处理预警',path:'/admin/alerts?todo=1'},
  requests:{title:'角色审批',path:'/admin/requests?todo=1'},
  skills:{title:'资质审核',path:'/admin/technician-qualifications/pending'},
  assignments:{title:'待接单',path:'/technician/assignments?todo=1'},
  repairs:{title:'待维修',path:'/technician/repairs?todo=1'},
  confirm:{title:'待验收',path:'/acceptor/work-orders'},
}
