import { test, expect } from '@playwright/test'

async function login(page: import('@playwright/test').Page, username: string, password: string) {
  await page.goto('/login')
  await page.getByLabel('账号', { exact: true }).fill(username)
  await page.getByLabel('密码', { exact: true }).fill(password)
  await page.getByRole('button', { name: '登录', exact: true }).click()
}

test('real backend: technician records arrival, repair timeline, evidence and submits result in browser', async ({ page,browser }) => {
  const adminUsername=process.env.BOOTSTRAP_ADMIN_USERNAME
  const adminPassword=process.env.BOOTSTRAP_ADMIN_PASSWORD
  const username=process.env.D4_REPAIR_TECHNICIAN_USERNAME
  const password=process.env.D4_REPAIR_TECHNICIAN_PASSWORD
  const workOrderId=process.env.D4_REPAIR_BROWSER_WORK_ORDER_ID
  const roundId=process.env.D4_REPAIR_BROWSER_ROUND_ID
  const imageBase64=process.env.D4_REPAIR_EVIDENCE_BASE64
  if(!adminUsername||!adminPassword||!username||!password||!workOrderId||!roundId||!imageBase64)
    throw new Error('D4 repair browser test requires administrator, technician, work order and image fixtures.')

  await login(page,username,password)
  await expect(page).toHaveURL(/\/technician$/)
  await page.goto('/technician/repairs?workOrderId='+encodeURIComponent(workOrderId))
  await expect(page.getByRole('heading',{name:'我的维修任务'})).toBeVisible()
  await expect(page.locator('.task-card h2')).toBeVisible()
  await expect(page.getByText('第 1 轮维修')).toBeVisible()

  const arrivalAlreadyConfirmed=await page.getByText('本轮已完成到场确认。').isVisible()
  if(!arrivalAlreadyConfirmed){
    await page.getByLabel('到场现场照片').setInputFiles({
      name:'arrival-before.png',mimeType:'image/png',buffer:Buffer.from(imageBase64,'base64')
    })
    await expect(page.getByRole('status')).toContainText('到场现场照片已安全上传')
    await page.getByLabel('现场说明').fill('真实浏览器联调：维修人员已到达设施现场，完成现场位置和设备外观核对。')
    await page.getByRole('button',{name:'手动确认到场'}).click()
    await expect(page.getByRole('status')).toContainText('已记录手动到场确认')
  }
  await expect(page.locator('.timeline-item').filter({hasText:'到场方式：手动确认'})).toBeVisible()
  await expect(page.getByText('arrival-before.png')).toBeVisible()

  await page.getByLabel('作业区域已隔离并设置警示').selectOption('PASS')
  await page.getByLabel('已按作业要求穿戴个人防护用品').selectOption('PASS')
  await page.getByLabel('已识别并控制现场主要危险源').selectOption('PASS')
  const permitCheck=page.locator('.safety-item').filter({hasText:'已核实是否需要特殊作业许可'})
  await permitCheck.locator('select').selectOption('NOT_APPLICABLE')
  await permitCheck.locator('textarea').fill('本次维修不涉及特殊作业，无需办理专项许可。')
  await page.getByRole('button',{name:'提交安全检查'}).click()
  await expect(page.getByRole('status')).toContainText('安全检查已通过')

  await page.getByLabel('记录内容').fill('真实浏览器联调：检查线路连接和设备运行状态，确认故障位置。')
  await page.getByRole('button',{name:'追加记录'}).click()
  await expect(page.getByRole('status')).toContainText('维修过程记录已追加')

  const repairAfter={name:'repair-after.png',mimeType:'image/png',buffer:Buffer.from(imageBase64,'base64')}
  await page.getByLabel('维修后图片').setInputFiles(repairAfter)
  await expect(page.getByRole('status')).toContainText('维修后图片证据已安全上传')
  await expect(page.getByText('repair-after.png')).toBeVisible()
  // Re-uploading the same file uses the same content-derived idempotency key.
  await page.getByLabel('维修后图片').setInputFiles(repairAfter)
  await expect(page.getByRole('status')).toContainText('维修后图片证据已安全上传')
  await expect(page.locator('.attachment-list li').filter({hasText:'repair-after.png'})).toHaveCount(1)

  const submissionBody={
    diagnosis:'电源接线端子松动，导致设备供电间歇中断。',
    actionTaken:'重新紧固接线端子，检查绝缘状态并完成通电测试。',
    resultSummary:'设备恢复正常运行，连续测试通过，现场已清理。'
  }
  // A second independent browser session sees the same round and evidence before racing the submit button.
  const raceContext=await browser.newContext()
  const racePage=await raceContext.newPage()
  await login(racePage,username,password)
  await expect(racePage).toHaveURL(/\/technician$/)
  await racePage.goto('/technician/repairs?workOrderId='+encodeURIComponent(workOrderId))
  await expect(racePage.getByRole('heading',{name:'我的维修任务'})).toBeVisible()
  await expect(racePage.getByText('第 1 轮维修')).toBeVisible()
  await expect(racePage.getByText('最近一次安全检查：已通过')).toBeVisible()
  await expect(racePage.getByText('repair-after.png')).toBeVisible()

  for(const targetPage of [page,racePage]){
    await targetPage.getByLabel('故障诊断').fill(submissionBody.diagnosis)
    await targetPage.getByLabel('处理措施').fill(submissionBody.actionTaken)
    await targetPage.getByLabel('结果说明').fill(submissionBody.resultSummary)
    // Pin the UI-generated request key so both real UI submissions race as the same idempotent command.
    await targetPage.evaluate((key)=>{
      Object.defineProperty(window.crypto,'randomUUID',{configurable:true,value:()=>key})
    },'d4-repair-submit-race-001')
  }
  const submissionPath='/api/repair-rounds/'+roundId+'/submissions'
  let hideFirstCommittedResponse=true
  await page.route('**'+submissionPath,async route=>{
    const actual=await route.fetch()
    if(hideFirstCommittedResponse&&actual.status()===201){
      hideFirstCommittedResponse=false
      await route.fulfill({
        status:503,contentType:'application/json',
        body:JSON.stringify({error:{code:'SIMULATED_RESPONSE_LOSS',message:'Simulated response loss after commit.'}})
      })
      return
    }
    await route.fulfill({response:actual})
  })
  const firstResponsePromise=page.waitForResponse(response=>
    response.url().includes(submissionPath)&&response.request().method()==='POST')
  const secondResponsePromise=racePage.waitForResponse(response=>
    response.url().includes(submissionPath)&&response.request().method()==='POST')
  await Promise.all([
    page.getByRole('button',{name:'提交维修结果'}).click(),
    racePage.getByRole('button',{name:'提交维修结果'}).click()
  ])
  const [firstResponse,secondResponse]=await Promise.all([firstResponsePromise,secondResponsePromise])
  const firstResponseBody=await firstResponse.text()
  const secondResponseBody=await secondResponse.text()
  if(firstResponse.status()!==503||secondResponse.status()!==201){
    console.error('D4 repair idempotency race returned unexpected responses',{
      firstStatus:firstResponse.status(),firstBody:firstResponseBody,
      secondStatus:secondResponse.status(),secondBody:secondResponseBody
    })
  }
  expect(firstResponse.status()).toBe(503)
  expect(secondResponse.status()).toBe(201)
  const secondSubmission=JSON.parse(secondResponseBody)
  expect(secondSubmission.data.id).toBeTruthy()
  // Retry the same UI command after its successful backend commit but lost HTTP response.
  // The frontend must reuse the original Idempotency-Key and receive the same submission.
  const retryResponsePromise=page.waitForResponse(response=>
    response.url().includes(submissionPath)&&response.request().method()==='POST')
  await page.getByRole('button',{name:'提交维修结果'}).click()
  const retryResponse=await retryResponsePromise
  expect(retryResponse.status()).toBe(201)
  const retrySubmission=await retryResponse.json()
  expect(retrySubmission.data.id).toBe(secondSubmission.data.id)
  await expect(page.getByRole('status')).toContainText('维修结果已提交')
  await expect(racePage.getByRole('status')).toContainText('维修结果已提交')
  await expect(page.getByText('待验收',{exact:true})).toBeVisible()
  await expect(page.getByText(submissionBody.resultSummary)).toBeVisible()
  await raceContext.close()

  const workOrderNo=(await page.locator('.task-card h2').textContent())?.trim()
  if(!workOrderNo)throw new Error('The repair work order number is missing from the technician workspace.')
  const adminContext=await browser.newContext()
  const adminPage=await adminContext.newPage()
  await login(adminPage,adminUsername,adminPassword)
  await expect(adminPage).toHaveURL(/\/admin$/)
  await adminPage.goto('/admin/work-orders')
  await adminPage.getByLabel('工单编号 / 设施编号 / 描述').fill(workOrderNo)
  await adminPage.getByRole('button',{name:'查询'}).click()
  const row=adminPage.getByRole('row').filter({hasText:workOrderNo})
  await expect(row).toBeVisible()
  await row.getByRole('button',{name:'查看详情'}).click()
  await expect(adminPage.getByRole('heading',{name:'维修过程与结果'})).toBeVisible()
  await expect(adminPage.getByText('设备恢复正常运行，连续测试通过，现场已清理。')).toBeVisible()
  await expect(adminPage.getByText('到场现场照片：arrival-before.png')).toBeVisible()
  await expect(adminPage.getByText('维修后照片：repair-after.png')).toBeVisible()
  await expect(adminPage.getByText('作业安全检查：已通过')).toBeVisible()

  // Verify that the authorized regional administrator can actually retrieve private evidence bytes.
  const arrivalEvidenceRow=adminPage.locator('.evidence-list li').filter({hasText:'arrival-before.png'})
  const [arrivalDownload]=await Promise.all([
    adminPage.waitForEvent('download'),
    arrivalEvidenceRow.getByRole('button',{name:'下载查看'}).click()
  ])
  expect(arrivalDownload.suggestedFilename()).toBe('arrival-before.png')
  const arrivalStream=await arrivalDownload.createReadStream()
  if(!arrivalStream)throw new Error('The arrival evidence download did not produce a readable stream.')
  let arrivalBytes=0
  for await(const chunk of arrivalStream)arrivalBytes+=chunk.length
  expect(arrivalBytes).toBeGreaterThan(0)

  const resultEvidenceRow=adminPage.locator('.evidence-list li').filter({hasText:'repair-after.png'})
  const [resultDownload]=await Promise.all([
    adminPage.waitForEvent('download'),
    resultEvidenceRow.getByRole('button',{name:'下载查看'}).click()
  ])
  expect(resultDownload.suggestedFilename()).toBe('repair-after.png')
  const resultStream=await resultDownload.createReadStream()
  if(!resultStream)throw new Error('The repair-result evidence download did not produce a readable stream.')
  let resultBytes=0
  for await(const chunk of resultStream)resultBytes+=chunk.length
  expect(resultBytes).toBeGreaterThan(0)

  await adminContext.close()
})
