import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: assigned acceptor reviews evidence and rejects into the rework state', async ({ page }) => {
  test.setTimeout(90_000)
  const browserTestStarted=Date.now()
  const logBrowserTiming=(stage:string)=>console.log('[D5_BROWSER_TIMING]',JSON.stringify({stage,elapsedMs:Date.now()-browserTestStarted,pageClosed:page.isClosed(),url:page.url()}))
  page.on('close',()=>console.log('[D5_BROWSER_TIMING]',JSON.stringify({stage:'page-closed',elapsedMs:Date.now()-browserTestStarted})))
  const username=process.env.D5_ACCEPTANCE_USERNAME
  const password=process.env.D5_ACCEPTANCE_PASSWORD
  const workOrderNo=process.env.D5_ACCEPTANCE_BROWSER_WORK_ORDER_NO
  if(!username||!password||!workOrderNo)
    throw new Error('D5 acceptance browser test requires an assigned acceptor and a submitted work order.')

  await login(page,username,password)
  await expect(page).toHaveURL(/\/acceptor$/)
  await page.goto('/acceptor/work-orders')
  await expect(page.getByRole('heading',{name:'我的待验收工单'})).toBeVisible()
  await expect(page.getByText(workOrderNo,{exact:true})).toBeVisible()
  await expect(page.getByRole('heading',{name:'维修结果',exact:true})).toBeVisible()
  await expect(page.getByRole('heading',{name:'维修证据',exact:true})).toBeVisible()
  await expect(page.getByText('arrival-before.png')).toBeVisible()
  logBrowserTiming('evidence-loaded')

  const failedCheck=page.locator('.acceptance-check').filter({hasText:'故障现象已排除'})
  await failedCheck.locator('select').selectOption('FAIL')
  await failedCheck.locator('textarea').fill('复测时设备仍有间歇性断电，故障尚未彻底排除。')
  await page.getByLabel('验收意见').fill('本轮维修结果未达到验收要求，需要继续返修。')
  await page.getByLabel('返修原因（验收不通过时必填）').fill('设备复测仍存在间歇性断电，请检查接线端子及供电回路。')
  const decisionResponsePromise=page.waitForResponse(response =>
    /\/api\/work-orders\/\d+\/acceptance-decisions$/.test(new URL(response.url()).pathname)
      && response.request().method()==='POST')
  logBrowserTiming('before-decision-click')
  await page.getByRole('button',{name:'验收不通过，退回返修'}).click()
  logBrowserTiming('after-decision-click')
  const decisionResponse=await decisionResponsePromise
  logBrowserTiming('decision-response-headers')
  const responseBody=await decisionResponse.text()
  logBrowserTiming('decision-response-body')
  logBrowserTiming('before-dom-diagnostic')
  const alertLocator=page.getByRole('alert')
  const alertCount=await alertLocator.count()
  const alertText=alertCount?await alertLocator.first().textContent({timeout:1_000}).catch(()=>null):null
  const statusCount=await page.getByRole('status').count()
  const bodyText=await page.locator('body').textContent({timeout:1_000}).catch(()=>'<body unavailable>')
  console.log('[D5 decision diagnostic]', JSON.stringify({
    responseStatus:decisionResponse.status(),
    responseBody,
    alertText,
    url:page.url(),
    statusCount,
    bodyText:bodyText.slice(0,4000),
  }))
  expect(decisionResponse.status(),
    `Acceptance decision failed: HTTP ${decisionResponse.status()}; response=${responseBody}; UI error=${alertText}`
  ).toBe(201)
  await expect(page.getByRole('status')).toContainText(
    '验收未通过，工单已进入返修流程。',{timeout:15_000}
  )
  await expect(page.getByText('目前没有分配给你的待验收任务。')).toBeVisible()
});
