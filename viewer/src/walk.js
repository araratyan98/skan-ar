import { WebGLRenderer, Scene, PerspectiveCamera, Vector3, Color } from 'three'
import { SparkRenderer, SplatMesh } from '@sparkjsdev/spark'
import { words } from './words.js'

const walk = window.WALK
const $ = id => document.getElementById(id)
const query = new URLSearchParams(location.search)
const memory = { get: () => { try { return localStorage.getItem('lang') } catch { return null } }, set: value => { try { localStorage.setItem('lang', value) } catch { /* private window */ } } }
let lang = query.get('lang') || memory.get() || (navigator.language || 'hy').slice(0, 2)
if (!words[lang]) lang = 'hy'
const say = key => words[lang][key]
const app = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.skan
const small = matchMedia('(pointer: coarse)').matches

// ---------- the way that was walked: only there does everything look real

const REACH = 0.45
const way = walk.path.map(p => new Vector3(...p))
const links = way.map((a, i) => way.flatMap((b, j) => {
  const far = Math.hypot(a.x - b.x, a.z - b.z)
  return i !== j && (Math.abs(i - j) === 1 || far < 0.5) && far < 1.5 && Math.abs(a.y - b.y) < 0.6 ? [[j, Math.max(far, 0.01)]] : []
}))
const nearest = place => {
  let best = 0; let least = Infinity
  way.forEach((p, i) => { const far = Math.hypot(p.x - place.x, p.z - place.z) + Math.abs(p.y - place.y) * 0.5; if (far < least) { least = far; best = i } })
  return best
}
/** Keeps a wish inside the band around the way, and at the height of a walking person. */
function hold (place) {
  const near = way[nearest(place)]
  const dx = place.x - near.x; const dz = place.z - near.z; const far = Math.hypot(dx, dz)
  if (far > REACH) { place.x = near.x + dx / far * REACH; place.z = near.z + dz / far * REACH }
  let sum = 0; let weight = 0
  for (const p of way) { const d = (p.x - place.x) ** 2 + (p.z - place.z) ** 2; if (d < 1 && Math.abs(p.y - place.y) < 0.8) { const w = 1 / (d + 0.05); sum += p.y * w; weight += w } }
  if (weight) place.y += (sum / weight - place.y) * 0.2
  return place
}
/** Shortest way along what was walked. */
function route (from, to) {
  const cost = new Array(way.length).fill(Infinity); const before = []; const open = new Set([from])
  cost[from] = 0
  while (open.size) {
    let here = null
    for (const i of open) if (here === null || cost[i] < cost[here]) here = i
    open.delete(here)
    if (here === to) break
    for (const [next, far] of links[here]) if (cost[here] + far < cost[next]) { cost[next] = cost[here] + far; before[next] = here; open.add(next) }
  }
  if (cost[to] === Infinity) return []
  const list = [to]
  while (list[0] !== from) list.unshift(before[list[0]])
  return list.map(i => way[i])
}

// ---------- stage

const renderer = new WebGLRenderer({ canvas: $('view'), antialias: false, powerPreference: 'high-performance', preserveDrawingBuffer: query.has('test') })
// Splats are soft anyway: full sharpness of a phone screen would only cost battery.
renderer.setPixelRatio(Math.min(devicePixelRatio, small ? 1.5 : 1.25))
const scene = new Scene()
scene.background = new Color('#0c0d10')
const camera = new PerspectiveCamera(70, 1, 0.03, 100)
let dirty = true
const spark = new SparkRenderer({ renderer, onDirty: () => { dirty = true }, maxStdDev: small ? Math.sqrt(6) : Math.sqrt(8) })
scene.add(spark)
const place = way[walk.start || 0].clone()
let yaw = walk.heading || 0; let pitch = 0; let zoom = 70
let steps = []; let touring = false
const push = new Vector3()

const waiting = {}
window.WALK_FILE = (name, data) => waiting[name](data)
const file = name => new Promise((resolve, reject) => {
  waiting[name] = resolve
  const tag = document.createElement('script')
  tag.src = `splats/${name}.js`
  tag.onload = () => tag.remove()
  tag.onerror = () => reject(new Error(name))
  document.head.append(tag)
})

