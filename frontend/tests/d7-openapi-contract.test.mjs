import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import yaml from 'js-yaml'

const root = new URL('../../', import.meta.url)
const read = path => readFileSync(new URL(path, root), 'utf8')
const document = yaml.load(read('docs/api/d7-openapi.yaml'))

function resolvePointer(ref) {
  assert.ok(ref.startsWith('#/'), `Only local OpenAPI references are expected: ${ref}`)
  return ref.slice(2).split('/').map(part => part.replace(/~1/g, '/').replace(/~0/g, '~'))
    .reduce((value, part) => value?.[part], document)
}

function collectRefs(value, refs = []) {
  if (Array.isArray(value)) {
    for (const item of value) collectRefs(item, refs)
  } else if (value && typeof value === 'object') {
    if (typeof value.$ref === 'string') refs.push(value.$ref)
    for (const child of Object.values(value)) collectRefs(child, refs)
  }
  return refs
}

const controllerGroups = [
  {
    file: 'backend/src/main/java/com/webcoursetask/platform/prediction/PredictionRuleController.java',
    base: '@RequestMapping("/api/prediction-rule-versions")',
    routes: [
      ['get', '/prediction-rule-versions', '@GetMapping'],
      ['post', '/prediction-rule-versions', '@PostMapping'],
      ['get', '/prediction-rule-versions/active', '@GetMapping("/active")'],
      ['post', '/prediction-rule-versions/{versionId}/activations', '@PostMapping("/{versionId}/activations")'],
    ],
  },
  {
    file: 'backend/src/main/java/com/webcoursetask/platform/prediction/PredictionRunController.java',
    base: '@RequestMapping("/api/fault-predictions")',
    routes: [
      ['post', '/fault-predictions/runs', '@PostMapping("/runs")'],
      ['get', '/fault-predictions/runs', '@GetMapping("/runs")'],
      ['get', '/fault-predictions/runs/{runId}', '@GetMapping("/runs/{runId}")'],
      ['get', '/fault-predictions/runs/{runId}/alert-previews', '@GetMapping("/runs/{runId}/alert-previews")'],
      ['get', '/fault-predictions/runs/{runId}/snapshots', '@GetMapping("/runs/{runId}/snapshots")'],
      ['get', '/fault-predictions/facilities/{facilityId}', '@GetMapping("/facilities/{facilityId}")'],
    ],
  },
  {
    file: 'backend/src/main/java/com/webcoursetask/platform/prediction/FaultAlertController.java',
    base: '@RequestMapping("/api/fault-alerts")',
    routes: [
      ['get', '/fault-alerts', '@GetMapping'],
      ['get', '/fault-alerts/{alertId}', '@GetMapping("/{alertId}")'],
      ['get', '/fault-alerts/{alertId}/actions', '@GetMapping("/{alertId}/actions")'],
      ['post', '/fault-alerts/{alertId}/actions', '@PostMapping("/{alertId}/actions")'],
      ['get', '/fault-alerts/{alertId}/snapshots', '@GetMapping("/{alertId}/snapshots")'],
    ],
  },
]

test('D7 OpenAPI 3.1 parses and every local reference resolves', () => {
  assert.equal(document.openapi, '3.1.0')
  assert.equal(document.servers[0].url, '/api')
  for (const ref of collectRefs(document)) {
    assert.notEqual(resolvePointer(ref), undefined, `Unresolved OpenAPI reference: ${ref}`)
  }
})

test('D7 contract paths and methods match the implemented Spring controllers', () => {
  const expected = []
  for (const group of controllerGroups) {
    const source = read(group.file)
    assert.ok(source.includes(group.base), `Controller base mapping changed: ${group.file}`)
    for (const [method, path, annotation] of group.routes) {
      assert.ok(source.includes(annotation), `Missing controller mapping ${annotation} in ${group.file}`)
      assert.ok(document.paths[path]?.[method], `OpenAPI operation missing: ${method.toUpperCase()} ${path}`)
      expected.push(`${method.toUpperCase()} ${path}`)
    }
  }
  const actual = Object.entries(document.paths).flatMap(([path, item]) =>
    Object.entries(item).filter(([method]) =>
      ['get', 'post', 'put', 'patch', 'delete', 'head', 'options', 'trace'].includes(method),
    ).map(([method]) => `${method.toUpperCase()} ${path}`),
  )
  assert.deepEqual(actual.sort(), expected.sort())
})

