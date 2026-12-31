import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  const usernameInput = page.locator('input[autocomplete="username"]')
  try {
    await usernameInput.waitFor({ state: 'visible', timeout: 10_000 })
  } catch {
    const currentPath = new URL(page.url()).pathname
    if (currentPath === '/admin') {
      console.log('[D3_BROWSER_LOGIN] existing authenticated administrator session detected')
      return
    }
    const body = await page.locator('body').innerText().catch(() => '(页面内容不可读取)')
    throw new Error(`管理员登录页未显示账号输入框。当前地址：${page.url()}；页面内容：${body}`)
  }
  await usernameInput.fill(username)
  await page.locator('input[autocomplete="current-password"]').fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: administrator manually reviews candidates, creates a work order and corrects its association', async ({ page }) => {
  const username=process.env.BOOTSTRAP_ADMIN_USERNAME
  const password=process.env.BOOTSTRAP_ADMIN_PASSWORD
  const description=process.env.D3_BROWSER_DESCRIPTION
  const targetOrderId=process.env.D3_BROWSER_TARGET_WORK_ORDER_ID
  const targetOrderNo=process.env.D3_BROWSER_TARGET_WORK_ORDER_NO
  if(!username||!password||!description||!targetOrderId||!targetOrderNo)
    throw new Error('D3 real-browser fixture environment is required.')

  await login(page,username,password)
  await expect(page).toHaveURL(/\/admin$/)
  await page.getByRole('link',{name:'故障报告'}).click()
  await expect(page.getByRole('heading',{name:'故障报告审核'})).toBeVisible()
  await page.getByLabel('报告编号 / 描述').fill(description)
  await page.getByRole('button',{name:'查询'}).click()
  const row=page.getByRole('row').filter({hasText:description})
  await expect(row).toBeVisible()
  await row.getByRole('button',{name:'查看详情'}).click()
  await expect(page.getByRole('heading',{name:'重复故障候选与工单决策'})).toBeVisible()
  await expect(page.getByText(targetOrderNo,{exact:true})).toBeVisible()
  await expect(page.getByLabel('当前验收责任人')).toBeVisible()
  await page.getByLabel('创建依据').fill('浏览器人工验收：确认该报告是独立部件上的另一项故障事件。')
  await page.getByRole('button',{name:'确认并创建工单'}).click()
  await expect(page.getByRole('status')).toContainText('已创建工单')
  const notice=await page.getByRole('status').textContent()
  const match=notice?.match(/WO-\d{8}-\d{8}/)
  expect(match).not.toBeNull()
  const createdWorkOrderNo=match![0]
  await expect(page.getByText(createdWorkOrderNo,{exact:true})).toBeVisible()
  await page.getByRole('link',{name:'打开工单管理'}).click()
  await expect(page.getByRole('heading',{name:'工单管理'})).toBeVisible()
  await page.getByLabel('工单编号 / 设施编号 / 描述').fill(createdWorkOrderNo)
  await page.getByRole('button',{name:'查询'}).click()
  const orderRow=page.getByRole('row').filter({hasText:createdWorkOrderNo})
  await expect(orderRow).toBeVisible()
  await orderRow.getByRole('button',{name:'查看详情'}).click()
  await expect(page.getByRole('heading',{name:new RegExp(createdWorkOrderNo)})).toBeVisible()

  await page.getByLabel('新优先级').selectOption('HIGH')
  await page.getByLabel('调整原因').fill('浏览器人工验收：影响范围扩大，提升为较高优先级。')
  await page.getByRole('button',{name:'保存优先级调整'}).click()
  await expect(page.getByRole('status')).toContainText('工单优先级已调整')
  await expect(page.locator('.report-facts').getByText('较高',{exact:true})).toBeVisible()

  await page.getByLabel('新的目标工单').selectOption(targetOrderId)
  await page.getByLabel('纠正原因').fill('浏览器人工验收：复核后确认报告应关联到既有的独立故障工单。')
  await page.getByRole('button',{name:'确认纠正关联'}).click()
  await expect(page.getByRole('status')).toContainText('报告关联已纠正')
  await expect(page.getByText(new RegExp(createdWorkOrderNo+' → '+targetOrderNo))).toBeVisible()
  await expect(page.getByText(/历史已失效/)).toBeVisible()
});
