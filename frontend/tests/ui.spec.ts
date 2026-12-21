import { test, expect } from '@playwright/test'
import type { Page } from '@playwright/test'
const anon = { authenticated: false, userId: null, displayName: null, roleCode: null, expiresAt: null }
const admin = { permissions:['USER_READ', 'REGION_GRANT_READ', 'TECHNICIAN_QUALIFICATION_REVIEW', 'REGION_READ', 'GIS_READ', 'FACILITY_READ', 'FACILITY_IMPORT', 'FAULT_CATEGORY_MANAGE', 'FAULT_REPORT_READ', 'WORK_ORDER_READ_SCOPED', 'WORK_ORDER_ACCEPTANCE_MANAGE', 'PREDICTION_READ', 'ALERT_READ'], authenticated: true, userId: 1, displayName: '测试管理员', roleCode: 'BUSINESS_ADMIN', expiresAt: '2099-01-01T00:00:00Z' }
async function mock(page: Page, initial = false) {
  let active = initial
  let denied = 0
  let loginStatus = 200
  await page.context().addCookies([{ name: 'XSRF-TOKEN', value: 'csrf-fixture', domain: '127.0.0.1', path: '/' }])
  await page.route('**/api/**', async route => {
    const req = route.request(), path = new URL(req.url()).pathname
    if (path === '/api/auth/csrf') return route.fulfill({ json: { data: true } })
    if (path === '/api/auth/session') return route.fulfill({ json: active ? admin : anon })
    if (path === '/api/auth/login') {
      expect(req.headers()['x-xsrf-token']).toBe('csrf-fixture')
      if (loginStatus !== 200) return route.fulfill({ status: loginStatus, json: { error: { code: 'AUTHENTICATION_FAILED' } } })
      active = true
      return route.fulfill({ json: admin })
    }
    if (path === '/api/auth/logout') {
      expect(req.headers()['x-xsrf-token']).toBe('csrf-fixture')
      active = false
      return route.fulfill({ status: 204 })
    }
    const fixtureRule = {
      id: 1, versionNo: 1, name: '默认预测规则', description: null,
      ruleConfig: { featureWeights: { F: 0.2, R: 0.2, W: 0.2, T: 0.2, A: 0.2 } },
      createdBy: 1, createdByName: '测试管理员', reason: '系统默认规则',
      createdAt: '2026-12-15T00:00:00Z', active: true, activatedAt: '2026-12-15T00:00:00Z'
    }
    if (path === '/api/fault-predictions/runs') return route.fulfill({ json: { data: [] } })
    if (path === '/api/prediction-rule-versions') return route.fulfill({
      json: { data: { items: [fixtureRule], total: 1, page: 1, size: 20 } }
    })
    if (path === '/api/prediction-rule-versions/active') return route.fulfill({ json: { data: fixtureRule } })
    if (denied) return route.fulfill({ status: denied, json: { error: { code: 'ACCESS_DENIED' } } })
    if (path === '/api/users') return route.fulfill({ json: { items: [], total: 0, page: 1, size: 20 } })
    if (path === '/api/admin/region-grants') return route.fulfill({ json: [] })
    if (path === '/api/gis/map' || path === '/api/gis/map-data') return route.fulfill({ json: { data: {
      generatedAt: '2026-12-14T00:00:00Z', roleCode: 'BUSINESS_ADMIN', filters: {},
      boundaries: { type: 'FeatureCollection', features: [] },
      facilities: { type: 'FeatureCollection', features: [] },
      workOrders: { type: 'FeatureCollection', features: [] },
      dataQualityIssues: { type: 'FeatureCollection', features: [] },
      summary: { boundaryCount: 0, facilityCount: 0, verifiedFacilityCount: 0, unverifiedFacilityCount: 0, workOrderCount: 0, openDataQualityIssueCount: 0 },
      basemap: { mode: 'LOCAL_VECTOR', externalTiles: false, notice: 'fixture' }
    } } })
    if (path === '/api/gis/heatmap') return route.fulfill({ json: { data: {
      generatedAt: '2026-12-14T00:00:00Z',
      period: { from: '2026-12-01T00:00:00Z', to: '2026-12-14T00:00:00Z', semantics: '[from,to)', timeZone: 'Asia/Shanghai' },
      metric: 'EVENT_COUNT', thresholds: [1, 3, 5, 10], regions: [],
      faultCategoryDistribution: [], trend: [],
      summary: { totalEventCount: 0, totalOpenWorkOrderCount: 0, aggregateEventRatePer100Facilities: 0, totalMetricValue: 0, metricLabel: '故障事件总量', suppressedRegionCount: 0, coordinateCoveragePercent: 0, metric: 'EVENT_COUNT', unit: '起故障事件' },
      notice: 'fixture'
    } } })
    return route.fulfill({ status: 404 })
  })
  return { deny: (status: number) => { denied = status }, loginStatus: (status: number) => { loginStatus = status }, expire: () => { active = false } }
}
test('anonymous deep link, login failure, successful login, reload, logout', async ({ page }) => {
  const server = await mock(page)
  await page.goto('/admin/users')
  await expect(page).toHaveURL(/\/login$/)
  server.loginStatus(401)
  await page.getByLabel('账号', { exact: true }).fill('admin')
  await page.getByLabel('密码', { exact: true }).fill('fixture-password')
  await page.getByRole('button', { name: '登录', exact: true }).click()
  await expect(page.getByRole('status')).toContainText('账号或密码错误')
  await expect(page.getByLabel('密码', { exact: true })).toHaveValue('')
  server.loginStatus(200)
  await page.getByLabel('密码', { exact: true }).fill('fixture-password')
  await page.getByRole('button', { name: '登录', exact: true }).click()
  await expect(page).toHaveURL(/\/admin$/)
  await page.getByText('人员与授权', {exact:true}).click()
  await page.getByRole('link', { name: '用户管理' }).click()
  await expect(page.getByRole('heading', { name: '用户管理' })).toBeVisible()
  await page.reload()
  await expect(page.getByRole('heading', { name: '用户管理' })).toBeVisible()
  await page.getByRole('button', { name: '退出登录' }).click()
  await expect(page).toHaveURL(/\/login$/)
  expect(await page.evaluate(() => [localStorage.length, sessionStorage.length])).toEqual([0, 0])
})
test('403 retains session, 401 clears it and removes admin content', async ({ page }) => {
  const server = await mock(page, true)
  await page.goto('/admin/users')
  await expect(page.getByRole('heading', { name: '用户管理' })).toBeVisible()
  server.deny(403)
  await page.getByRole('button', { name: '查询' }).click()
  await expect(page.getByRole('alert')).toContainText('服务器拒绝')
  await expect(page.getByRole('link', { name: '区域授权' })).toBeVisible()
  server.deny(401)
  server.expire()
  await page.getByRole('button', { name: '查询' }).click()
  await expect(page).toHaveURL(/\/login$/)
  await expect(page.getByRole('link', { name: '用户管理' })).toHaveCount(0)
})
test('role routes refuse mismatched menu without claiming server permission', async ({ page }) => {
  await page.route('**/api/auth/session', route => route.fulfill({ json: { ...admin, roleCode: 'TECHNICIAN' } }))
  await page.route('**/api/notifications?*',route=>route.fulfill({json:{data:{items:[],unreadCount:0,page:1,size:1}}}))
  await page.goto('/admin/grants')
  await expect(page).toHaveURL(/\/technician$/)
  await expect(page.getByRole('link', { name: '区域授权' })).toHaveCount(0)
  await expect(page.getByText('当前角色：维修人员')).toBeVisible()
})
test('anonymous session on explicit refresh returns to login', async ({ page }) => {
  const server = await mock(page, true)
  await page.goto('/admin')
  await expect(page.getByRole('heading', { name: /你好/ })).toBeVisible()
  server.expire()
  await page.getByRole('button', { name: '检查当前会话' }).click()
  await expect(page).toHaveURL(/\/login$/)
})

