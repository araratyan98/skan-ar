import {
  WebGLRenderer, Scene, PerspectiveCamera, BufferGeometry, BufferAttribute, ShaderMaterial, Mesh, Texture, Vector3, LinearFilter, LinearMipmapLinearFilter,
  ClampToEdgeWrapping, SRGBColorSpace, RingGeometry, MeshBasicMaterial, DoubleSide, BackSide, SphereGeometry, BufferGeometry as Lines, Line, LineBasicMaterial, Color, Vector4
} from 'three'
import { words } from './words.js'

const tour = window.TOUR
const $ = id => document.getElementById(id)
const query = new URLSearchParams(location.search)
const memory = { get: () => { try { return localStorage.getItem('lang') } catch { return null } }, set: value => { try { localStorage.setItem('lang', value) } catch { /* private window */ } } }
let lang = query.get('lang') || memory.get() || (navigator.language || 'hy').slice(0, 2)
if (!words[lang]) lang = 'hy'
const say = key => words[lang][key]
const small = matchMedia('(pointer: coarse)').matches
const editor = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.skan

// ---------- files: scripts, so that the folder also opens by a double click

const waiting = {}
window.TOUR_FILE = (name, data) => { waiting[name] && waiting[name](data) }
const files = {}
function file (name) {
  return files[name] || (files[name] = new Promise((resolve, reject) => {
    waiting[name] = resolve
    const tag = document.createElement('script')
    tag.src = `photos/${name}.js`
    tag.onerror = () => { delete files[name]; tag.remove(); reject(new Error(name)) }
    tag.onload = () => tag.remove()
    document.head.append(tag)
  }))
}

async function texture (address, fine) {
  const image = new Image()
  image.src = address
  await image.decode()
  // Phones run out of memory, and old ones cannot hold large pictures at all.
  const most = Math.min(renderer.capabilities.maxTextureSize, small ? 6144 : 8192)
  let source = image
  if (image.naturalWidth > most) {
    source = document.createElement('canvas')
    source.width = most; source.height = most / 2
    source.getContext('2d').drawImage(image, 0, 0, most, most / 2)
  }
  const result = new Texture(source)
  result.colorSpace = SRGBColorSpace
  result.magFilter = LinearFilter
  // Seen from far away or on a coarse screen a fine picture would glitter without smaller versions.
  result.minFilter = fine ? LinearMipmapLinearFilter : LinearFilter
  result.generateMipmaps = !!fine
  if (fine) result.anisotropy = Math.min(4, renderer.capabilities.getMaxAnisotropy())
  result.wrapS = result.wrapT = ClampToEdgeWrapping
  result.needsUpdate = true
  return result
}

// ---------- one round picture as a shape with depth

const direction = (u, v, out = new Vector3()) => {
  const turn = (u - 0.5) * 2 * Math.PI; const rise = (0.5 - v) * Math.PI
  return out.set(Math.sin(turn) * Math.cos(rise), Math.sin(rise), -Math.cos(turn) * Math.cos(rise))
}
const place = way => {
  const size = way.length()
  return [Math.atan2(way.x, -way.z) / (2 * Math.PI) + 0.5, 0.5 - Math.asin(way.y / size) / Math.PI]
}

const shader = {
  vertexShader: `varying vec3 spot; void main() { spot = position; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }`,
  fragmentShader: `uniform sampler2D map; uniform float opacity; uniform float dim; varying vec3 spot;
    void main() { vec3 way = normalize(spot);
      vec2 at = vec2(atan(way.x, -way.z) / 6.28318530718 + .5, .5 + asin(clamp(way.y, -1., 1.)) / 3.14159265359);
      gl_FragColor = vec4(texture2D(map, at).rgb * dim, opacity);
      #include <colorspace_fragment>
    }`
}

