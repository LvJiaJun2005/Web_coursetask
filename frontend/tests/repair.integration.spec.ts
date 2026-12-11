import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: technician records arrival, repair timeline, evidence and submits result in browser', async ({ page }) => {
  const username=process.env.D4_REPAIR_TECHNICIAN_USERNAME
  const password=process.env.D4_REPAIR_TECHNICIAN_PASSWORD
  const workOrderId=process.env.D4_REPAIR_BROWSER_WORK_ORDER_ID
  const imageBase64=process.env.D4_REPAIR_EVIDENCE_BASE64
  if(!username||!password||!workOrderId||!imageBase64)
    throw new Error('D4 repair browser test requires a technician, work order and image fixture.')

  await login(page,username,password)
  await expect(page).toHaveURL(/\\/technician$/)
  await page.goto('/technician/repairs?workOrderId='+encodeURIComponent(workOrderId))
  await expect(page.getByRole('heading',{name:'我的维修任务'})).toBeVisible()
  await expect(page.getByRole('heading',{name:new RegExp('WO-')})).toBeVisible()
  await expect(page.getByText('第 1 轮维修')).toBeVisible()

  await page.getByLabel('现场说明').fill('真实浏览器联调：维修人员已到达设施现场，完成现场位置和设备外观核对。')
  await page.getByRole('button',{name:'手动确认到场'}).click()
  await expect(page.getByRole('status')).toContainText('已记录手动到场确认')
  await expect(page.getByText('手动确认',{exact:false})).toBeVisible()

  await page.getByLabel('记录内容').fill('真实浏览器联调：检查线路连接和设备运行状态，确认故障位置。')
  await page.getByRole('button',{name:'追加记录'}).click()
  await expect(page.getByRole('status')).toContainText('维修过程记录已追加')

  await page.locator('input[type="file"]').setInputFiles({
    name:'repair-after.png',mimeType:'image/png',buffer:Buffer.from(imageBase64,'base64')
  })
  await expect(page.getByRole('status')).toContainText('维修图片证据已安全上传')
  await expect(page.getByText('repair-after.png')).toBeVisible()

  await page.getByLabel('故障诊断').fill('电源接线端子松动，导致设备供电间歇中断。')
  await page.getByLabel('处理措施').fill('重新紧固接线端子，检查绝缘状态并完成通电测试。')
  await page.getByLabel('结果说明').fill('设备恢复正常运行，连续测试通过，现场已清理。')
  await page.getByRole('button',{name:'提交维修结果'}).click()
  await expect(page.getByRole('status')).toContainText('维修结果已提交')
  await expect(page.getByText('待验收',{exact:true})).toBeVisible()
  await expect(page.getByText('设备恢复正常运行，连续测试通过，现场已清理。')).toBeVisible()
})