test('GIS dashboard renders scoped vector map and regional heatmap', async ({ page }) => {
  await mock(page, true)
  await page.goto('/admin/gis')
  await expect(page.getByRole('heading', { name: 'GIS 地图与区域热力分析' })).toBeVisible()
  await expect(page.getByRole('heading', { name: '校园空间分布' })).toBeVisible()
  await expect(page.getByRole('heading', { name: '区域热力统计' })).toBeVisible()
  await expect(page.locator('.map-empty')).toContainText('当前没有可绘制的空间要素。')
  await expect(page.getByText('地图仅使用本地 GeoJSON 和 Leaflet 矢量图层', { exact: false })).toBeVisible()
  await expect(page.locator('.leaflet-container')).toBeVisible()
  await expect(page.getByLabel('区域边界')).toBeChecked()
  await expect(page.getByLabel('设施点位')).toBeChecked()
  await expect(page.getByLabel('区域热力')).toBeVisible()
  await expect(page.getByLabel('风险设施（待接入）')).toBeDisabled()
  await expect(page.getByLabel('预警对象（待接入）')).toBeDisabled()
  await expect(page.locator('.echart-canvas')).toHaveCount(2)
  await expect(page.locator('.echart-canvas canvas')).toHaveCount(2)
  await expect(page.getByText('坐标已核验', { exact: true })).toBeVisible()
  await expect(page.getByText('坐标有效率', { exact: true }).first()).toBeVisible()
})