/** One square of the full-size picture, laid exactly over the same part of the shape. */
const tileShader = {
  vertexShader: shader.vertexShader,
  fragmentShader: `uniform sampler2D map; uniform float opacity; uniform vec4 part; varying vec3 spot;
    void main() { vec3 way = normalize(spot);
      vec2 at = vec2(atan(way.x, -way.z) / 6.28318530718 + .5, .5 - asin(clamp(way.y, -1., 1.)) / 3.14159265359);
      vec2 dx = dFdx(at), dy = dFdy(at);
      dx.x -= floor(dx.x + .5); dy.x -= floor(dy.x + .5);
      vec2 local = at - part.xy;
      local.x -= floor(local.x - part.z * .5 + .5);
      local /= part.zw; dx /= part.zw; dy /= part.zw;
      local.y = 1. - local.y; dx.y = -dx.y; dy.y = -dy.y;
      gl_FragColor = vec4(textureGrad(map, clamp(local, .0003, .9997), dx, dy).rgb, opacity);
      #include <colorspace_fragment>
    }`
}

class Point {
  constructor (info) {
    Object.assign(this, info)
    this.eye = new Vector3(...info.eye)
    this.foot = new Vector3(info.eye[0], info.floor, info.eye[2])
  }

  depthAt (way) {
    const [u, v] = place(way)
    const w = this.depthWidth; const h = w / 2
    return this.depth[Math.min(Math.floor(v * h), h - 1) * w + Math.floor(u * w) % w] / 1000
  }

  ready () {
    return this.loading || (this.loading = file(`${this.id}-s`).then(async data => {
      const raw = atob(data.depth); const bytes = new Uint8Array(raw.length)
      for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
      this.depth = new Uint16Array(bytes.buffer)
      this.depthWidth = Math.sqrt(this.depth.length * 2)
      this.thumbnail = data.photo
      this.map = await texture(data.photo)
      this.build()
      return this
    }).catch(error => { this.loading = null; throw error }))
  }

  /** Swaps in the sharp picture once it is there. */
  sharpen () {
    if (this.sharp) return
    this.sharp = file(`${this.id}`).then(async data => {
      const map = await texture(data.photo)
      delete files[this.id]
      renderer.initTexture(map)
      this.material.uniforms.map.value = map
      this.big = map
      draw()
    }).catch(() => { this.sharp = null })
  }

  /** Phones have little memory: far away points go back to their small picture. */
  soften () {
    if (!this.big) return
    this.material.uniforms.map.value = this.map
    this.big.dispose()
    this.big = this.sharp = null
  }

  /** Loads the squares that are in view, and lets go of those that have not been for longest. */
  async detail () {
    if (!this.tiles || !this.mesh || this.fetching || above || walking || current !== this) return
    const had = this.map.image.width; const base = (this.big ? this.big.image.width : had) / 360
    if (innerHeight * renderer.getPixelRatio() / zoom < base * 1.05) return
    this.squares ||= new Map()
    const wanted = new Map(); const way = new Vector3(); const stamp = performance.now()
    for (let y = -4; y <= 4; y++) {
      for (let x = -4; x <= 4; x++) {
        way.set(x / 4, y / 4, 0.5).unproject(camera).sub(camera.position).normalize()
        const [u, v] = place(way); const column = Math.floor(u * this.tiles) % this.tiles; const row = Math.min(Math.floor(v * this.tiles / 2), this.tiles / 2 - 1)
        const name = `${this.id}-${column}-${row}`; const cost = x * x + y * y
        if (!wanted.has(name) || wanted.get(name).cost > cost) wanted.set(name, { column, row, cost })
      }
    }
    for (const name of wanted.keys()) if (this.squares.has(name)) this.squares.get(name).seen = stamp
    const next = [...wanted].filter(([name]) => !this.squares.has(name)).sort((a, b) => a[1].cost - b[1].cost)[0]
    if (!next) return
    this.fetching = true
    try {
      const [name, { column, row }] = next
      const data = await file(name)
      delete files[name]
      const map = await texture(data.photo, true)
      if (current !== this) { map.dispose(); return }
      renderer.initTexture(map)
      this.lay(name, column, row, map)
      const most = small ? 10 : 24
      const old = [...this.squares].filter(([other]) => !wanted.has(other)).sort((a, b) => a[1].seen - b[1].seen)
      while (this.squares.size > most && old.length) this.lift(old.shift()[0])
    } catch { this.squares.set(next[0], { seen: Infinity }) } finally { this.fetching = false; this.looked = 0; draw() }
  }

