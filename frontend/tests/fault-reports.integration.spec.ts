import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: campus creates and supplements a fault report in the browser', async ({ page }) => {
  const username=process.env.D2_REPORT_USER
  const password=process.env.D2_REPORT_PASSWORD
  const region=process.env.D2_REPORT_REGION_ID
  const facilityCategory=process.env.D2_REPORT_FACILITY_CATEGORY_ID
  const categoryVersion=process.env.D2_REPORT_CATEGORY_VERSION_ID
  if(!username||!password||!region||!facilityCategory||!categoryVersion)
    throw new Error('D2-3 browser fixture environment is required.')
  const description=process.env.D2_REPORT_BROWSER_DESCRIPTION
  if(!description)throw new Error('D2-3 browser report description is required.')
  await login(page,username,password)
  await expect(page).toHaveURL(/\/campus$/)
  await page.getByRole('link',{name:'故障上报'}).click()
  await expect(page.getByRole('heading',{name:'故障上报与我的报告'})).toBeVisible()
  await page.getByLabel('上报区域').selectOption(region)
  await page.getByLabel('暂时无法定位具体设施').check()
  await expect(page.getByLabel('设施类型').locator('option[value="'+facilityCategory+'"]')).toHaveCount(1)
  await page.getByLabel('设施类型').selectOption(facilityCategory)
  await expect(page.getByLabel('故障分类（选择末级分类）').locator('option[value="'+categoryVersion+'"]')).toHaveCount(1)
  await page.getByLabel('故障分类（选择末级分类）').selectOption(categoryVersion)
  await page.getByLabel('文字位置').fill('浏览器联调：A1 东门入口')
  await page.getByLabel('故障部件（可选）').fill('照明灯具')
  await page.getByLabel('故障描述').fill(description)
  await page.getByRole('button',{name:'提交故障报告'}).click()
  await expect(page.getByRole('status')).toContainText('故障报告已提交')
  const row=page.getByRole('row').filter({hasText:description})
  await expect(row).toBeVisible()
  await row.getByRole('button',{name:'查看详情'}).click()
  await expect(page.getByRole('heading',{name:/RPT-/})).toBeVisible()
  await page.getByLabel('补充内容').fill('浏览器联调补充：故障发生时伴随闪烁。')
  await page.getByRole('button',{name:'追加说明'}).click()
  await expect(page.getByText('浏览器联调补充：故障发生时伴随闪烁。')).toBeVisible()

  const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC','base64')
  await page.getByLabel('选择现场图片').setInputFiles({name:'browser-evidence.png',mimeType:'image/png',buffer:png})
  await page.getByRole('button',{name:'上传图片'}).click()
  await expect(page.getByRole('status')).toContainText('图片已完成内容校验、重新编码并安全保存。')
  await expect(page.getByText('browser-evidence.png')).toBeVisible()
  const downloadPromise=page.waitForEvent('download')
  await page.getByRole('button',{name:'下载图片'}).click()
  const download=await downloadPromise
  expect(download.suggestedFilename()).toBe('browser-evidence.png')
})

test('real backend: administrator manages taxonomy and completes report review in the browser', async ({ page }) => {
  const password=process.env.BOOTSTRAP_ADMIN_PASSWORD
  const adminUsername=process.env.BOOTSTRAP_ADMIN_USERNAME
  const reportUser=process.env.D2_REPORT_USER
  const reportPassword=process.env.D2_REPORT_PASSWORD
  const region=process.env.D2_REPORT_REGION_ID
  const facility=process.env.D2_REPORT_FACILITY_ID
  const description=process.env.D2_REPORT_BROWSER_DESCRIPTION
  if(!password||!adminUsername||!reportUser||!reportPassword||!region||!facility||!description)
    throw new Error('D2-3 administrator browser fixture environment is required.')
  await login(page,adminUsername,password)
  await expect(page).toHaveURL(/\/admin$/)
  await page.getByRole('link',{name:'故障分类'}).click()
  await expect(page.getByRole('heading',{name:'故障分类管理'})).toBeVisible()
  await expect(page.getByRole('row').filter({hasText:'D2-3 global root v2'})).toBeVisible()
  await page.getByRole('link',{name:'故障报告'}).click()
  await expect(page.getByRole('heading',{name:'故障报告审核'})).toBeVisible()
  const row=page.getByRole('row').filter({hasText:description})
  await expect(row).toBeVisible()
  await row.getByRole('button',{name:'查看详情'}).click()
  await expect(page.getByRole('heading',{name:/现场图片证据/})).toBeVisible()
  await expect(page.getByText('browser-evidence.png')).toBeVisible()
  const adminDownloadPromise=page.waitForEvent('download')
  await page.getByRole('button',{name:'下载图片'}).click()
  const adminDownload=await adminDownloadPromise
  expect(adminDownload.suggestedFilename()).toBe('browser-evidence.png')
  await expect(page.getByText('审核操作',{exact:true})).toBeVisible()
  await page.getByLabel('同区域、同设施类型的公开设施').selectOption(facility)
  await page.getByLabel('审核原因').fill('浏览器联调：核实设施与上报位置一致。')
  await page.getByLabel('内部审核备注（仅管理员可见）').fill('BROWSER_VERIFY_INTERNAL_NOTE')
  await page.getByRole('button',{name:'提交审核操作'}).click()
  await expect(page.getByRole('status')).toContainText('审核状态已更新')
  await expect(page.locator('.report-detail .section-head h2')).toContainText('待审核')
  await page.getByLabel('审核动作').selectOption('BEGIN_REVIEW')
  await page.getByLabel('审核原因').fill('浏览器联调：开始审核。')
  await page.getByRole('button',{name:'提交审核操作'}).click()
  await expect(page.getByRole('status')).toContainText('审核状态已更新')
  await expect(page.locator('.report-detail .section-head h2')).toContainText('审核中')
  await page.getByLabel('审核动作').selectOption('REJECT')
  await page.getByLabel('审核原因').fill('浏览器联调：现场证据不足。')
  await page.getByLabel('面向上报人的驳回原因').fill('请补充现场照片及更准确的位置说明。')
  await page.getByLabel('内部审核备注（仅管理员可见）').fill('BROWSER_REJECT_INTERNAL_NOTE')
  await page.getByRole('button',{name:'提交审核操作'}).click()
  await expect(page.getByRole('status')).toContainText('审核状态已更新')
  await expect(page.locator('.report-detail .section-head h2')).toContainText('已驳回')
  await expect(page.getByText('BROWSER_VERIFY_INTERNAL_NOTE')).toBeVisible()
  await expect(page.getByText('BROWSER_REJECT_INTERNAL_NOTE')).toBeVisible()
})