test('GIS region ID filter is shared by Leaflet map and ECharts heatmap requests', async ({ page }) => {
  await mock(page, true)
  const requests: Array<{ path: string; regionId: string | null }> = []
  page.on('request', request => {
    const url = new URL(request.url())
    if (url.pathname === '/api/gis/map-data' || url.pathname === '/api/gis/heatmap') {
      requests.push({ path: url.pathname, regionId: url.searchParams.get('regionId') })
    }
  })
  await page.goto('/admin/gis')
  await expect(page.getByRole('heading', { name: '区域热力统计' })).toBeVisible()
  await page.getByLabel('区域 ID').fill('101')
  await page.getByRole('button', { name: '应用筛选' }).click()
  await expect.poll(() => requests
    .filter(item => item.regionId === '101')
    .map(item => item.path)
    .sort()).toEqual(['/api/gis/heatmap', '/api/gis/map-data'])
})

test('non-admin GIS routes omit coordinate-quality metadata and indicators', async ({ page }) => {
  await mock(page, true)
  let roleCode = 'CAMPUS_USER'
  await page.route('**/api/auth/session', route => route.fulfill({
    json: { ...admin, displayName: '测试用户', roleCode },
  }))
  for (const [role, path] of [
    ['CAMPUS_USER', '/campus/gis'],
    ['TECHNICIAN', '/technician/gis'],
    ['ACCEPTOR', '/acceptor/gis'],
  ] as const) {
    roleCode = role
    await page.goto(path)
    await expect(page.getByRole('heading', { name: 'GIS 地图与区域热力分析' })).toBeVisible()
    await expect(page.getByText('坐标已核验', { exact: true })).toHaveCount(0)
    await expect(page.getByText('坐标有效率', { exact: true })).toHaveCount(0)
    await expect(page.getByText('待处理坐标问题', { exact: true })).toHaveCount(0)
  }
})

test('GIS map and heatmap catalog routes resolve to the admin dashboard', async ({ page }) => {
  await mock(page, true)
  await page.goto('/admin/gis/map')
  await expect(page.getByRole('heading', { name: 'GIS 地图与区域热力分析' })).toBeVisible()
  await page.goto('/admin/gis/heatmap')
  await expect(page.getByRole('heading', { name: '区域热力统计' })).toBeVisible()
})

test('custom GIS date range is shared by Leaflet map and ECharts heatmap queries', async ({ page }) => {
  await mock(page, true)
  const requests: Array<{ path: string; from: string | null; to: string | null }> = []
  page.on('request', request => {
    const url = new URL(request.url())
    if (url.pathname === '/api/gis/map-data' || url.pathname === '/api/gis/heatmap') {
      requests.push({ path: url.pathname, from: url.searchParams.get('from'), to: url.searchParams.get('to') })
    }
  })
  await page.goto('/admin/gis')
  await page.getByLabel('统计周期').selectOption('custom')
  await page.getByLabel('开始日期').fill('2026-12-01')
  await page.getByLabel('结束日期（不含）').fill('2026-12-14')
  await page.getByRole('button', { name: '应用筛选' }).click()
  const expectedFrom = new Date('2026-12-01T00:00:00+08:00').toISOString()
  const expectedTo = new Date('2026-12-14T00:00:00+08:00').toISOString()
  await expect.poll(() => requests
    .filter(item => item.from === expectedFrom && item.to === expectedTo)
    .map(item => item.path)
    .sort()).toEqual(['/api/gis/heatmap', '/api/gis/map-data'])
  const mapRequest = requests.filter(item => item.path === '/api/gis/map-data' && item.from === expectedFrom).at(-1)
  const heatRequest = requests.filter(item => item.path === '/api/gis/heatmap' && item.from === expectedFrom).at(-1)
  expect(mapRequest?.from).toBe(heatRequest?.from)
  expect(mapRequest?.to).toBe(heatRequest?.to)
})



test('business admin prediction center loads run history and active rule', async ({ page }) => {
  await mock(page, true)
  await page.goto('/admin/predictions')
  await expect(page.getByRole('heading', { name: '预测中心' })).toBeVisible()
  await expect(page.getByRole('heading', { name: '发起预测' })).toBeVisible()
  await expect(page.getByRole('heading', { name: '规则版本管理' })).toBeVisible()
  await expect(page.locator('.active-rule')).toContainText('默认预测规则')
})