  lay (name, column, row, map) {
    const across = 256 / this.tiles; const geometry = new BufferGeometry()
    geometry.setAttribute('position', this.mesh.geometry.getAttribute('position'))
    const index = []
    for (let y = row * across; y < (row + 1) * across; y++) {
      for (let x = column * across; x < (column + 1) * across; x++) {
        const i = y * 257 + x
        if (y > 0) index.push(i, i + 1, i + 258)
        if (y < 127) index.push(i, i + 258, i + 257)
      }
    }
    geometry.setIndex(index)
    const part = new Vector4(column / this.tiles, row / this.tiles * 2, 1 / this.tiles, 2 / this.tiles)
    const material = new ShaderMaterial({ ...tileShader, transparent: true, depthWrite: false, side: DoubleSide, uniforms: { map: { value: map }, opacity: { value: 0 }, part: { value: part } } })
    const mesh = new Mesh(geometry, material)
    mesh.frustumCulled = false
    mesh.renderOrder = 1
    this.mesh.add(mesh)
    this.squares.set(name, { mesh, map, seen: performance.now() })
    animate(250, t => { material.uniforms.opacity.value = t })
  }

  lift (name) {
    const square = this.squares.get(name)
    this.squares.delete(name)
    if (!square.mesh) return
    this.mesh.remove(square.mesh)
    square.mesh.geometry.dispose(); square.mesh.material.dispose(); square.map.dispose()
  }

  bare () { if (this.squares) [...this.squares.keys()].forEach(name => this.lift(name)) }

  build () {
    const w = 256; const h = 128
    const places = new Float32Array((w + 1) * (h + 1) * 3); const way = new Vector3()
    for (let y = 0; y <= h; y++) {
      for (let x = 0; x <= w; x++) {
        direction(x / w, y / h, way)
        const far = this.depthAt(direction(((x % w) + 0.001) / w, Math.min(Math.max(y / h, 0.002), 0.998), new Vector3()))
        way.multiplyScalar(Math.max(far, 0.3)).toArray(places, (y * (w + 1) + x) * 3)
      }
    }
    const all = []; const mine = []
    const a = new Vector3(); const b = new Vector3(); const c = new Vector3(); const middle = new Vector3()
    const others = points.filter(p => p !== this)
    const add = (i, j, k) => {
      all.push(i, j, k)
      a.fromArray(places, i * 3); b.fromArray(places, j * 3); c.fromArray(places, k * 3)
      const [near, far] = [Math.min(a.length(), b.length(), c.length()), Math.max(a.length(), b.length(), c.length())]
      middle.copy(a).add(b).add(c).divideScalar(3)
      if (far > near * 1.25 + 0.15 || far > 6) return
      // Seen from above, every spot is shown by the point that stood nearest to it.
      const reach = Math.hypot(middle.x, middle.z)
      middle.add(this.eye)
      if (others.some(p => Math.hypot(middle.x - p.eye.x, middle.z - p.eye.z) < reach - 0.12 && Math.abs(p.eye.y - this.eye.y) < 1)) return
      mine.push(i, j, k)
    }
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * (w + 1) + x
        if (y > 0) add(i, i + 1, i + w + 2)
        if (y < h - 1) add(i, i + w + 2, i + w + 1)
      }
    }
    const shape = index => {
      const geometry = new BufferGeometry()
      geometry.setAttribute('position', new BufferAttribute(places, 3))
      geometry.setIndex(index)
      return geometry
    }
    this.material = new ShaderMaterial({ ...shader, transparent: true, side: DoubleSide, uniforms: { map: { value: this.map }, opacity: { value: 1 }, dim: { value: 1 } } })
    this.mesh = new Mesh(shape(all), this.material)
    this.mesh.position.copy(this.eye)
    this.mesh.frustumCulled = false
    const flat = new ShaderMaterial({ ...shader, side: BackSide, uniforms: { map: { value: this.map }, opacity: { value: 1 }, dim: { value: 1 } } })
    this.model = new Mesh(shape(mine), flat)
    this.model.position.copy(this.eye)
    house.add(this.model)
  }
}

