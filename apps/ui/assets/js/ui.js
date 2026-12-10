// The behaviour of the shared components (apps/ui), for every app's
// bundle: copy buttons, the menus of <details> (language, dropdown
// buttons), the phone menu, local times and date pickers, linked table rows, the theme
// switch. The contact fields, the rich text editor and the photo viewer
// are bundles of their own (contact_fields_page.js, rich_editor_page.js,
// photo_viewer_page.js): their libraries are large. Everything
// listens on the document or
// watches it, so it works on pages with and without LiveView; importing
// this module installs it once.
// ----------------------------------------------------------------
// the clipboard
// ----------------------------------------------------------------

// put text on the clipboard: the Clipboard API on secure pages, the
// old textarea + execCommand path elsewhere; done(ok) either way
export function copyText(text, done) {
  if (navigator.clipboard && window.isSecureContext) {
    navigator.clipboard.writeText(text).then(() => done(true), () => done(false))
  } else {
    const area = document.createElement("textarea")
    area.value = text
    area.style.position = "fixed"
    area.style.opacity = "0"
    document.body.appendChild(area)
    area.select()
    let ok = false
    try { ok = document.execCommand("copy") } catch (_e) { ok = false }
    area.remove()
    done(ok)
  }
}

// copy/1: [data-copy] buttons put their payload on the clipboard and
// say so for a moment, in the words the button carries
document.addEventListener("click", e => {
  const btn = e.target.closest("[data-copy]")
  if (!btn) return
  const idle = btn.dataset.labelCopy || btn.textContent
  const done = ok => {
    btn.classList.toggle("copied", ok)
    btn.textContent = ok ? (btn.dataset.labelCopied || idle) : idle
    setTimeout(() => {
      btn.classList.remove("copied")
      btn.textContent = idle
    }, 1500)
  }
  copyText(btn.dataset.copy, done)
})

// form_for's switch: its pills show only the blocks of the chosen group
document.addEventListener("change", e => {
  const form = e.target.form
  if (!form || !form.dataset.switch || e.target.name !== form.dataset.switch) return
  form.querySelectorAll(".f-block[data-group]").forEach(b => { b.hidden = b.dataset.group !== e.target.value })
  // a block switched off stays in sight, muted, locked on its off value
  form.querySelectorAll(".f-block[data-off]").forEach(b => {
    const off = b.dataset.off === e.target.value
    b.classList.toggle("off", off)
    const set = b.querySelector("fieldset.f-set")
    if (set) set.disabled = off
    const shown = off && b.dataset.offValue && b.querySelector(`input[value="${b.dataset.offValue}"]`)
    if (shown) shown.checked = true
  })
})

// remembered forms (form_for remember=key): what a person types stays in
// THEIR browser only and fills the same form's empty fields next time - a
// club asks the same questions at every spar. Never kept: hidden fields,
// files, passwords, the CSRF and bot-check tokens.
const REMEMBER = "ui-form:"
const kept = el =>
  el.name && !el.disabled && !/^(_|cf-)/.test(el.name) &&
  !["hidden", "file", "password", "submit", "button"].includes(el.type) &&
  !el.closest("[data-no-remember]")
const saveForm = form => {
  const data = {}
  for (const el of form.elements) {
    if (!kept(el)) continue
    if (el.type === "checkbox" || el.type === "radio") {
      if (el.checked) (data[el.name] ||= []).push(el.value)
    } else if (el.value !== "") data[el.name] = [el.value]
  }
  try { localStorage.setItem(REMEMBER + form.dataset.remember, JSON.stringify(data)) } catch (_e) {}
}
const restoreForm = form => {
  let data
  try { data = JSON.parse(localStorage.getItem(REMEMBER + form.dataset.remember) || "null") } catch (_e) {}
  if (!data) return
  const groups = new Set()
  for (const el of form.elements) {
    if (!kept(el) || !(el.name in data)) continue
    if (el.type === "checkbox" || el.type === "radio") {
      // a group someone already chose in (the page's own values) stays
      if (groups.has(el.name)) continue
      const named = [...form.elements].filter(o => o.name === el.name)
      if (named.some(o => o.checked)) { groups.add(el.name); continue }
      named.forEach(o => { o.checked = data[el.name].includes(o.value) })
      groups.add(el.name)
    } else if (el.value === "") el.value = data[el.name][0]
  }
}
const restoreForms = () => document.querySelectorAll("form[data-remember]").forEach(restoreForm)
document.addEventListener("input", e => { if (e.target.form?.dataset.remember) saveForm(e.target.form) })
document.addEventListener("change", e => { if (e.target.form?.dataset.remember) saveForm(e.target.form) })
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", restoreForms)
else restoreForms()
window.addEventListener("phx:page-loading-stop", restoreForms)

