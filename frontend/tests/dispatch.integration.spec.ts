import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: administrator dispatches a work order and technician refuses it in the browser', async ({ browser }) => {
  const adminUsername=process.env.BOOTSTRAP_ADMIN_USERNAME
  const adminPassword=process.env.BOOTSTRAP_ADMIN_PASSWORD
  const workOrderNo=process.env.D4_BROWSER_WORK_ORDER_NO
  const technicianUsername=process.env.D4_BROWSER_TECHNICIAN_USERNAME
  const technicianPassword=process.env.D4_BROWSER_TECHNICIAN_PASSWORD
  if(!adminUsername||!adminPassword||!workOrderNo||!technicianUsername||!technicianPassword)
    throw new Error('D4 real-browser dispatch fixture environment is required.')

  const adminContext=await browser.newContext()
  const adminPage=await adminContext.newPage()
  await login(adminPage,adminUsername,adminPassword)
  await expect(adminPage).toHaveURL(/\/admin$/)
  await adminPage.goto('/admin/work-orders')
  await expect(adminPage.getByRole('heading',{name:'工单管理'})).toBeVisible()
  await adminPage.getByLabel('工单编号 / 设施编号 / 描述').fill(workOrderNo)
  await adminPage.getByRole('button',{name:'查询'}).click()
  const row=adminPage.getByRole('row').filter({hasText:workOrderNo})
  await expect(row).toBeVisible()
  await row.getByRole('button',{name:'查看详情'}).click()
  await expect(adminPage.getByRole('heading',{name:new RegExp(workOrderNo)})).toBeVisible()
  await expect(adminPage.getByRole('heading',{name:'派单与维修人员确认'})).toBeVisible()
  await expect(adminPage.getByText(/当前版本尚未配置维修技能\/资质字典/)).toBeVisible()
  const technicianSelect=adminPage.getByLabel('维修人员')
  const technicianOption=technicianSelect.locator('option').filter({hasText:'D4 Technician one'})
  await expect(technicianOption).toHaveCount(1)
  const technicianId=await technicianOption.getAttribute('value')
  if(!technicianId)throw new Error('D4 technician candidate option has no value.')
  await technicianSelect.selectOption(technicianId)
  await adminPage.getByLabel('派单方式').selectOption('NORMAL')
  await adminPage.getByLabel('派单备注（可选）').fill('浏览器联调：请核对现场并确认是否接单。')
  await adminPage.getByRole('button',{name:'创建派单'}).click()
  await expect(adminPage.getByRole('status')).toContainText('普通派单已创建')
  await expect(adminPage.getByText(/指派给：D4 Technician one/)).toBeVisible()
  await expect(adminPage.getByText(/等待维修人员确认/)).toBeVisible()

  const technicianContext=await browser.newContext()
  const technicianPage=await technicianContext.newPage()
  await login(technicianPage,technicianUsername,technicianPassword)
  await expect(technicianPage).toHaveURL(/\/technician$/)
  await technicianPage.getByRole('link',{name:'我的派单',exact:true}).click()
  await expect(technicianPage.getByRole('heading',{name:'我的派单'})).toBeVisible()
  await expect(technicianPage.getByText(workOrderNo,{exact:true})).toBeVisible()
  await technicianPage.getByLabel('拒绝原因（选择拒绝时必填）').fill('浏览器联调：当前值班条件不满足该故障处理要求。')
  await technicianPage.getByRole('button',{name:'拒绝派单'}).click()
  await expect(technicianPage.getByRole('status')).toContainText('已拒绝派单')
  await expect(technicianPage.getByText('当前没有分配给你的有效派单。')).toBeVisible()
  await technicianPage.getByRole('link',{name:'消息中心',exact:true}).click()
  await expect(technicianPage.getByRole('heading',{name:'消息中心'})).toBeVisible()
  const technicianNotification=technicianPage.locator('.notification-card').filter({hasText:workOrderNo}).filter({
    has:technicianPage.getByRole('heading',{name:'收到新的维修派单'})
  })
  await expect(technicianNotification).toBeVisible()
  await technicianNotification.getByRole('button',{name:'标记已读'}).click()
  await expect(technicianPage.getByRole('status')).toContainText('已标记为已读')

  await adminPage.goto('/admin/notifications')
  await expect(adminPage.getByRole('heading',{name:'消息中心'})).toBeVisible()
  const adminNotification=adminPage.locator('.notification-card').filter({hasText:workOrderNo}).filter({
    has:adminPage.getByRole('heading',{name:'维修人员拒绝了派单'})
  })
  await expect(adminNotification).toBeVisible()
  await adminNotification.getByRole('button',{name:'标记已读'}).click()
  await expect(adminPage.getByRole('status')).toContainText('已标记为已读')
  await adminContext.close()
  await technicianContext.close()
})