// ---------- stage

const renderer = new WebGLRenderer({ canvas: $('view'), antialias: true, powerPreference: 'high-performance', preserveDrawingBuffer: query.has('test') })
renderer.setPixelRatio(Math.min(devicePixelRatio, 2))
renderer.autoClear = false
renderer.setClearColor(new Color('#0c0d10'))
const camera = new PerspectiveCamera(75, 1, 0.05, 500)
const house = new Scene(); const now = new Scene(); const next = new Scene(); const marks = new Scene()
const points = tour.points.map(info => new Point(info))
const byId = id => points.find(p => p.id === id)

let current = null; let walking = null
let yaw = 0; let pitch = 0; let zoom = 75
let above = true; let orbit = { turn: 0.6, tilt: 0.95, far: 20, middle: new Vector3() }
let spinning = true
let dirty = true
const draw = () => { dirty = true }

const box = () => {
  const xs = points.map(p => p.eye.x); const zs = points.map(p => p.eye.z)
  const [x0, x1, z0, z1] = [Math.min(...xs), Math.max(...xs), Math.min(...zs), Math.max(...zs)]
  orbit.middle.set((x0 + x1) / 2, points[0].floor, (z0 + z1) / 2)
  orbit.far = Math.max(x1 - x0, z1 - z0, 3) * 1.2 + 8
}

const aim = () => {
  if (above) {
    const { turn, tilt, far, middle } = orbit
    const reach = far * (camera.aspect < 1 ? 1 / Math.max(camera.aspect, 0.5) : 1)
    camera.position.set(Math.sin(turn) * Math.cos(tilt), Math.sin(tilt), Math.cos(turn) * Math.cos(tilt)).multiplyScalar(reach).add(middle)
    camera.lookAt(middle)
    camera.fov = 45
  } else {
    camera.rotation.set(pitch, -yaw, 0, 'YXZ')
    camera.fov = zoom
  }
  camera.updateProjectionMatrix()
}

const ease = t => t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2
const turned = angle => Math.atan2(Math.sin(angle), Math.cos(angle))

// ---------- walking

async function walk (point, look) {
  if (walking || !point || (point === current && !above)) return
  walking = { point }
  spinning = false
  document.body.classList.add('busy')
  try { await point.ready() } catch { walking = null; document.body.classList.remove('busy'); note(say('lost')); return }
  document.body.classList.remove('busy')
  point.sharpen()
  const start = camera.position.clone(); const from = current; const fromAbove = above
  const begin = { yaw, pitch, turn: camera.quaternion.clone() }
  next.clear()
  if (!fromAbove) next.add(point.mesh)
  point.material.uniforms.opacity.value = 0
  point.material.depthWrite = true
  const goal = look === undefined ? yaw : look
  const time = fromAbove ? 2200 : 500 + Math.min(start.distanceTo(point.eye) * 170, 900)
  await animate(time, t => {
    const s = ease(t)
    if (fromAbove) {
      camera.position.lerpVectors(start, point.eye, s)
      camera.position.y += Math.sin(Math.PI * s) * -0.2
      const end = camera.clone(); end.rotation.set(0, -goal, 0, 'YXZ')
      camera.quaternion.slerpQuaternions(begin.turn, end.quaternion, Math.min(s * 1.05, 1))
      camera.fov = 45 + (75 - 45) * s
      camera.updateProjectionMatrix()
    } else {
      camera.position.lerpVectors(start, point.eye, s)
      yaw = begin.yaw + turned(goal - begin.yaw) * s
      if (look !== undefined) pitch = begin.pitch * (1 - s)
      aim()
      // The new picture takes over in the middle of the step, where both fit equally well.
      point.material.uniforms.opacity.value = Math.min(Math.max((s - 0.2) / 0.6, 0), 1)
    }
  })
  above = false
  if (fromAbove) { yaw = goal; pitch = 0; zoom = 75 }
  now.clear(); next.clear()
  now.add(point.mesh)
  point.material.uniforms.opacity.value = 1
  current = point
  walking = null
  camera.position.copy(point.eye)
  aim()
  arrive(from)
}

