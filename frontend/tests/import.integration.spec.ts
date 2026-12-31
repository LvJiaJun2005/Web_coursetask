import { test, expect } from '@playwright/test'
import type { Page, APIResponse } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

const baseURL = `http://127.0.0.1:${process.env.PLAYWRIGHT_PORT ?? '5174'}`

async function login(page:Page,username:string,password:string){
  await page.goto('/login')
  await page.getByLabel('账号',{exact:true}).fill(username)
  await page.getByLabel('密码',{exact:true}).fill(password)
  await page.getByRole('button',{name:'登录',exact:true}).click()
  await expect(page).not.toHaveURL(/\/login$/)
}
async function csrf(page:Page){
  const cookie=(await page.context().cookies()).find(c=>c.name==='XSRF-TOKEN')
  if(!cookie)throw new Error('The isolated session has no CSRF token.')
  return decodeURIComponent(cookie.value)
}
async function write(page:Page,path:string,method:string,body?:unknown,key?:string,version?:number){
  const headers:Record<string,string>={'X-XSRF-TOKEN':await csrf(page)}
  if(key)headers['Idempotency-Key']=key
  if(version!==undefined)headers['If-Match']='"'+version+'"'
  return page.request.fetch(path,{method,headers,data:body as object|undefined})
}
async function upload(page:Page,file:string,key:string,filename?:string){
  return page.request.post('/api/facility-imports',{
    headers:{'X-XSRF-TOKEN':await csrf(page),'Idempotency-Key':key},
    multipart:{file:{name:filename??file.split('/').pop()!,mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',buffer:readFileSync(file)}}
  })
}
async function json(response:APIResponse,expected=200){
  expect(response.status(),await response.text().catch(()=>'<binary>')).toBe(expected)
  return response.json()
}
function confirmation(revision:number,reason:string,confirmed=true,acceptWarnings=true){
  return {validationRevision:revision,confirmed,acceptWarnings,reason}
}
async function commit(page:Page,id:number,body:unknown,key:string){
  return write(page,'/api/facility-imports/'+id+'/commit','POST',body,key)
}
async function noFacilities(page:Page,name:string){
  const result=await json(await page.request.get('/api/facilities?view=management&q='+encodeURIComponent(name)))
  expect(result.total).toBe(0)
}

test('real backend: facility import authorization, validation, idempotency and browser workflow',async({page},testInfo)=>{
  test.setTimeout(150000)
  const adminPassword=process.env.BOOTSTRAP_ADMIN_PASSWORD
  if(!adminPassword)throw new Error('Isolated integration fixture environment required.')
  const fixturePassword='CI-Only-Import-2026!'
  await login(page,process.env.BOOTSTRAP_ADMIN_USERNAME!,adminPassword)
  const regions=await json(await page.request.get('/api/regions'))
  const a=regions.find((r:{code:string})=>r.code==='D2_A').id as number
  const b=regions.find((r:{code:string})=>r.code==='D2_B').id as number
  const template=await page.request.get('/api/facility-imports/template')
  expect(template.status()).toBe(200)
  const directory=testInfo.outputPath('fixtures')
  mkdirSync(directory,{recursive:true})
  writeFileSync(join(directory,'template.xlsx'),await template.body())
  execFileSync('python3',[resolve('../scripts/tests/make-facility-import-fixtures.py'),directory])
  const file=(name:string)=>join(directory,name)
  async function create(username:string,roleCode:string,regionIds:number[],permissionCodes:string[]){
    return (await json(await write(page,'/api/users','POST',{username,displayName:username,password:fixturePassword,roleCode,regionIds,permissionCodes}),201)).data.id as number
  }
  const importerId=await create('ci-import-owner','BUSINESS_ADMIN',[a],['FACILITY_IMPORT','FACILITY_CREATE','FACILITY_READ','FACILITY_STATUS_MANAGE'])
  await create('ci-import-other','BUSINESS_ADMIN',[b],['FACILITY_IMPORT','FACILITY_CREATE','FACILITY_READ'])
  await create('ci-import-student','CAMPUS_USER',[],[])
  const browser=page.context().browser()!
  const owner=await browser.newPage({baseURL})
  const other=await browser.newPage({baseURL})
  const student=await browser.newPage({baseURL})
  try{
    await login(owner,'ci-import-owner',fixturePassword)
    await login(other,'ci-import-other',fixturePassword)
    await login(student,'ci-import-student',fixturePassword)
    expect((await student.request.get('/api/facility-imports')).status()).toBe(403)
    expect((await student.request.get('/api/facility-imports/template')).status()).toBe(403)
    expect((await upload(student,file('valid.xlsx'),'d22-student-denied')).status()).toBe(403)
    expect((await upload(owner,file('plain.xlsx'),'d22-plain-reject')).status()).toBe(422)
    expect((await upload(owner,file('template.xlsx'),'d22-empty-reject')).status()).toBe(422)
    expect((await upload(owner,file('formula.xlsx'),'d22-formula-reject')).status()).toBe(422)
    expect((await upload(owner,file('valid.xlsx'),'d22-extension-reject','fixture.xlsm')).status()).toBe(422)
    const noCsrf=await owner.request.post('/api/facility-imports',{
      headers:{'Idempotency-Key':'d22-no-csrf-test'},
      multipart:{file:{name:'fixture.xlsx',mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',buffer:readFileSync(file('valid.xlsx'))}}
    })
    expect(noCsrf.status()).toBe(403)

    const invalid=(await json(await upload(owner,file('invalid.xlsx'),'d22-invalid-upload'),201)).data.id as number
    expect((await commit(owner,invalid,confirmation(0,'before validation'),'d22-before-validation')).status()).toBe(409)
    const bad=await json(await write(owner,'/api/facility-imports/'+invalid+'/validation','POST'))
    expect(bad.batch.status).toBe('INVALID')
    expect(bad.batch.errorCount).toBeGreaterThanOrEqual(5)
    expect(bad.batch.successCount).toBe(0)
    expect(bad.preview).toHaveLength(4)
    const issues=bad.preview.flatMap((r:{issues:{code:string}[]})=>r.issues.map(i=>i.code))
    expect(issues).toEqual(expect.arrayContaining(['REGION_UNAVAILABLE','DUPLICATE_ROW','INVALID_COORDINATE','INVALID_DATE']))
    expect((await commit(owner,invalid,confirmation(1,'blocked batch'),'d22-invalid-commit')).status()).toBe(409)
    await noFacilities(page,'D22 blocked')
    await noFacilities(page,'D22 outside area')
    await noFacilities(page,'D22 invalid values')

    const id=(await json(await upload(owner,file('valid.xlsx'),'d22-valid-upload'),201)).data.id as number
    expect((await json(await upload(owner,file('valid.xlsx'),'d22-valid-upload'),201)).data.id).toBe(id)
    expect((await json(await upload(owner,file('valid.xlsx'),'d22-same-file-again'),201)).data.id).toBe(id)
    expect((await upload(owner,file('stale.xlsx'),'d22-valid-upload')).status()).toBe(409)
    expect((await other.request.get('/api/facility-imports/'+id)).status()).toBe(404)
    expect((await write(other,'/api/facility-imports/'+id+'/validation','POST')).status()).toBe(404)
    expect((await commit(other,id,confirmation(1,'wrong owner'),'d22-wrong-owner')).status()).toBe(404)
    expect((await json(await other.request.get('/api/facility-imports'))).total).toBe(0)
    const ready=await json(await write(owner,'/api/facility-imports/'+id+'/validation','POST'))
    expect(ready.batch.status).toBe('READY')
    expect(ready.batch.validationRevision).toBe(1)
    expect(ready.batch.errorCount).toBe(0)
    expect(ready.batch.warningCount).toBe(2)
    expect(ready.preview.map((r:{rowNumber:number})=>r.rowNumber)).toEqual([2,3])
    expect(ready.preview[1].issues.map((i:{code:string})=>i.code)).toContain('COORDINATE_UNVERIFIED')
    await noFacilities(page,'D22 valid')
    expect((await commit(owner,id,confirmation(1,'missing confirmation',false,true),'d22-no-confirm')).status()).toBe(400)
    expect((await commit(owner,id,confirmation(1,'missing warning confirmation',true,false),'d22-no-warning')).status()).toBe(400)
    expect((await commit(owner,id,confirmation(2,'wrong revision'),'d22-wrong-version')).status()).toBe(409)
    const body=confirmation(1,'CI authorized import')
    // Concurrent retries must create only one batch result.
    const [one,two]=await Promise.all([
      commit(owner,id,body,'d22-commit-once'),commit(owner,id,body,'d22-commit-once')
    ])
    const result=await json(one), replay=await json(two)
    expect(result.batch.status).toBe('COMMITTED')
    expect(result.batch.successCount).toBe(2)
    expect(result.batch.fileDigest).toHaveLength(64)
    expect(result.results).toHaveLength(2)
    expect(replay.results).toEqual(result.results)
    expect(new Set(result.results.map((r:{facilityNo:string})=>r.facilityNo)).size).toBe(2)
    expect(result.results.every((r:{facilityNo:string})=>r.facilityNo.startsWith('FAC-'))).toBe(true)
    expect((await commit(owner,id,body,'d22-new-commit-key')).status()).toBe(409)
    expect((await commit(owner,id,confirmation(1,'different payload'),'d22-commit-once')).status()).toBe(409)
    expect((await write(owner,'/api/facility-imports/'+id+'/validation','POST')).status()).toBe(409)
    const first=result.results[0].facilityId,second=result.results[1].facilityId
    const current=await json(await owner.request.get('/api/facilities/'+first))
    expect(current.status).toBe('ACTIVE');expect(current.verification).toBe('MISSING')
    const disabled=await json(await owner.request.get('/api/facilities/'+second))
    expect(disabled.status).toBe('DISABLED');expect(disabled.verification).toBe('UNVERIFIED')
    const history=await json(await owner.request.get('/api/facilities/'+second+'/history'))
    expect(history.archive.map((x:{action:string})=>x.action)).toEqual(['STATUS','CREATE'])
    expect(history.locations).toHaveLength(1)
    const publicView=await json(await student.request.get('/api/facilities/'+first))
    expect(publicView.longitude).toBeNull()
    expect(publicView).not.toHaveProperty('internalNote')
    expect(publicView).not.toHaveProperty('responsibleDepartment')
    expect((await student.request.get('/api/facilities/'+second)).status()).toBe(404)
    expect((await json(await page.request.get('/api/facilities?view=management&q=D22%20valid'))).total).toBe(2)

    // A new category version invalidates an already validated snapshot.
    const stale=(await json(await upload(owner,file('stale.xlsx'),'d22-stale-upload'),201)).data.id as number
    expect((await json(await write(owner,'/api/facility-imports/'+stale+'/validation','POST'))).batch.status).toBe('READY')
    const categories=await json(await page.request.get('/api/facility-categories?management=true'))
    const category=categories.find((c:{code:string})=>c.code==='LIGHTING')
    await json(await write(page,'/api/facility-categories/'+category.id,'PATCH',{
      name:'CI Lighting revised',status:'ACTIVE',reason:'CI category version check',confirmed:true
    },undefined,category.rowVersion))
    expect((await commit(owner,stale,confirmation(1,'stale category'),'d22-stale-commit')).status()).toBe(409)
    await noFacilities(page,'D22 stale category')
    const fresh=await json(await write(owner,'/api/facility-imports/'+stale+'/validation','POST'))
    expect(fresh.batch.validationRevision).toBe(2)
    expect(fresh.validationHistory).toHaveLength(2)
    expect((await json(await commit(owner,stale,confirmation(2,'fresh category'),'d22-fresh-commit'))).batch.status).toBe('COMMITTED')

    // Retain an unrelated B authorization while revoking the source A grant.
    const revoked=(await json(await upload(owner,file('revoked.xlsx'),'d22-revoke-upload'),201)).data.id as number
    expect((await json(await write(owner,'/api/facility-imports/'+revoked+'/validation','POST'))).batch.status).toBe('READY')
    await json(await write(page,'/api/admin/region-grants','POST',{
      businessAdminUserId:importerId,regionId:b,permissionCodes:['FACILITY_IMPORT','FACILITY_CREATE','FACILITY_READ'],
      validFrom:new Date().toISOString(),validTo:null,reason:'CI unrelated B scope'
    }),201)
    const grants=await json(await page.request.get('/api/admin/region-grants'))
    const grant=grants.find((g:{granteeAdminUserId:number;regionId:number;effective:boolean})=>g.granteeAdminUserId===importerId&&g.regionId===a&&g.effective)
    await json(await write(page,'/api/admin/region-grants/'+grant.id+'/revocations','POST',{reason:'CI revoke A scope'}))
    expect((await owner.request.get('/api/facility-imports/'+revoked)).status()).toBe(404)
    expect((await commit(owner,revoked,confirmation(1,'revoked scope'),'d22-revoke-commit')).status()).toBe(409)
    const denied=await json(await write(owner,'/api/facility-imports/'+revoked+'/validation','POST'))
    expect(denied.batch.status).toBe('INVALID')
    expect(denied.preview[0].issues.map((i:{code:string})=>i.code)).toContain('REGION_UNAVAILABLE')
    await noFacilities(page,'D22 revoked region')

    // Ordinary relational constraint failure on row two of a valid batch.
    // This fixture exists only in the throwaway CI database, not application code.
    if(process.env.GITHUB_ACTIONS!=='true'||process.env.DB_HOST!=='localhost'||process.env.DB_NAME!=='campus_ops_db')
      throw new Error('Disposable CI database required for rollback fixture.')
    const rollback=(await json(await upload(page,file('rollback.xlsx'),'d22-rollback-upload'),201)).data.id as number
    expect((await json(await write(page,'/api/facility-imports/'+rollback+'/validation','POST'))).batch.status).toBe('READY')
    const dbFixture=(statement:string)=>execFileSync('docker',['compose','exec','-T','db','psql','-X','-v','ON_ERROR_STOP=1','-U','postgres','-d','campus_ops_db','-c',statement],{cwd:resolve('..')})
    dbFixture("ALTER TABLE app.facilities ADD CONSTRAINT ci_import_second_row CHECK (name <> 'D22 rollback second')")
    const rollbackBody=confirmation(1,'CI ordinary constraint rollback')
    try{
      expect((await commit(page,rollback,rollbackBody,'d22-rollback-commit')).status()).toBe(409)
      await noFacilities(page,'D22 rollback')
      const failed=await json(await page.request.get('/api/facility-imports/'+rollback))
      expect(failed.batch.status).toBe('READY')
      expect(failed.batch.successCount).toBe(0)
      expect(failed.results).toHaveLength(0)
    }finally{
      dbFixture('ALTER TABLE app.facilities DROP CONSTRAINT ci_import_second_row')
    }
    const retried=await json(await commit(page,rollback,rollbackBody,'d22-rollback-commit'))
    expect(retried.batch.successCount).toBe(2)
    expect(retried.results).toHaveLength(2)
    expect((await json(await commit(page,rollback,rollbackBody,'d22-rollback-commit'))).results).toEqual(retried.results)
    expect((await json(await page.request.get('/api/facilities?view=management&q=D22%20rollback'))).total).toBe(2)

    // The actual Vue page uses the same upload/validation/commit endpoints.
    await page.getByRole('link',{name:'批量导入'}).click()
    await expect(page.getByRole('heading',{name:'设施档案批量导入'})).toBeVisible()
    const downloading=page.waitForEvent('download')
    await page.getByRole('button',{name:'下载 Excel 模板'}).click()
    expect((await downloading).suggestedFilename()).toBe('facility-import-v1.xlsx')
    await page.getByLabel('Excel 导入文件').setInputFiles(file('browser.xlsx'))
    await page.getByRole('button',{name:'上传并暂存'}).click()
    await expect(page.getByRole('heading',{name:/批次 #\d+ · 待校验/})).toBeVisible()
    await page.getByRole('button',{name:'执行预校验'}).click()
    await expect(page.getByRole('heading',{name:/批次 #\d+ · 待确认/})).toBeVisible()
    await expect(page.locator('strong').filter({hasText:/^D22 browser facility$/})).toBeVisible()
    await page.getByLabel('导入原因').fill('CI browser import')
    await page.getByLabel('我已核对并接受全部非阻断警告').check()
    await page.getByLabel('我确认提交本批次并新增设施档案').check()
    await page.getByRole('button',{name:'确认整批导入'}).click()
    await expect(page.getByRole('heading',{name:/批次 #\d+ · 已导入/})).toBeVisible()
    await expect(page.getByRole('heading',{name:'生成的设施编号'})).toBeVisible()
    await page.reload()
    await page.getByRole('button',{name:'查看批次'}).first().click()
    await expect(page.getByRole('heading',{name:/批次 #\d+ · 已导入/})).toBeVisible()
    await expect(page.getByRole('heading',{name:'预校验历史'})).toBeVisible()
    console.log('D2-2 isolated import API and browser assertions passed: authorization, row errors, blocked writes, version changes, concurrent replay, history and public fields.')
  }finally{
    await owner.close();await other.close();await student.close()
  }
})
