import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  console.log('[D4 qualification login diagnostic]', JSON.stringify({
    url: page.url(),
    title: await page.title(),
    body: (await page.locator('body').innerText().catch(() => '<body unavailable>')).slice(0,1500),
  }))
  await expect(page.getByLabel('账号', { exact: true })).toBeVisible({timeout:15_000})
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: qualification creation, technician submission, admin review and retirement in browser', async ({ browser }) => {
  test.setTimeout(90_000)
  const adminUsername=process.env.BOOTSTRAP_ADMIN_USERNAME
  const adminPassword=process.env.BOOTSTRAP_ADMIN_PASSWORD
  const technicianUsername=process.env.D4_BROWSER_TECHNICIAN_USERNAME
  const technicianPassword=process.env.D4_BROWSER_TECHNICIAN_PASSWORD
  const regionId=process.env.D4_BROWSER_REGION_ID
  if(!adminUsername||!adminPassword||!technicianUsername||!technicianPassword||!regionId)
    throw new Error('Qualification browser fixture requires administrator, technician and service-region credentials.')

  const code='D4_BROWSER_'+Date.now()
  const name='Browser Verified Qualification '+code
  const validFrom=new Date().toISOString().slice(0,10)
  const validUntilDate=new Date()
  validUntilDate.setUTCDate(validUntilDate.getUTCDate()+365)
  const validUntil=validUntilDate.toISOString().slice(0,10)

  const adminContext=await browser.newContext()
  const adminPage=await adminContext.newPage()
  await login(adminPage,adminUsername,adminPassword)
  await expect(adminPage).toHaveURL(/\/admin$/)
  await adminPage.goto('/admin/technician-qualifications')
  await expect(adminPage.getByRole('heading',{name:'维修技能与资质管理'})).toBeVisible()

  await adminPage.getByLabel('资质编码').fill(code)
  await adminPage.getByLabel('类型').selectOption('CERTIFICATE')
  await adminPage.getByLabel('名称').fill(name)
  await adminPage.getByLabel('需要填写有效期').check()
  await adminPage.getByRole('button',{name:'新增资质字典项'}).click()
  await expect(adminPage.getByRole('status')).toContainText('资质字典已新增')

  const catalogRow=adminPage.locator('.subsection').first().getByRole('row').filter({hasText:code})
  await expect(catalogRow).toBeVisible()
  await expect(catalogRow).toContainText('启用')

  const technicianContext=await browser.newContext()
  const technicianPage=await technicianContext.newPage()
  await login(technicianPage,technicianUsername,technicianPassword)
  await expect(technicianPage).toHaveURL(/\/technician$/)
  await technicianPage.goto('/technician/qualifications')
  await expect(technicianPage.getByRole('heading',{name:'我的技能与资质'})).toBeVisible()
  const qualificationOption=technicianPage.getByLabel('资质项目').locator('option').filter({hasText:code})
  await expect(qualificationOption).toHaveCount(1)
  const qualificationId=await qualificationOption.getAttribute('value')
  if(!qualificationId)throw new Error('Created qualification is missing from technician catalog options.')
  await technicianPage.getByLabel('资质项目').selectOption(qualificationId)
  await technicianPage.getByLabel('适用服务区域').selectOption(regionId)
  await technicianPage.getByLabel('证书编号（可选）').fill('BROWSER-'+code)
  await technicianPage.getByLabel('生效日期').fill(validFrom)
  await technicianPage.getByLabel('有效期截止日期').fill(validUntil)
  await technicianPage.getByLabel('材料说明').fill('真实浏览器联调：管理员在线下核验证书后批准此资质记录。')
  await technicianPage.getByRole('button',{name:'提交审核'}).click()
  await expect(technicianPage.getByRole('status')).toContainText('资质材料说明已提交')

  await adminPage.reload()
  const pendingRow=adminPage.locator('.subsection').nth(2).getByRole('row').filter({hasText:code})
  await expect(pendingRow).toBeVisible()
  await pendingRow.getByPlaceholder('填写核验依据或驳回原因').fill('真实浏览器验收：证书编号、有效期和线下材料核验均已核对。')
  await pendingRow.getByRole('button',{name:'核验通过'}).click()
  await expect(adminPage.getByRole('status')).toContainText('资质已核验通过')

  await technicianPage.reload()
  const verifiedRow=technicianPage.locator('.subsection').nth(1).getByRole('row').filter({hasText:code})
  await expect(verifiedRow).toBeVisible()
  await expect(verifiedRow).toContainText('已核验')

  await catalogRow.getByLabel('资质停用原因').fill('真实浏览器验收：验证停用必须填写原因，且不删除资质和审核历史。')
  await catalogRow.getByRole('button',{name:'停用',exact:true}).click()
  await expect(adminPage.getByRole('status')).toContainText('资质字典项已停用')
  await expect(catalogRow).toContainText('停用')
  await expect(catalogRow.getByText('已停用')).toBeVisible()

  await adminContext.close()
  await technicianContext.close()
})