function arrive (from) {
  if (from && from !== current) from.bare()
  document.body.classList.remove('above')
  $('here').textContent = current.name || ''
  $('here').hidden = !current.name
  rings()
  const near = [...points].sort((a, b) => a.eye.distanceTo(current.eye) - b.eye.distanceTo(current.eye))
  near.slice(1, 6).forEach(p => p.ready().catch(() => {}))
  near.slice(small ? 1 : 4).forEach(p => p.soften())
  if (editor) editor.postMessage({ kind: 'arrived', point: current.id })
  draw()
}

let running = 0
function animate (time, step) {
  running++
  return new Promise(resolve => {
    const start = performance.now()
    const tick = clock => {
      const t = Math.min(Math.max((clock - start) / time, 0), 1)
      step(t); draw()
      if (t < 1) requestAnimationFrame(tick); else { running--; resolve() }
    }
    requestAnimationFrame(tick)
  })
}

/** Is a point in view from here, with nothing standing between? */
const sees = point => {
  const way = point.foot.clone().lerp(point.eye, 0.55).sub(current.eye)
  return current.depthAt(way) > way.length() - 0.7
}

const ringShape = new RingGeometry(0.17, 0.23, 40).rotateX(-Math.PI / 2)
function rings () {
  marks.clear()
  for (const point of points) {
    if (point === current) continue
    const far = point.eye.distanceTo(current.eye)
    if (far > 9 || !sees(point)) continue
    const ring = new Mesh(ringShape, new MeshBasicMaterial({ color: '#ffffff', transparent: true, opacity: Math.min(0.95, 3.2 / far), depthTest: false }))
    ring.position.copy(point.foot)
    ring.userData.point = point
    marks.add(ring)
  }
  if (ruler.length) drawRuler()
}

const lookAt = (x, y) => {
  const bounds = renderer.domElement.getBoundingClientRect()
  const way = new Vector3((x - bounds.left) / bounds.width * 2 - 1, 1 - (y - bounds.top) / bounds.height * 2, 0.5)
  return way.unproject(camera).sub(camera.position).normalize()
}

/** The point meant by a click: its own ring, or the best one towards the clicked spot. */
function chosen (way) {
  let best = null; let least = Infinity
  const spot = way.clone().multiplyScalar(current.depthAt(way)).add(current.eye)
  for (const point of points) {
    if (point === current || !sees(point)) continue
    const ring = point.foot.clone().sub(current.eye)
    if (ring.angleTo(way) < 0.09) return point
    const flat = new Vector3(ring.x, 0, ring.z); const heading = new Vector3(way.x, 0, way.z)
    if (flat.length() > 12 || flat.angleTo(heading) > 0.65) continue
    const cost = Math.hypot(point.eye.x - spot.x, point.eye.z - spot.z) + flat.angleTo(heading) * 2
    if (cost < least) { least = cost; best = point }
  }
  return best
}

// ---------- measuring