// image fields (Ui.Form :file): a chosen or dropped file shows at once,
// before the form is saved; Remove dims the image it will take away
const uploadOf = el => el.closest?.("[data-upload]")
const showUpload = (box, file) => {
  const img = box.querySelector("[data-upload-img]")
  const empty = box.querySelector("[data-upload-empty]")
  const name = box.querySelector("[data-upload-name]")
  const remove = box.querySelector("[data-upload-remove]")
  if (!file) return
  if (img.dataset.blob) URL.revokeObjectURL(img.dataset.blob)
  img.dataset.blob = img.src = URL.createObjectURL(file)
  img.hidden = false
  if (empty) empty.hidden = true
  if (name) name.textContent = `${file.name} - ${Math.ceil(file.size / 1024)} KB`
  if (remove) { remove.checked = false; box.classList.remove("removing") }
}
document.addEventListener("change", e => {
  const box = uploadOf(e.target)
  if (!box) return
  if (e.target.matches("[data-upload-input]")) showUpload(box, e.target.files[0])
  if (e.target.matches("[data-upload-remove]")) box.classList.toggle("removing", e.target.checked)
})
document.addEventListener("dragover", e => {
  const box = uploadOf(e.target)
  if (!box) return
  e.preventDefault()
  box.classList.add("drag")
})
document.addEventListener("dragleave", e => { uploadOf(e.target)?.classList.remove("drag") })
document.addEventListener("drop", e => {
  const box = uploadOf(e.target)
  if (!box) return
  e.preventDefault()
  box.classList.remove("drag")
  const input = box.querySelector("[data-upload-input]")
  const file = e.dataTransfer?.files?.[0]
  if (!input || !file) return
  const files = new DataTransfer()
  files.items.add(file)
  input.files = files.files
  showUpload(box, file)
})

// group pills (Ui.Components.group_pills): the chosen group's rows of
// the table show, the others hide - no reload
document.addEventListener("change", e => {
  const table = e.target.dataset?.showIn && document.getElementById(e.target.dataset.showIn)
  if (!table) return
  table.querySelectorAll("tr[data-group]").forEach(row => { row.hidden = row.dataset.group !== e.target.value })
})

// filters (form[data-autosubmit]): a select sends the form when it
// changes, a text field when the typing pauses; after the page comes
// back the field being typed in has the focus again, the caret at the end
const REFOCUS = "ui-autosubmit-focus"
let typing
const autosubmit = (form, field) => {
  try { if (field.id) sessionStorage.setItem(REFOCUS, field.id) } catch (_e) {}
  form.requestSubmit()
}
document.addEventListener("change", e => {
  const form = e.target.form
  if (form?.dataset.autosubmit !== undefined && e.target.tagName === "SELECT") form.requestSubmit()
})
document.addEventListener("input", e => {
  const form = e.target.form
  if (form?.dataset.autosubmit === undefined || e.target.tagName !== "INPUT") return
  clearTimeout(typing)
  typing = setTimeout(() => autosubmit(form, e.target), 500)
})
const refocus = () => {
  let id
  try { id = sessionStorage.getItem(REFOCUS); sessionStorage.removeItem(REFOCUS) } catch (_e) {}
  const field = id && document.getElementById(id)
  if (!field) return
  field.focus()
  field.setSelectionRange?.(field.value.length, field.value.length)
}
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", refocus)
else refocus()

// ----------------------------------------------------------------
// menus, linked rows
// ----------------------------------------------------------------

const MENUS = "details[data-langs][open], details[data-menu][open]"

// the language menu and dropdown buttons close on any click outside
// them or on Escape
document.addEventListener("click", e => {
  document.querySelectorAll(MENUS).forEach(d => { if (!d.contains(e.target)) d.open = false })
})
document.addEventListener("keydown", e => {
  if (e.key === "Escape") document.querySelectorAll(MENUS).forEach(d => { d.open = false })
})