async function open () {
  document.documentElement.style.setProperty('--accent', walk.accent || '#f5c518')
  label(); resize(); aim(); frame()
  // The part one stands in comes first, so that walking starts early.
  const parts = [...walk.parts].sort((a, b) => Math.hypot(a.x - place.x, a.z - place.z) - Math.hypot(b.x - place.x, b.z - place.z))
  for (const [index, part] of parts.entries()) {
    $('share').textContent = `${Math.round(index / parts.length * 100)}%`
    const text = await file(part.name)
    const raw = atob(text); const bytes = new Uint8Array(raw.length)
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
    const mesh = new SplatMesh({ fileBytes: bytes, fileType: 'spz' })
    await mesh.initialized
    scene.add(mesh)
    splats += mesh.splats ? mesh.splats.getNumSplats() : 0
    dirty = true
    $('loading').classList.add('corner')
  }
  $('loading').hidden = true
  if (app) app.postMessage({ kind: 'arrived', splats })
}
let splats = 0

const aim = () => {
  camera.position.copy(place)
  camera.rotation.set(pitch, -yaw, 0, 'YXZ')
  camera.fov = zoom
  camera.updateProjectionMatrix()
  dirty = true
}
function resize () {
  renderer.setSize(innerWidth, innerHeight, false)
  camera.aspect = innerWidth / innerHeight
  aim()
}
addEventListener('resize', resize)

let last = performance.now()
function frame (now = performance.now()) {
  requestAnimationFrame(frame)
  const passed = Math.min((now - last) / 1000, 0.1)
  last = now
  move(passed)
  if (!dirty) return
  dirty = false
  renderer.render(scene, camera)
}

const turned = angle => Math.atan2(Math.sin(angle), Math.cos(angle))
function move (passed) {
  const ahead = push.z + (keys.has('ArrowUp') || keys.has('KeyW') ? 1 : 0) - (keys.has('ArrowDown') || keys.has('KeyS') ? 1 : 0)
  const aside = push.x + (keys.has('KeyD') ? 1 : 0) - (keys.has('KeyA') ? 1 : 0)
  const spin = (keys.has('ArrowRight') ? 1 : 0) - (keys.has('ArrowLeft') ? 1 : 0)
  if (spin) { yaw += spin * passed * 1.6; aim() }
  if (Math.abs(ahead) + Math.abs(aside) > 0.02) {
    steps = []; stopTour()
    const pace = 1.4 * passed
    place.x += (Math.sin(yaw) * ahead + Math.cos(yaw) * aside) * pace
    place.z += (-Math.cos(yaw) * ahead + Math.sin(yaw) * aside) * pace
    hold(place); aim()
  } else if (steps.length) {
    let left = 1.25 * passed
    while (left > 0 && steps.length) {
      const next = steps[0]; const far = Math.hypot(next.x - place.x, next.z - place.z)
      if (far <= left) { place.copy(next); left -= far; steps.shift() } else {
        place.lerp(next, left / far); left = 0
      }
    }
    // On the tour one looks where one goes; after a tap the view stays as it is.
    const far = steps[Math.min(4, steps.length - 1)]
    if (touring && far && !drag) {
      const goal = Math.atan2(far.x - place.x, -(far.z - place.z))
      if (Math.hypot(far.x - place.x, far.z - place.z) > 0.25) { yaw += turned(goal - yaw) * Math.min(passed * 1.8, 1); pitch *= 1 - Math.min(passed, 1) }
    }
    if (!steps.length) stopTour()
    aim()
  }
}

// ---------- fingers, mouse, keys

const keys = new Set()
addEventListener('keydown', event => { if (/^(Arrow|Key[WASD])/.test(event.code)) { keys.add(event.code); event.preventDefault() } })
addEventListener('keyup', event => keys.delete(event.code))
addEventListener('blur', () => keys.clear())
const canvas = renderer.domElement; const touches = new Map()
let drag = null; let pinch = 0
canvas.addEventListener('pointerdown', event => {
  canvas.setPointerCapture(event.pointerId)
  touches.set(event.pointerId, event)
  drag = { moved: 0, time: performance.now(), many: touches.size > 1 }
})
canvas.addEventListener('pointermove', event => {
  const before = touches.get(event.pointerId)
  if (!before || !drag) return
  touches.set(event.pointerId, event)
  if (touches.size === 2) {
    const [a, b] = [...touches.values()]; const size = Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)
    if (pinch) { zoom = Math.min(Math.max(zoom * pinch / size, 35), 90); aim() }
    pinch = size
    return
  }
  const dx = event.clientX - before.clientX; const dy = event.clientY - before.clientY
  drag.moved += Math.abs(dx) + Math.abs(dy)
  const share = zoom / canvas.clientHeight * Math.PI / 180
  yaw -= dx * share
  pitch = Math.min(Math.max(pitch + dy * share, -1.4), 1.4)
  aim()
})
const lift = event => {
  touches.delete(event.pointerId)
  pinch = 0
  if (!drag || touches.size) return
  const { moved, time, many } = drag
  drag = null
  if (event.type === 'pointerup' && !many && moved < 8 && performance.now() - time < 500) goTowards(event.clientX, event.clientY)
}
canvas.addEventListener('pointerup', lift)
canvas.addEventListener('pointercancel', lift)
canvas.addEventListener('wheel', event => { event.preventDefault(); zoom = Math.min(Math.max(zoom * Math.exp(event.deltaY * 0.001), 35), 90); aim() }, { passive: false })