let measuring = false; let ruler = []
function measure (way) {
  if (ruler.length === 2) ruler = []
  ruler.push(way.clone().multiplyScalar(current.depthAt(way)).add(current.eye))
  rings()
  note(ruler.length === 2 ? `${ruler[0].distanceTo(ruler[1]).toFixed(2)} ${say('metre')}` : say('second'), ruler.length === 2)
}
function drawRuler () {
  const line = new Line(new Lines().setFromPoints(ruler), new LineBasicMaterial({ color: tour.accent, depthTest: false }))
  marks.add(line)
  for (const spot of ruler) {
    const dot = new Mesh(new SphereGeometry(0.02 * Math.max(spot.distanceTo(current.eye) / 2, 0.5), 16, 12), new MeshBasicMaterial({ color: tour.accent, depthTest: false }))
    dot.position.copy(spot)
    marks.add(dot)
  }
}

// ---------- fingers and mouse

const touches = new Map()
let drag = null; let speed = { x: 0, y: 0 }; let pinch = 0
const canvas = renderer.domElement
canvas.addEventListener('pointerdown', event => {
  canvas.setPointerCapture(event.pointerId)
  touches.set(event.pointerId, event)
  drag = { x: event.clientX, y: event.clientY, moved: 0, time: performance.now(), many: touches.size > 1 }
  speed = { x: 0, y: 0 }
  spinning = false
  if (editor && !above) drag.hold = setTimeout(() => {
    if (!drag || drag.moved > 8 || drag.many) return
    const way = lookAt(drag.x, drag.y)
    editor.postMessage({ kind: 'spot', point: current.id, place: way.multiplyScalar(current.depthAt(way)).add(current.eye).toArray() })
    drag.moved = 100
  }, 650)
})
canvas.addEventListener('pointermove', event => {
  if (!touches.has(event.pointerId) || !drag) return
  const last = touches.get(event.pointerId)
  touches.set(event.pointerId, event)
  if (touches.size === 2) {
    const [a, b] = [...touches.values()]
    const size = Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)
    if (pinch) scale(pinch / size)
    pinch = size
    return
  }
  const dx = event.clientX - last.clientX; const dy = event.clientY - last.clientY
  drag.moved += Math.abs(dx) + Math.abs(dy)
  turn(dx, dy)
  speed = { x: dx, y: dy }
})
const lift = event => {
  touches.delete(event.pointerId)
  pinch = 0
  if (!drag || touches.size) return
  clearTimeout(drag.hold)
  const { moved, time, many } = drag
  drag = null
  if (many || moved > 8 || performance.now() - time > 600 || event.type !== 'pointerup') return
  speed = { x: 0, y: 0 }
  if (above) { walk(nearestAbove(event.clientX, event.clientY)); return }
  if (walking) return
  const way = lookAt(event.clientX, event.clientY)
  if (measuring) measure(way); else walk(chosen(way))
}
canvas.addEventListener('pointerup', lift)
canvas.addEventListener('pointercancel', lift)
canvas.addEventListener('wheel', event => { event.preventDefault(); scale(Math.exp(event.deltaY * 0.001)) }, { passive: false })

function turn (dx, dy) {
  if (walking) return
  if (above) {
    orbit.turn -= dx * 0.006
    orbit.tilt = Math.min(Math.max(orbit.tilt + dy * 0.005, 0.25), 1.5)
  } else {
    const share = zoom / canvas.clientHeight * Math.PI / 180
    yaw -= dx * share
    pitch = Math.min(Math.max(pitch + dy * share, -1.35), 1.35)
  }
  aim(); draw()
}
function scale (factor) {
  if (walking) return
  if (above) orbit.far = Math.min(Math.max(orbit.far * factor, 4), 200); else zoom = Math.min(Math.max(zoom * factor, current && current.tiles ? 12 : 30), 95)
  aim(); draw()
}
function nearestAbove (x, y) {
  const bounds = canvas.getBoundingClientRect(); let best = null; let least = Infinity
  for (const point of points) {
    const at = point.foot.clone().project(camera)
    const far = Math.hypot((at.x + 1) / 2 * bounds.width - (x - bounds.left), (1 - at.y) / 2 * bounds.height - (y - bounds.top))
    if (far < least) { least = far; best = point }
  }
  return best
}
addEventListener('keydown', event => {
  if (event.target.closest('input, textarea') || above || walking) return
  const step = { ArrowLeft: -0.35, ArrowRight: 0.35, a: -0.35, d: 0.35 }[event.key]
  if (step) { const from = yaw; animate(220, t => { yaw = from + step * ease(t); aim() }) }
  if (['ArrowUp', 'w'].includes(event.key)) walk(chosen(new Vector3(Math.sin(yaw), -0.2, -Math.cos(yaw)).normalize()))
  if (['ArrowDown', 's'].includes(event.key)) walk(chosen(new Vector3(-Math.sin(yaw), -0.2, Math.cos(yaw)).normalize()))
  if (event.key === 'Escape') closeAll()
})

