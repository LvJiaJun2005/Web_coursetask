type Field = HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement
let sequence = 0
const hints = new WeakMap<Field, HTMLElement>()
function isField(target: EventTarget | null): target is Field {
  return target instanceof HTMLInputElement || target instanceof HTMLSelectElement || target instanceof HTMLTextAreaElement
}
function clear(field: Field) {
  const hint = hints.get(field)
  if (!hint) return
  hint.remove()
  hints.delete(field)
  field.removeAttribute('aria-invalid')
  field.removeAttribute('aria-errormessage')
  field.classList.remove('field-invalid')
}
export function mark(form: HTMLFormElement, selector: string, message: string, focus = true) {
  const field = form.querySelector(selector)
  if (isField(field)) show(field, message, focus)
}
function show(field: Field, message: string, focus: boolean) {
  clear(field)
  const hint = document.createElement('small')
  hint.id = 'validation-' + ++sequence
  hint.className = 'field-hint'
  hint.textContent = message
  hint.setAttribute('role','alert')
  field.setAttribute('aria-invalid','true')
  field.setAttribute('aria-errormessage',hint.id)
  field.classList.add('field-invalid')
  const anchor = field.closest('.secret') ?? field
  anchor.after(hint)
  hints.set(field,hint)
  if (focus) requestAnimationFrame(() => {
    if (!field.isConnected || !hints.has(field)) return
    field.focus({preventScroll:true})
    field.scrollIntoView({block:'center'})
  })
}
let first: Field | undefined
document.addEventListener('invalid', event => {
  const field = event.target
  if (!isField(field) || !field.form || event.defaultPrevented) return
  event.preventDefault()
  const v = field.validity
  const message = v.valueMissing ? (field instanceof HTMLSelectElement ? '请选择一项。' : '此项不能为空。')
    : v.tooShort && 'minLength' in field ? '请至少输入 ' + field.minLength + ' 个字符。'
    : v.patternMismatch ? field.title || field.getAttribute('placeholder') || '请检查输入格式。'
    : field.validationMessage
  if (!first) {
    first = field
    setTimeout(() => { first = undefined },0)
  }
  show(field, message, first === field)
},true)
for (const name of ['input','change']) document.addEventListener(name,event => {
  if (isField(event.target)) clear(event.target)
},true)
document.addEventListener('submit',event => {
  if (event.target instanceof HTMLFormElement) event.target.querySelectorAll('.field-invalid').forEach(el => {
    if (isField(el)) clear(el)
  })
},true)
