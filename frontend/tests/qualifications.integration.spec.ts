import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: administrator creates and retires a qualification catalog item in the browser', async ({ page }) => {
  const username=process.env.BOOTSTRAP_ADMIN_USERNAME
  const password=process.env.BOOTSTRAP_ADMIN_PASSWORD
  if(!username||!password)throw new Error('Qualification browser fixture requires bootstrap administrator credentials.')

  const code='D4_BROWSER_'+Date.now()
  const name='Browser Verified Qualification '+code
  await login(page,username,password)
  await expect(page).toHaveURL(/\\/admin$/)
  await page.goto('/admin/technician-qualifications')
  await expect(page.getByRole('heading',{name:'维修技能与资质管理'})).toBeVisible()

  await page.getByLabel('资质编码').fill(code)
  await page.getByLabel('类型').selectOption('CERTIFICATE')
  await page.getByLabel('名称').fill(name)
  await page.getByLabel('需要填写有效期').check()
  await page.getByRole('button',{name:'新增资质字典项'}).click()
  await expect(page.getByRole('status')).toContainText('资质字典已新增')

  const row=page.getByRole('row').filter({hasText:code})
  await expect(row).toBeVisible()
  await expect(row).toContainText('启用')
  await row.getByLabel('资质停用原因').fill('真实浏览器验收：验证资质停用操作需要明确原因并保留历史记录。')
  await row.getByRole('button',{name:'停用',exact:true}).click()
  await expect(page.getByRole('status')).toContainText('资质字典项已停用')
  await expect(row).toContainText('停用')
  await expect(row.getByText('已停用')).toBeVisible()
})