test('business admin prediction center submits runs, reads facility history and activates a rule draft', async ({ page }) => {
  const anon = { authenticated: false, userId: null, displayName: null, roleCode: null, expiresAt: null }
  const adminSession = { permissions:admin.permissions, authenticated: true, userId: 1, displayName: '测试管理员', roleCode: 'BUSINESS_ADMIN', expiresAt: '2099-01-01T00:00:00Z' }
  await page.context().addCookies([{ name: 'XSRF-TOKEN', value: 'csrf-fixture', domain: '127.0.0.1', path: '/' }])

  const ruleConfig = {
    featureWeights: { F: 0.30, R: 0.25, W: 0.20, T: 0.15, A: 0.10 },
    minimumValidFeatures: 4,
    minimumObservationDays: 90,
    riskThresholds: { MEDIUM: 40, HIGH: 60, CRITICAL: 80 },
    featureSettings: {
      F: { windowDays: 90, scoreBands: [{ max: 0, score: 0 }, { max: 1, score: 20 }, { max: 2, score: 40 }, { max: 3, score: 60 }, { max: 4, score: 80 }, { max: 999999, score: 100 }] },
      R: { windowDays: 30, scoreBands: [{ max: 0, score: 0 }, { max: 1, score: 50 }, { max: 999999, score: 100 }] },
      W: { windowDays: 90, rejectionRatioWeight: 0.70, reworkCountWeight: 0.30, reworkScoreBands: [{ max: 0, score: 0 }, { max: 1, score: 50 }, { max: 999999, score: 100 }] },
      T: { periodType: 'MONTH', historyPeriods: 3, growthBands: [{ max: 0, score: 0 }, { max: 25, score: 25 }, { max: 50, score: 50 }, { max: 100, score: 75 }, { max: 999999, score: 100 }], zeroBaselineMinDelta: 2 },
      A: { ageWeight: 0.70, categoryRiskWeight: 0.30, categoryProfiles: {} },
    },
    forecast: { historyPeriods: 3, trendStdDevMultiplier: 2, minimumTrendEvents: 3, zeroStdDevMinDelta: 2, minimumRateDeltaPer100: 2 },
  }
  const fixtureRule = {
    id: 1, versionNo: 1, name: '课程版可解释基线 V1', description: '系统初始规则',
    ruleConfig, createdBy: null, createdByName: null, reason: 'V21 system baseline',
    createdAt: '2026-12-15T00:00:00Z', active: true, activatedAt: '2026-12-15T00:00:00Z',
  }
  const snapshot = {
    id: 501, snapshotType: 'FACILITY_RISK', facilityId: 42, regionId: 101,
    facilityCategoryId: 1, periodType: 'MONTH', periodStart: '2026-11-01',
    periodEnd: '2026-12-01', dataCutoffAt: '2026-12-15T00:00:00Z',
    sampleCount: 12, observationDays: 90, features: {}, featureScores: {}, weights: {},
    missingFeatures: [], riskScore: 82.5, riskLevel: 'CRITICAL', dataQualityStatus: 'SUFFICIENT',
    forecastValue: null, previousPeriodValue: null, mae: null, baselineMae: null,
    actualPeriods: [], forecastDetails: {}, ruleVersionId: 1, isSimulation: true,
    createdAt: '2026-12-15T00:00:00Z',
  }
  const run = {
    id: 101, runNo: 'PR-20261215-00000001', runType: 'FACILITY_RISK', runSource: 'MANUAL',
    scopeType: 'REGION', scopeRegionId: 101, scopeRegionIds: [101], scopeFacilityCategoryId: null,
    dataCutoffAt: '2026-12-15T00:00:00Z', periodType: 'MONTH', ruleVersionId: 1,
    isSimulation: true, status: 'SUCCEEDED', totalSampleCount: 1, processedCount: 1,
    excludedCount: 0, elapsedMs: 120, errorSummary: null,
    createdAt: '2026-12-15T00:00:00Z', startedAt: '2026-12-15T00:00:01Z',
    finishedAt: '2026-12-15T00:00:02Z',
  }
  const runDetail = { ...run, snapshotCount: 1, riskLevelCounts: { CRITICAL: 1 } }
  let runRows: typeof run[] = []
  let rules = [fixtureRule]
  let activeRule = fixtureRule
  let draftRule: typeof fixtureRule | null = null
  let authenticated = true

  await page.route('**/api/**', async route => {
    const request = route.request()
    const path = new URL(request.url()).pathname
    if (path === '/api/auth/csrf') return route.fulfill({ json: { data: true } })
    if (path === '/api/auth/session') return route.fulfill({ json: authenticated ? adminSession : anon })
    if (path === '/api/auth/logout') {
      authenticated = false
      return route.fulfill({ status: 204 })
    }
    if (path === '/api/fault-predictions/runs' && request.method() === 'GET') {
      return route.fulfill({ json: { data: runRows } })
    }
    if (path === '/api/fault-predictions/runs' && request.method() === 'POST') {
      const body = request.postDataJSON()
      expect(request.headers()['idempotency-key']).toBeTruthy()
      expect(body).toMatchObject({
        runType: 'FACILITY_RISK', scopeType: 'REGION', regionId: 101,
        facilityCategoryId: null, simulation: true,
      })
      runRows = [run]
      return route.fulfill({ status: 202, json: { data: runDetail } })
    }
    if (path === '/api/fault-predictions/runs/101' && request.method() === 'GET') {
      return route.fulfill({ json: { data: runDetail } })
    }
    if (path === '/api/fault-predictions/runs/101/snapshots' && request.method() === 'GET') {
      return route.fulfill({ json: { data: [snapshot] } })
    }
    if (path === '/api/fault-predictions/runs/101/alert-previews' && request.method() === 'GET') {
      return route.fulfill({ json: { data: {
        isSimulation: true, persisted: false, notificationsSent: false,
        totalSnapshots: 1, truncated: false, items: [],
        message: '模拟预警候选仅用于验证，不会写入正式预警记录或发送通知；风险分值不代表真实故障概率。',
      } } })
    }
    if (path === '/api/fault-predictions/facilities/42' && request.method() === 'GET') {
      return route.fulfill({ json: { data: {
        facilityId: 42, regionId: 101, facilityNo: 'FAC-00042', name: '中央图书馆',
        facilityCategoryId: 1, status: 'ACTIVE', riskHistory: [snapshot], latestRisk: snapshot,
      } } })
    }
    if (path === '/api/prediction-rule-versions' && request.method() === 'GET') {
      return route.fulfill({ json: { data: { items: rules, total: rules.length, page: 1, size: 20 } } })
    }
    if (path === '/api/prediction-rule-versions/active' && request.method() === 'GET') {
      return route.fulfill({ json: { data: activeRule } })
    }
    if (path === '/api/prediction-rule-versions' && request.method() === 'POST') {
      const body = request.postDataJSON()
      expect(body).toMatchObject({ name: '测试规则 V2', reason: '验证规则草稿创建' })
      draftRule = {
        ...fixtureRule, id: 2, versionNo: 2, name: body.name,
        description: body.description, ruleConfig: body.ruleConfig,
        reason: body.reason, active: false, activatedAt: null,
      }
      rules = [draftRule, fixtureRule]
      return route.fulfill({ status: 201, json: { data: draftRule } })
    }
    if (path === '/api/prediction-rule-versions/2/activations' && request.method() === 'POST') {
      const body = request.postDataJSON()
      expect(body).toMatchObject({ expectedActiveVersionId: 1, reason: '验证规则二次确认激活', confirmed: true })
      if (!draftRule) throw new Error('Rule draft must exist before activation.')
      activeRule = { ...draftRule, active: true, activatedAt: '2026-12-15T00:10:00Z' }
      rules = [activeRule, { ...fixtureRule, active: false }]
      return route.fulfill({ json: { data: activeRule } })
    }
    return route.fulfill({ status: 404, json: { error: { code: 'NOT_FOUND' } } })
  })

  await page.goto('/admin/predictions')
  await expect(page.getByRole('heading', { name: '预测中心' })).toBeVisible()
  await expect(page.getByText('暂无预测批次。')).toBeVisible()

  await page.getByLabel('预测范围').selectOption('REGION')
  await page.getByLabel('区域 ID').fill('101')
  await page.getByLabel('模拟运行（不作为正式业务结果）').check()
  await page.getByRole('button', { name: '提交预测任务' }).click()
  await expect(page.getByRole('status')).toContainText('预测批次已提交：PR-20261215-00000001')
  await expect(page.getByRole('heading', { name: '批次详情' })).toBeVisible()
  await expect(page.getByRole('cell', { name: 'PR-20261215-00000001' })).toBeVisible()
  await expect(page.getByText('设施 #42', { exact: true })).toBeVisible()
  await expect(page.getByText('严重风险：1')).toBeVisible()

  await page.getByLabel('设施 ID').fill('42')
  await page.getByRole('button', { name: '查询风险历史' }).click()
  await expect(page.getByRole('heading', { name: /中央图书馆/ })).toBeVisible()
  await expect(page.locator('.latest-risk')).toContainText('82.50')
  await expect(page.locator('.latest-risk')).toContainText('严重风险')

  await page.getByLabel('规则名称').fill('测试规则 V2')
  await page.getByLabel('说明').fill('预测中心 UI 端到端测试')
  await page.getByLabel('创建原因').fill('验证规则草稿创建')
  await page.getByRole('button', { name: '创建不可变草稿' }).click()
  await expect(page.getByRole('status')).toContainText('规则草稿已创建，版本号：2')
  await expect(page.getByLabel('规则版本')).toHaveValue('2')

  await page.getByLabel('激活原因').fill('验证规则二次确认激活')
  await page.getByLabel('我确认将所选版本设为当前生效规则').check()
  await page.getByRole('button', { name: '二次确认并激活' }).click()
  await expect(page.getByRole('status')).toContainText('规则版本 2 已激活。')
  await expect(page.locator('.active-rule')).toContainText('V2 · 测试规则 V2')
})