/** A tap means: over there. The best place of the way in that direction, up to a few steps off. */
function goTowards (x, y) {
  const bounds = canvas.getBoundingClientRect()
  const look = new Vector3((x - bounds.left) / bounds.width * 2 - 1, 1 - (y - bounds.top) / bounds.height * 2, 0.5).unproject(camera).sub(camera.position).normalize()
  // Where the finger meets the floor, but not more than four metres away.
  const wish = look.y < -0.12 ? Math.min(1.4 / -look.y, 4) : 4
  const flat = Math.hypot(look.x, look.z) || 1
  const spot = { x: place.x + look.x / flat * Math.min(wish * flat, 4), z: place.z + look.z / flat * Math.min(wish * flat, 4) }
  let best = -1; let least = Infinity
  way.forEach((p, i) => {
    const dx = p.x - place.x; const dz = p.z - place.z; const far = Math.hypot(dx, dz)
    if (far < 0.3 || far > 5) return
    const off = Math.abs(turned(Math.atan2(dx, -dz) - Math.atan2(look.x, -look.z)))
    if (off > 0.7) return
    const cost = Math.hypot(p.x - spot.x, p.z - spot.z) + off
    if (cost < least) { least = cost; best = i }
  })
  if (best < 0) return
  stopTour()
  steps = route(nearest(place), best)
}

const stick = $('stick'); const knob = $('knob')
const steer = event => {
  const box = stick.getBoundingClientRect(); const half = box.width / 2
  let x = (event.clientX - box.left - half) / half; let y = (event.clientY - box.top - half) / half
  const far = Math.hypot(x, y)
  if (far > 1) { x /= far; y /= far }
  push.set(x, 0, -y)
  knob.style.transform = `translate(${x * half * 0.6}px, ${y * half * 0.6}px)`
}
stick.addEventListener('pointerdown', event => { stick.setPointerCapture(event.pointerId); steer(event) })
stick.addEventListener('pointermove', event => { if (stick.hasPointerCapture(event.pointerId)) steer(event) })
const loose = () => { push.set(0, 0, 0); knob.style.transform = '' }
stick.addEventListener('pointerup', loose)
stick.addEventListener('pointercancel', loose)

// ---------- buttons

function stopTour () { touring = false; $('tour').classList.remove('on') }
$('tour').onclick = () => {
  if (touring) { steps = []; stopTour(); return }
  const from = nearest(place)
  const goal = from > way.length * 0.95 ? 0 : from
  steps = [...route(from, goal), ...way.slice(goal)]
  touring = true
  $('tour').classList.add('on')
}
$('full').hidden = !document.documentElement.requestFullscreen
$('full').onclick = () => document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen()
$('language').onclick = () => { const all = Object.keys(words); lang = all[(all.indexOf(lang) + 1) % all.length]; memory.set(lang); label() }
function label () {
  document.documentElement.lang = lang
  document.title = $('title').textContent = walk.title
  document.querySelectorAll('[data-say]').forEach(item => { item.textContent = say(item.dataset.say) })
  $('language').textContent = lang.toUpperCase()
  const link = walk.button && /^(https?:|tel:|mailto:)/i.test(walk.button.url)
  $('action').hidden = !link
  if (link) { $('action').textContent = walk.button.text || say('contact'); $('action').href = walk.button.url }
}
window.WALK_VIEW = {
  state: () => ({ place: place.toArray(), yaw, pitch, splats, steps: steps.length, touring, ready: $('loading').hidden }),
  look: (y, p) => { yaw = y; pitch = p; aim() },
  stand: (x, y, z) => { place.set(x, y, z); steps = []; aim() }
}
open().catch(error => {
  $('loading').hidden = false
  $('loading').textContent = say('lost')
  if (app) app.postMessage({ kind: 'failed', text: String(error) })
})