test('D7 operations have unique IDs, required path parameters, and JSON success envelopes', () => {
  const operationIds = []
  for (const [path, item] of Object.entries(document.paths)) {
    for (const [method, operation] of Object.entries(item)) {
      if (!['get', 'post', 'put', 'patch', 'delete', 'head', 'options', 'trace'].includes(method)) continue
      operationIds.push(operation.operationId)
      const parameters = [...(item.parameters || []), ...(operation.parameters || [])]
      for (const [, name] of path.matchAll(/\{([^}]+)\}/g)) {
        assert.ok(parameters.some(p => p.in === 'path' && p.name === name && p.required === true),
          `${method.toUpperCase()} ${path} must declare required path parameter ${name}`)
      }
      const successes = Object.entries(operation.responses || {}).filter(([status]) => /^2\d\d$/.test(status))
      assert.ok(successes.length, `${method.toUpperCase()} ${path} has no success response`)
      for (const [status, response] of successes) {
        assert.ok(response.content?.['application/json']?.schema,
          `${method.toUpperCase()} ${path} response ${status} must document its JSON schema`)
      }
      if (method === 'post') {
        const security = operation.security || document.security || []
        assert.ok(security.some(item => item.sessionCookie && item.csrfHeader),
          `POST ${path} must require session authentication and CSRF`)
        assert.equal(operation.requestBody?.required, true, `POST ${path} must require a request body`)
      }
    }
  }
  assert.ok(operationIds.every(Boolean))
  assert.equal(new Set(operationIds).size, operationIds.length)
  assert.equal(document.components.securitySchemes.sessionCookie.name, 'JSESSIONID')
  assert.equal(document.components.securitySchemes.csrfHeader.name, 'X-XSRF-TOKEN')
})

test('D7 documents validation and idempotent HTTP status behavior', () => {
  const rules = document.paths['/prediction-rule-versions']
  assert.ok(rules.get.responses['400'], 'Rule pagination validation must document HTTP 400')
  assert.ok(rules.post.responses['201'])
  assert.ok(rules.post.responses['422'])
  assert.ok(document.paths['/prediction-rule-versions/{versionId}/activations'].post.responses['428'])
  assert.ok(document.paths['/fault-predictions/runs'].post.responses['202'])
  const action = document.paths['/fault-alerts/{alertId}/actions'].post.responses
  assert.ok(action['201'], 'A newly appended alert action returns HTTP 201')
  assert.ok(action['200'], 'An idempotent replay returns HTTP 200')
  assert.ok(action['409'], 'A conflicting idempotency replay returns HTTP 409')
  assert.deepEqual(document.components.schemas.CreatePredictionRunRequest.required, ['runType', 'scopeType'])
  assert.deepEqual(document.components.schemas.CreateFaultAlertActionRequest.required, ['actionType', 'reason'])
  assert.deepEqual(document.components.schemas.ActivateRuleRequest.required,
    ['expectedActiveVersionId', 'reason', 'confirmed'])
})

test('D7 request schemas stay aligned with the Java request records', () => {
  const runService = read('backend/src/main/java/com/webcoursetask/platform/prediction/PredictionRunService.java')
  const ruleService = read('backend/src/main/java/com/webcoursetask/platform/prediction/PredictionRuleService.java')
  const alertService = read('backend/src/main/java/com/webcoursetask/platform/prediction/FaultAlertService.java')
  assert.match(runService, /record CreateRunRequest\(String runType, String scopeType, Long regionId,\s*Long facilityCategoryId, String dataCutoffAt, Boolean simulation\)/)
  assert.match(ruleService, /record CreateRuleRequest\(String name, String description, .*ruleConfig, String reason\)/)
  assert.match(alertService, /record ActionRequest\(String actionType, String reason, String note\)/)
  for (const field of ['runType', 'scopeType', 'regionId', 'facilityCategoryId', 'dataCutoffAt', 'simulation']) {
    assert.ok(document.components.schemas.CreatePredictionRunRequest.properties[field], `Missing run request field ${field}`)
  }
  for (const field of ['actionType', 'reason', 'note']) {
    assert.ok(document.components.schemas.CreateFaultAlertActionRequest.properties[field], `Missing alert action field ${field}`)
  }
})