test('business admin alert desk deep-links to evidence and appends an idempotent action', async ({ page }) => {
  const adminSession = { permissions:admin.permissions,
    authenticated: true, userId: 1, displayName: '测试管理员',
    roleCode: 'BUSINESS_ADMIN', expiresAt: '2099-01-01T00:00:00Z',
  }
  await page.context().addCookies([{ name: 'XSRF-TOKEN', value: 'csrf-fixture', domain: '127.0.0.1', path: '/' }])

  let currentStatus: 'PENDING_CONFIRMATION' | 'CONFIRMED' = 'PENDING_CONFIRMATION'
  const listRequests: URL[] = []
  const alert = () => ({
    id: 77, alertNo: 'FA-20261215-000077', deduplicationKey: 'FACILITY:42:FACILITY_REPEAT_FAULT:9',
    targetType: 'FACILITY' as const, targetId: 42, targetRegionId: 101, targetRegionName: '东区',
    facilityCategoryId: 1, faultCategoryId: 9, alertType: 'FACILITY_REPEAT_FAULT' as const,
    status: currentStatus, riskScore: 83.5, riskLevel: 'HIGH' as const,
    triggerDetails: { explanation: '同一设施同一故障分类在观察窗口内重复发生。', windowDays: 30 },
    ruleVersionId: 3, latestSnapshotId: 501, lastPredictionRunId: 601, previousAlertId: null,
    firstTriggeredAt: '2026-12-14T02:00:00Z', lastTriggeredAt: '2026-12-15T02:00:00Z',
    occurrenceCount: 2, consecutiveBelowThresholdRuns: 0, resolvedAt: null, ignoredAt: null,
    createdAt: '2026-12-14T02:00:00Z', updatedAt: '2026-12-15T02:00:00Z',
  })
  type ActionFixture = {
    id: number; actionType: string; fromStatus: string | null; toStatus: string;
    reason: string; actionNote: string | null; actorId: number | null;
    actorName: string | null; createdAt: string;
  }
  const actionRows: ActionFixture[] = [{
    id: 900, actionType: 'SYSTEM_TRIGGERED', fromStatus: null,
    toStatus: 'PENDING_CONFIRMATION', reason: '预测规则触发重复故障预警。',
    actionNote: null, actorId: null, actorName: null, createdAt: '2026-12-15T02:00:00Z',
  }]
  const snapshotRows = [{
    id: 501, runId: 601, predictionSnapshotId: 401, riskScore: 83.5,
    riskLevel: 'HIGH', triggerDetails: { sameFacilitySameFaultCategoryNewWorkOrderCount: 2 },
    snapshotAt: '2026-12-15T02:00:00Z',
  }]

  await page.route('**/api/**', async route => {
    const request = route.request()
    const url = new URL(request.url())
    const path = url.pathname
    if (path === '/api/auth/csrf') return route.fulfill({ json: { data: true } })
    if (path === '/api/auth/session') return route.fulfill({ json: adminSession })
    if (path === '/api/fault-alerts' && request.method() === 'GET') {
      listRequests.push(url)
      return route.fulfill({ json: { data: { items: [alert()], total: 1, page: 1, size: 50 } } })
    }
    if (path === '/api/fault-alerts/77' && request.method() === 'GET') {
      return route.fulfill({ json: { data: alert() } })
    }
    if (path === '/api/fault-alerts/77/actions' && request.method() === 'GET') {
      return route.fulfill({ json: { data: actionRows } })
    }
    if (path === '/api/fault-alerts/77/snapshots' && request.method() === 'GET') {
      return route.fulfill({ json: { data: snapshotRows } })
    }
    if (path === '/api/fault-alerts/77/actions' && request.method() === 'POST') {
      expect(request.headers()['x-xsrf-token']).toBe('csrf-fixture')
      expect(request.headers()['idempotency-key']).toBeTruthy()
      expect(request.postDataJSON()).toMatchObject({
        actionType: 'CONFIRM', reason: '已核实现场重复故障，确认预警。', note: '安排维修人员复核。',
      })
      currentStatus = 'CONFIRMED'
      const action: ActionFixture = {
        id: 901, actionType: 'CONFIRM', fromStatus: 'PENDING_CONFIRMATION',
        toStatus: 'CONFIRMED', reason: '已核实现场重复故障，确认预警。',
        actionNote: '安排维修人员复核。', actorId: 1, actorName: '测试管理员',
        createdAt: '2026-12-15T03:00:00Z',
      }
      actionRows.push(action)
      return route.fulfill({ status: 201, json: { data: action } })
    }
    return route.fulfill({ status: 404, json: { error: { code: 'NOT_FOUND' } } })
  })

  await page.goto('/admin/alerts?alertId=77')
  await expect(page.getByRole('heading', { name: '故障预警中心' })).toBeVisible()
  await expect(page.getByRole('heading', { name: '重复故障' })).toBeVisible()
  await expect(page.getByText('FA-20261215-000077')).toBeVisible()
  await expect(page.getByText('同一设施同一故障分类在观察窗口内重复发生。')).toBeVisible()
  await expect(page.getByText('预测批次 #601')).toBeVisible()
  await expect(page.getByText('系统触发')).toBeVisible()

  await page.getByPlaceholder('填写核实依据或处置原因').fill('已核实现场重复故障，确认预警。')
  await page.getByPlaceholder('可填写后续跟进信息').fill('安排维修人员复核。')
  await page.getByRole('button', { name: '提交处置动作' }).click()
  await expect(page.getByRole('status')).toContainText('处置动作已记录')
  await expect(page.locator('.facts')).toContainText('已确认')
  await expect(page.getByText('已核实现场重复故障，确认预警。')).toBeVisible()
  await expect(page.getByText('安排维修人员复核。')).toBeVisible()

  await page.getByLabel('处置状态').selectOption('CONFIRMED')
  await page.getByLabel('预警类型').selectOption('FACILITY_REPEAT_FAULT')
  await page.getByLabel('区域 ID').fill('101')
  await page.getByRole('button', { name: '查询', exact: true }).click()
  await expect.poll(() => listRequests.at(-1)?.searchParams.get('status')).toBe('CONFIRMED')
  expect(listRequests.at(-1)?.searchParams.get('alertType')).toBe('FACILITY_REPEAT_FAULT')
  expect(listRequests.at(-1)?.searchParams.get('regionId')).toBe('101')
})