// the phone menu: a site's links fold behind a Menu button
// ([data-nav-toggle], aria-controls naming the links). The open state
// lives on <html>, which LiveView never patches, so a server update
// cannot close it under the reader's thumb; a link in it, Escape or a
// LiveView navigation closes it
const setNav = open => {
  document.documentElement.classList.toggle("nav-open", open)
  document.querySelectorAll("[data-nav-toggle]").forEach(b => b.setAttribute("aria-expanded", String(open)))
}
document.addEventListener("click", e => {
  const toggle = e.target.closest("[data-nav-toggle]")
  if (toggle) return setNav(!document.documentElement.classList.contains("nav-open"))
  const menus = [...document.querySelectorAll("[data-nav-toggle]")]
    .map(b => document.getElementById(b.getAttribute("aria-controls"))).filter(Boolean)
  if (e.target.closest("a") && menus.some(m => m.contains(e.target))) setNav(false)
})
document.addEventListener("keydown", e => { if (e.key === "Escape") setNav(false) })
window.addEventListener("phx:page-loading-stop", () => setNav(false))

// a linked table row opens its page; links, buttons and fields inside
// keep their own click, and a text selection is left alone
document.addEventListener("click", e => {
  const row = e.target.closest("tr[data-href]")
  if (!row || e.target.closest("a, button, input, select, textarea, label")) return
  if (String(window.getSelection())) return
  if (e.metaKey || e.ctrlKey) window.open(row.dataset.href, "_blank")
  else window.location.assign(row.dataset.href)
})

// ----------------------------------------------------------------
// the theme switch: each click moves light -> auto -> dark; auto
// follows the system; the choice is kept in this browser under the
// button's data-theme-key
// ----------------------------------------------------------------

const THEMES = ["light", "auto", "dark"]
const themeKey = () => document.querySelector('[data-cycle="theme"]')?.dataset.themeKey || "theme"
const storedTheme = () => {
  try { return localStorage.getItem(themeKey()) || "auto" } catch (_e) { return "auto" }
}
const markTheme = () => {
  const current = storedTheme()
  document.querySelectorAll('[data-cycle="theme"]').forEach(b => {
    b.dataset.state = current
    const label = b.dataset["label" + current.charAt(0).toUpperCase() + current.slice(1)]
    if (label) b.setAttribute("aria-label", label)
  })
}
const applyTheme = choice => {
  if (choice === "auto") delete document.documentElement.dataset.theme
  else document.documentElement.dataset.theme = choice
  try {
    choice === "auto" ? localStorage.removeItem(themeKey()) : localStorage.setItem(themeKey(), choice)
  } catch (_e) { /* private mode */ }
  markTheme()
}
document.addEventListener("click", e => {
  if (e.target.closest('[data-cycle="theme"]')) applyTheme(THEMES[(THEMES.indexOf(storedTheme()) + 1) % THEMES.length])
})
window.addEventListener("phx:page-loading-stop", markTheme)

// ----------------------------------------------------------------
// times: the server sends UTC instants; they show in the account's
// time zone (<html data-tz>) or the device's, in the page's language
// ----------------------------------------------------------------