// ---------- buttons, list, tags

const pins = []
function label () {
  document.documentElement.lang = lang
  document.title = tour.title
  $('title').textContent = tour.title
  document.querySelectorAll('[data-say]').forEach(item => { item.textContent = say(item.dataset.say) })
  $('language').textContent = lang.toUpperCase()
  const link = tour.button && tour.button.url && /^(https?:|tel:|mailto:)/i.test(tour.button.url)
  $('action').hidden = !link
  if (link) { $('action').textContent = tour.button.text || say('contact'); $('action').href = tour.button.url }
  const named = points.filter(p => p.name)
  $('open-list').hidden = !named.length
  $('list').replaceChildren(...named.map(point => {
    const card = document.createElement('button')
    card.className = 'place'
    const picture = document.createElement('span')
    picture.className = 'picture'
    point.ready().then(() => { picture.style.backgroundImage = `url(${point.thumbnail})`; draw() }).catch(() => {})
    const name = document.createElement('b')
    name.textContent = point.name
    card.append(picture, name)
    card.onclick = () => { closeAll(); walk(point, point.look) }
    return card
  }))
}
function setTags (tags) {
  pins.splice(0).forEach(pin => pin.item.remove())
  for (const tag of tags || []) {
    const item = document.createElement('button')
    item.className = 'pin'
    item.setAttribute('aria-label', tag.title)
    item.onclick = () => openTag(tag)
    $('pins').append(item)
    pins.push({ item, tag, spot: new Vector3(...tag.place) })
  }
  draw()
}
function openTag (tag) {
  closeAll()
  $('tag-title').textContent = tag.title
  $('tag-text').textContent = tag.text || ''
  const link = tag.link && /^(https?:|tel:|mailto:)/i.test(tag.link)
  $('tag-link').hidden = !link
  if (link) $('tag-link').href = tag.link
  $('tag-remove').hidden = !editor
  $('tag-remove').onclick = () => { editor.postMessage({ kind: 'removeTag', id: tag.id }); closeAll() }
  showSheet('tag')
}
function closeAll () { $('panel').hidden = true; $('tag').hidden = true; document.body.classList.remove('sheet-open') }
const showSheet = id => { closeAll(); $(id).hidden = false; document.body.classList.add('sheet-open') }
let noteTimer
function note (text, stay) {
  $('note').textContent = text
  $('note').hidden = false
  clearTimeout(noteTimer)
  if (!stay) noteTimer = setTimeout(() => { $('note').hidden = true }, 3000)
}
$('open-list').onclick = () => { if ($('panel').hidden) showSheet('panel'); else closeAll() }
$('close-list').onclick = $('close-tag').onclick = closeAll
$('language').onclick = () => {
  const all = Object.keys(words)
  lang = all[(all.indexOf(lang) + 1) % all.length]
  memory.set(lang)
  label()
}
$('measure').onclick = () => {
  if (above) return
  measuring = !measuring
  ruler = []
  $('measure').classList.toggle('on', measuring)
  rings(); draw()
  if (measuring) note(say('first')); else $('note').hidden = true
}
$('full').hidden = !document.documentElement.requestFullscreen
$('full').onclick = () => document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen()
$('from-above').onclick = async () => {
  if (walking) return
  if (above) { walk(current || byId(tour.start) || points[0]); return }
  closeAll()
  walking = {}
  marks.clear()
  document.body.classList.add('above')
  const start = camera.position.clone(); const from = camera.quaternion.clone()
  above = true; aim()
  const goal = camera.position.clone(); const to = camera.quaternion.clone()
  points.forEach(p => p.ready().then(draw).catch(() => {}))
  await animate(1500, t => {
    const s = ease(t)
    camera.position.lerpVectors(start, goal, s); camera.quaternion.slerpQuaternions(from, to, s)
    camera.fov = zoom + (45 - zoom) * s; camera.updateProjectionMatrix()
  })
  walking = null
  aim(); draw()
}