test('simulation region forecast labels trend-alert previews without creating live alerts', async ({ page }) => {
  const adminSession = { permissions:admin.permissions,
    authenticated: true, userId: 1, displayName: '测试管理员',
    roleCode: 'BUSINESS_ADMIN', expiresAt: '2099-01-01T00:00:00Z',
  }
  const rule = {
    id: 3, versionNo: 3, name: 'D7 模拟规则', description: null, ruleConfig: {},
    createdBy: 1, createdByName: '测试管理员', reason: '模拟验证', createdAt: '2026-12-15T00:00:00Z',
    active: true, activatedAt: '2026-12-15T00:00:00Z',
  }
  const run = {
    id: 601, runNo: 'PR-D7-SIM-0001', runType: 'REGION_FORECAST', runSource: 'MANUAL',
    scopeType: 'REGION', scopeRegionId: 101, scopeRegionIds: [101], scopeFacilityCategoryId: null,
    dataCutoffAt: '2026-12-15T00:00:00Z', periodType: 'MONTH', ruleVersionId: 3,
    isSimulation: true, status: 'SUCCEEDED', totalSampleCount: 1, processedCount: 1,
    excludedCount: 0, elapsedMs: 35, errorSummary: null, createdAt: '2026-12-15T00:01:00Z',
    startedAt: '2026-12-15T00:01:00Z', finishedAt: '2026-12-15T00:01:01Z',
  }
  const detail = { ...run, snapshotCount: 1, riskLevelCounts: { HIGH: 1 } }
  const regionSnapshot = {
    id: 702, snapshotType: 'REGION_FORECAST', facilityId: null, regionId: 101, facilityCategoryId: null,
    periodType: 'MONTH', periodStart: '2026-12-01', periodEnd: '2027-01-01',
    dataCutoffAt: '2026-12-15T00:00:00Z', sampleCount: 10, observationDays: 120,
    features: {}, featureScores: {}, weights: {}, missingFeatures: [],
    riskScore: null, riskLevel: 'HIGH', dataQualityStatus: 'SUFFICIENT',
    forecastValue: 12, previousPeriodValue: 9, mae: 2, baselineMae: 3,
    actualPeriods: [], forecastDetails: { trendAnomaly: true, regionHighRate: false },
    ruleVersionId: 3, isSimulation: true, createdAt: '2026-12-15T00:01:01Z',
  }
  const preview = {
    isSimulation: true, persisted: false, notificationsSent: false,
    totalSnapshots: 1, truncated: false,
    items: [{
      previewId: 'SIM-601-702-REGION_TREND_ANOMALY', runId: 601, snapshotId: 702,
      alertType: 'REGION_TREND_ANOMALY', targetType: 'REGION', targetId: 101, targetRegionId: 101,
      facilityCategoryId: null, faultCategoryId: null, riskLevel: 'HIGH', riskScore: null,
      ruleVersionId: 3, explanation: '区域故障量超过历史趋势异常阈值。',
      details: { trendAnomaly: true, scoreIsProbability: false },
      isSimulation: true, persisted: false, notificationsSent: false,
    }],
    message: '模拟预警候选仅用于验证，不会写入正式预警记录或发送通知；风险分值不代表真实故障概率。',
  }
  const liveAlertRequests: string[] = []
  await page.context().addCookies([{ name: 'XSRF-TOKEN', value: 'csrf-fixture', domain: '127.0.0.1', path: '/' }])
  await page.route('**/api/**', async route => {
    const request = route.request()
    const path = new URL(request.url()).pathname
    if (path === '/api/auth/csrf') return route.fulfill({ json: { data: true } })
    if (path === '/api/auth/session') return route.fulfill({ json: adminSession })
    if (path === '/api/fault-predictions/runs' && request.method() === 'GET') {
      return route.fulfill({ json: { data: [run] } })
    }
    if (path === '/api/fault-predictions/runs/601' && request.method() === 'GET') {
      return route.fulfill({ json: { data: detail } })
    }
    if (path === '/api/fault-predictions/runs/601/snapshots' && request.method() === 'GET') {
      return route.fulfill({ json: { data: [regionSnapshot] } })
    }
    if (path === '/api/fault-predictions/runs/601/alert-previews' && request.method() === 'GET') {
      return route.fulfill({ json: { data: preview } })
    }
    if (path === '/api/prediction-rule-versions' && request.method() === 'GET') {
      return route.fulfill({ json: { data: { items: [rule], total: 1, page: 1, size: 20 } } })
    }
    if (path === '/api/prediction-rule-versions/active' && request.method() === 'GET') {
      return route.fulfill({ json: { data: rule } })
    }
    if (path.startsWith('/api/fault-alerts')) liveAlertRequests.push(path)
    return route.fulfill({ status: 404, json: { error: { code: 'NOT_FOUND' } } })
  })

  await page.goto('/admin/predictions')
  await expect(page.getByRole('heading', { name: '预测中心' })).toBeVisible()
  await expect(page.getByText('模拟验证').first()).toBeVisible()
  await expect(page.getByRole('heading', { name: '模拟预警候选' })).toBeVisible()
  await expect(page.getByText('区域趋势异常')).toBeVisible()
  await expect(page.locator('.simulation-preview').getByRole('cell', { name: '区域 #101' })).toBeVisible()
  await expect(page.getByText('不代表真实故障概率')).toBeVisible()
  expect(liveAlertRequests).toEqual([])
})