export const viewerZone = () => document.documentElement.dataset.tz || undefined
const viewerLocale = () => (document.documentElement.lang === "uk" ? "uk" : "en-GB")
const WHEN = {
  date: {day: "numeric", month: "short", year: "numeric"},
  day: {day: "numeric", month: "short"},
  datetime: {day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit"},
  short: {day: "numeric", month: "short", hour: "2-digit", minute: "2-digit"},
  weekday_time: {weekday: "short", hour: "2-digit", minute: "2-digit"},
  time: {hour: "2-digit", minute: "2-digit"},
}
export const formatWhen = (iso, as) =>
  new Intl.DateTimeFormat(viewerLocale(), {...WHEN[as], hour12: false, timeZone: viewerZone()}).format(new Date(iso))
export const clock = (iso) => formatWhen(iso, "time")

const zonedParts = (iso, zone) => {
  const parts = new Intl.DateTimeFormat("en-GB", {timeZone: zone, year: "numeric", month: "2-digit",
    day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23"}).formatToParts(new Date(iso))
  const p = Object.fromEntries(parts.map(part => [part.type, part.value]))
  return [`${p.year}-${p.month}-${p.day}`, `${p.hour}:${p.minute}`]
}

// a date and time typed in the viewer's zone, as the UTC "YYYY-MM-DD"
// and "HH:MM" the server stores
export const toUtcParts = (date, time, zone) => {
  const guess = new Date(`${date}T${time || "00:00"}:00Z`)
  const shown = new Date(guess.toLocaleString("en-US", {timeZone: zone || Intl.DateTimeFormat().resolvedOptions().timeZone}))
  const offset = shown.getTime() - new Date(guess.toLocaleString("en-US", {timeZone: "UTC"})).getTime()
  const utc = new Date(guess.getTime() - offset)
  return [utc.toISOString().slice(0, 10), utc.toISOString().slice(11, 16)]
}

// the date and time pickers arrive in the server's zone (the account's,
// else the deployment's); here they show the viewer's, and the form
// tells the server which zone they were typed in
const localizePickers = () => {
  const zone = viewerZone() || Intl.DateTimeFormat().resolvedOptions().timeZone
  document.querySelectorAll('.half > input[type="hidden"][name="zone"]').forEach(input => {
    if (input.value === zone) return
    const box = input.parentElement
    if (box.dataset.at) {
      const [date, time] = zonedParts(box.dataset.at, zone)
      box.querySelector('input[type="date"]').value = date
      box.querySelector('input[type="time"]').value = time
    }
    input.value = zone
  })
}

// an app's own fields that show times the same way (cab's prep end)
const localizers = []
export const addLocalizer = fn => { localizers.push(fn); fn() }

const localizeTimes = () => {
  document.querySelectorAll("time[data-when]").forEach(t => {
    const text = formatWhen(t.getAttribute("datetime"), t.dataset.when)
    if (t.textContent !== text) t.textContent = text
  })
  localizePickers()
  localizers.forEach(fn => fn())
}

// ----------------------------------------------------------------
// the contact fields, loaded when needed
// ----------------------------------------------------------------

// A page whose form has phone / e-mail / Telegram fields names the
// contact-fields bundle in <meta name="contact-fields-src"> instead of
// loading it: its phone library is large (about 46 KB over the wire).
// It loads once, when such a field comes near the screen or is touched;
// a number typed before it arrives is formatted when it does.
const CONTACT_FIELD = ".phonefield, [data-email], [data-telegram]"
let contactFieldsAsked = false

function loadContactFields() {
  if (contactFieldsAsked) return
  const src = document.querySelector('meta[name="contact-fields-src"]')?.content
  if (!src) return
  contactFieldsAsked = true
  const script = document.createElement("script")
  script.src = src
  document.head.appendChild(script)
}

function watchContactFields() {
  const fields = document.querySelectorAll(CONTACT_FIELD)
  if (!fields.length || !document.querySelector('meta[name="contact-fields-src"]')) return
  if ("IntersectionObserver" in window) {
    const seen = new IntersectionObserver(entries => {
      if (entries.some(e => e.isIntersecting)) { loadContactFields(); seen.disconnect() }
    }, {rootMargin: "300px"})
    fields.forEach(el => seen.observe(el))
  } else {
    loadContactFields()
  }
}

// touching a field before it came near the screen (a jump to it)
document.addEventListener("focusin", e => { if (e.target.closest?.(CONTACT_FIELD)) loadContactFields() })
document.addEventListener("pointerdown", e => { if (e.target.closest?.(CONTACT_FIELD)) loadContactFields() })

// ----------------------------------------------------------------
// the rich text editor, loaded when needed
// ----------------------------------------------------------------

// A page with a :rich form block names the editor's bundle in
// <meta name="rich-editor-src">; it loads at once when such a block is
// on the page (or arrives later), since the block is unusable without it
let richEditorAsked = false

function loadRichEditor() {
  if (richEditorAsked || !document.querySelector("[data-rich]")) return
  const src = document.querySelector('meta[name="rich-editor-src"]')?.content
  if (!src) return
  richEditorAsked = true
  const script = document.createElement("script")
  script.src = src
  document.head.appendChild(script)
}

// ----------------------------------------------------------------
// the photo viewer, loaded when needed
// ----------------------------------------------------------------

// A page whose images open full screen names the viewer's bundle in
// <meta name="photo-viewer-src"> (Ui.Components.photo_viewer/1); it
// loads at once when a [data-photos] block with images is on the page
let photoViewerAsked = false

function loadPhotoViewer() {
  if (photoViewerAsked || !document.querySelector("[data-photos] img")) return
  const src = document.querySelector('meta[name="photo-viewer-src"]')?.content
  if (!src) return
  photoViewerAsked = true
  const script = document.createElement("script")
  script.src = src
  document.head.appendChild(script)
}

// ----------------------------------------------------------------
// start: once the document is there
// ----------------------------------------------------------------

const start = () => {
  markTheme()
  watchContactFields()
  loadRichEditor()
  loadPhotoViewer()
  localizeTimes()
  // live updates re-render times in UTC; put them back in the viewer's
  // zone, and may bring a rich text block or photos
  new MutationObserver(() => { localizeTimes(); loadRichEditor(); loadPhotoViewer() }).observe(document.documentElement,
    {subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ["value"]})
}
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start)
else start()