// ---------- drawing

function resize () {
  renderer.setSize(innerWidth, innerHeight, false)
  camera.aspect = innerWidth / innerHeight
  aim(); draw()
}
addEventListener('resize', resize)

function frame () {
  requestAnimationFrame(frame)
  if (!drag && !walking && Math.abs(speed.x) + Math.abs(speed.y) > 0.2) { speed.x *= 0.93; speed.y *= 0.93; turn(speed.x, speed.y) }
  if (current && !above && !walking && performance.now() - (current.looked || 0) > 150) { current.looked = performance.now(); current.detail() }
  if (above && spinning && !walking) { orbit.turn += 0.0025; aim(); draw() }
  if (!dirty) return
  dirty = false
  renderer.clear()
  if (above) renderer.render(house, camera); else {
    renderer.render(now, camera)
    if (next.children.length) { renderer.clearDepth(); renderer.render(next, camera) }
    if (!walking) renderer.render(marks, camera)
  }
  const at = new Vector3()
  for (const { item, spot } of pins) {
    at.copy(spot).project(camera)
    let show = !above && !walking && at.z < 1 && Math.abs(at.x) < 1.05 && Math.abs(at.y) < 1.05
    if (show) { const way = spot.clone().sub(current.eye); show = way.length() < 9 && current.depthAt(way) > way.length() * 0.9 - 0.25 }
    item.hidden = !show
    if (show) item.style.transform = `translate(${(at.x + 1) / 2 * innerWidth}px, ${(1 - at.y) / 2 * innerHeight}px)`
  }
}

async function open () {
  document.documentElement.style.setProperty('--accent', tour.accent)
  const [r, g, b] = [1, 3, 5].map(i => parseInt(tour.accent.slice(i, i + 2), 16))
  document.documentElement.style.setProperty('--on-accent', r * 0.299 + g * 0.587 + b * 0.114 > 150 ? '#111' : '#fff')
  box(); resize(); label(); setTags(tour.tags); frame()
  const first = byId(Number(query.get('point'))) || byId(tour.start) || points[0]
  await first.ready()
  $('loading').hidden = true
  if (query.has('point') || editor) { above = false; current = null; camera.position.copy(first.eye); yaw = first.look || 0; above = true; await walk(first, first.look || 0); return }
  document.body.classList.add('above')
  // Shows the whole place growing together, then flies in.
  const rest = points.filter(p => p !== first).map(p => p.ready().then(draw).catch(() => {}))
  await Promise.race([Promise.all(rest), new Promise(resolve => setTimeout(resolve, 6000))])
  await new Promise(resolve => setTimeout(resolve, 2200))
  if (spinning) { spinning = false; walk(first, first.look || 0) }
}
window.TOUR_VIEW = { setTags, walkTo: id => walk(byId(id)), state: () => ({ above, point: current && current.id, walking: !!walking, yaw, pitch, zoom, squares: current && current.squares ? [...current.squares.values()].filter(s => s.mesh).length : 0 }), look: (y, p, z) => { yaw = y; pitch = p; if (z) zoom = z; aim(); draw() } }
open().catch(error => {
  $('loading').textContent = say('lost')
  if (editor) editor.postMessage({ kind: 'failed', text: String(error) })
})