test('预指派消息自动已读并定位只读工单', async ({page})=>{
  await mock(page,true)
  const task={workOrderId:235,workOrderNo:'WO-20261216-00000235',regionName:'北校区',facilityName:'路灯',status:'PENDING_DISPATCH'}
  const item={id:88,notificationCode:'ACCEPTANCE_ASSIGNED',title:'验收指派',message:task.workOrderNo,resourceType:'WORK_ORDER',resourceId:235,createdAt:'2026-12-16T10:00:00Z'}
  let read=false
  await page.route('**/api/auth/session',route=>route.fulfill({json:{...admin,roleCode:'ACCEPTOR'}}))
  await page.route('**/api/notifications?*',route=>route.fulfill({json:{data:{items:[{...item,readAt:read?item.createdAt:null}],unreadCount:read?0:1}}}))
  await page.route('**/api/notifications/88/read',route=>{read=true;return route.fulfill({json:{data:item}})})
  await page.route('**/api/acceptor/work-orders',route=>route.fulfill({json:{data:[],waiting:[task]}}))
  await page.goto('/acceptor/notifications')
  const actions=page.locator('.message-actions')
  await expect(actions.locator('button')).toHaveCount(2)
  expect(await actions.evaluate(el=>el.children[1].getBoundingClientRect().left-el.children[0].getBoundingClientRect().right)).toBe(6)
  await actions.getByText('跳转查看').click()
  await expect(page.locator('.detail-panel')).toContainText('待派发')
  expect(read).toBe(true)
  await expect(page.locator('.detail-panel button')).toHaveCount(0)
})
