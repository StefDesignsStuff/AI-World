// Shows any planet exported by tools/export_planet.gd. Nothing here knows about one
// particular planet: names, places and facts all come from the .glb file itself.
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';

const $ = id => document.getElementById(id);
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
const canvas = $('view');
const MIN_DIST = 0.03, FOV = 42;          // distances are in planet radii (sea level = 1)

// ------------------------------------------------------------ scene
let renderer;
try {
  renderer = new THREE.WebGLRenderer({ canvas, antialias: true, powerPreference: 'high-performance' });
} catch (e) {
  fail('This browser can\'t show 3D (WebGL is off or missing).');
  throw e;
}
const scene = new THREE.Scene();
const camera = new THREE.PerspectiveCamera(FOV, 1, 0.01, 60);
const sun = new THREE.DirectionalLight(0xffe2c0, 3.1);
scene.add(sun, sun.target, new THREE.AmbientLight(0xa9b4e0, 1.15));

{ // stars
  const n = 1400, pos = new Float32Array(n * 3), v = new THREE.Vector3();
  for (let i = 0; i < n; i++) v.randomDirection().multiplyScalar(40).toArray(pos, i * 3);
  const g = new THREE.BufferGeometry().setAttribute('position', new THREE.BufferAttribute(pos, 3));
  scene.add(new THREE.Points(g, new THREE.PointsMaterial({ color: 0xfff0dc, size: 1.7, sizeAttenuation: false, transparent: true, opacity: 0.75 })));
}
// Thin glow of air around the edge.
const air = new THREE.Mesh(new THREE.SphereGeometry(1.13, 64, 48), new THREE.ShaderMaterial({
  side: THREE.BackSide, transparent: true, depthWrite: false, blending: THREE.AdditiveBlending,
  uniforms: { sunDir: { value: new THREE.Vector3(0, 1, 0) } },
  vertexShader: 'varying vec3 p;void main(){p=position;gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}',
  fragmentShader: `varying vec3 p;uniform vec3 sunDir;void main(){
    vec3 d=normalize(p-cameraPosition);float closest=length(cross(cameraPosition,d));
    float a=pow(clamp((1.13-closest)/.13,0.,1.),2.2);
    float day=smoothstep(-.35,.5,dot(normalize(p),sunDir));
    gl_FragColor=vec4(vec3(.42,.66,1.)*a*day*.75,1.);}`,
}));
// The export leaves out the deep sea floor; this ball keeps the stars from shining through the sea.
const deep = new THREE.Mesh(new THREE.SphereGeometry(0.984, 96, 64), new THREE.MeshLambertMaterial({ color: 0x5f5a45 }));
air.visible = deep.visible = false;
scene.add(air, deep);

// ------------------------------------------------------------ loading
let planet = null, props = [], heights = null;
const GW = 720, GH = 360;                  // height map used to keep the camera above ground

function fail(text) {
  $('wait').hidden = false;
  $('msg').textContent = text;
  $('fill').parentElement.hidden = true;
}

async function download(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error('Could not download the planet (' + res.status + ')');
  const total = +res.headers.get('Content-Length') || 0;
  const reader = res.body.getReader(), parts = [];
  let got = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    parts.push(value);
    got += value.length;
    const mb = n => (n / 1048576).toFixed(1);
    $('msg').textContent = total >= got ? `Loading the planet, ${mb(got)} of ${mb(total)} MB` : `Loading the planet, ${mb(got)} MB`;
    if (total) $('fill').style.width = Math.min(100, got / total * 100) + '%';
  }
  return new Blob(parts).arrayBuffer();
}

async function show(buffer) {
  const gltf = await new GLTFLoader().parseAsync(buffer, '');
  const facts = gltf.scene.userData;
  if (!facts.radius_m || !gltf.scene.getObjectByName('Ground')) throw new Error('That file is not a planet export');
  if (planet) {
    scene.remove(planet);
    planet.traverse(o => { o.geometry?.dispose(); o.material?.dispose(); });
  }
  planet = gltf.scene;
  props = [];
  planet.traverse(o => {
    if (o.isInstancedMesh) {
      o.computeBoundingSphere();
      o.geometry.computeBoundingSphere();
      const s = new THREE.Vector3().setFromMatrixScale(o.instanceMatrix.count ? matrixAt(o, 0) : new THREE.Matrix4());
      props.push({ mesh: o, all: o.count, size: o.geometry.boundingSphere.radius * 2 * s.x, at: o.boundingSphere.center.clone(), reach: o.boundingSphere.radius });
    }
  });
  measure(planet.getObjectByName('Ground'));
  scene.add(planet);
  air.visible = deep.visible = true;
  dirty = true;
  $('wait').hidden = true;
  fillPage(facts);
}
const matrixAt = (o, i) => { const m = new THREE.Matrix4(); o.getMatrixAt(i, m); return m; };

function measure(ground) {
  heights = new Float32Array(GW * GH).fill(1);
  const p = ground.geometry.attributes.position, v = new THREE.Vector3();
  for (let i = 0; i < p.count; i++) {
    v.fromBufferAttribute(p, i).multiplyScalar(ground.scale.x);
    const c = cell(v), r = v.length();
    if (r > heights[c]) heights[c] = r;
  }
}
function cell(v) {
  const x = Math.floor((Math.atan2(v.z, v.x) / Math.PI + 1) / 2 * GW) % GW;
  const y = Math.min(GH - 1, Math.floor(Math.acos(THREE.MathUtils.clamp(v.y / v.length(), -1, 1)) / Math.PI * GH));
  return y * GW + x;
}
const groundAt = v => heights ? heights[cell(v)] : 1;

function fillPage(f) {
  const list = $('list'), nav = $('places');
  list.replaceChildren();
  nav.replaceChildren();
  const add = (tag, text, cls) => { const e = document.createElement(tag); e.textContent = text; if (cls) e.className = cls; list.append(e); return e; };
  const km = f.radius_m * 2 * Math.PI / 1000;
  add('p', `${km.toFixed(km < 20 ? 1 : 0)} km around, highest peak ${Math.round(f.highest_m)} m.`);
  const shares = Object.entries(f.surface_shares || {}).sort((a, b) => b[1] - a[1]);
  for (const [name, share] of shares) {
    const row = add('div', '', 'row');
    for (const t of [name, (share * 100).toFixed(1) + '%']) { const s = document.createElement('span'); s.textContent = t; row.append(s); }
    const bar = document.createElement('div');
    bar.className = 'bar';
    bar.style.width = share / shares[0][1] * 100 + '%';
    row.append(bar);
  }
  let note = `A copy made on ${f.exported}, not live. ${f.saved_world ? 'Saved world' : 'Generated planet'}, seed ${f.seed}.`;
  if (f.height_stretch > 1.01) note += ` Mountains are drawn ${f.height_stretch.toFixed(1)}x taller than they are, or you wouldn't see them.`;
  if (f.prop_stretch > 1.01) note += ` There are fewer trees than in the game, drawn ${f.prop_stretch}x bigger, and the rivers are drawn wider.`;
  add('small', note);
  const whole = { name: 'Whole planet' };
  for (const place of [whole, ...(f.places || [])]) {
    const b = document.createElement('button');
    b.textContent = place.name;
    b.setAttribute('aria-pressed', place === whole);
    b.onclick = () => {
      flyTo(place.dir ? new THREE.Vector3(...place.dir).normalize() : focus.clone(), place.dir ? 0.42 : startDist());
      for (const o of nav.children) o.setAttribute('aria-pressed', o === b);
      b.scrollIntoView({ inline: 'center', block: 'nearest', behavior: calm ? 'auto' : 'smooth' });
    };
    nav.append(b);
  }
  $('info').hidden = false;
}

// ------------------------------------------------------------ camera: a point on the planet, a heading and a distance
const focus = new THREE.Vector3(0.35, 0.3, 0.9).normalize(), north = new THREE.Vector3(0, 1, 0);
let dist = 4, tall = 1, flight = null, spinning = !calm, dirty = true;
const speed = new THREE.Vector2();
const right = new THREE.Vector3(), tmp = new THREE.Vector3();
const straighten = () => north.addScaledVector(focus, -north.dot(focus)).normalize();
const startDist = () => 1.18 / Math.tan(FOV / 2 * Math.PI / 180) / Math.min(1, camera.aspect) - 0.25;
straighten();

function move(dx, dy) {                    // in screen pixels
  const k = dist * 2 * Math.tan(FOV / 2 * Math.PI / 180) / tall;
  right.crossVectors(north, focus);
  focus.addScaledVector(right, -dx * k).addScaledVector(north, dy * k).normalize();
  straighten();
  dirty = true;
}
function zoom(factor) { dist = THREE.MathUtils.clamp(dist * factor, MIN_DIST, startDist() * 1.6); dirty = true; }
function flyTo(dir, to) {
  spinning = false;
  speed.set(0, 0);
  dirty = true;
  if (calm) { focus.copy(dir); straighten(); dist = to; return; }
  flight = { from: focus.clone(), turn: new THREE.Quaternion().setFromUnitVectors(focus, dir), north: north.clone(), d0: dist, d1: to, angle: focus.angleTo(dir), t: 0 };
}

function place() {
  // Straight down from space, tilting towards the horizon close to the ground.
  const near = 1 - THREE.MathUtils.smoothstep(Math.log(dist), Math.log(0.06), Math.log(1.3));
  const tilt = near * 1.12;
  const target = tmp.copy(focus).multiplyScalar(groundAt(focus) * near + (1 - near));
  camera.position.copy(target).addScaledVector(focus, Math.cos(tilt) * dist).addScaledVector(north, -Math.sin(tilt) * dist);
  const floor = groundAt(camera.position) + 0.008, r = camera.position.length();
  if (r < floor) camera.position.multiplyScalar(floor / r);
  camera.up.copy(north).multiplyScalar(Math.cos(tilt)).addScaledVector(focus, Math.sin(tilt));
  camera.lookAt(target);
  camera.near = Math.max(0.002, dist * 0.08);
  camera.updateProjectionMatrix();
  camera.updateMatrixWorld();
  right.crossVectors(north, focus);
  sun.position.copy(focus).addScaledVector(right, -0.75).addScaledVector(north, 0.55).normalize();
  air.material.uniforms.sunDir.value.copy(sun.position);

  // Trees: skip what is behind the planet or too small to see, thin out what is far.
  const camR = camera.position.length(), horizon = Math.acos(Math.min(1, 1 / camR));
  const pixels = tall / (2 * Math.tan(FOV / 2 * Math.PI / 180));
  for (const p of props) {
    const hidden = camera.position.angleTo(p.at) > horizon + p.reach + 0.3;
    const px = p.size / Math.max(0.02, camera.position.distanceTo(p.at) - p.reach) * pixels;
    p.mesh.visible = !hidden && px > 1;
    p.mesh.count = Math.ceil(p.all * THREE.MathUtils.clamp(px / 7, 0.3, 1));
  }
}

function resize() {
  const w = innerWidth || 1, h = innerHeight || 1;
  tall = h;
  const wasWhole = !planet || Math.abs(dist - startDist()) < 0.01;
  camera.aspect = w / h;
  if (wasWhole) dist = startDist();
  renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
  renderer.setSize(w, h, false);
  dirty = true;
}
addEventListener('resize', resize);
resize();

let last = 0;
function frame(now) {                      // only draws when something changed, to spare the battery
  const dt = Math.min(0.05, (now - last) / 1000);
  last = now;
  if (flight) {
    const f = flight;
    f.t = Math.min(1, f.t + dt / (1 + f.angle * 0.5));
    const s = f.t * f.t * (3 - 2 * f.t), q = new THREE.Quaternion().slerp(f.turn, s);
    focus.copy(f.from).applyQuaternion(q);
    north.copy(f.north).applyQuaternion(q);
    straighten();
    dist = Math.exp(THREE.MathUtils.lerp(Math.log(f.d0), Math.log(f.d1), s)) + Math.sin(Math.PI * s) * f.angle * 0.35;
    if (f.t === 1) flight = null;
    dirty = true;
  } else if (!fingers.size && speed.lengthSq() > 0.5) {
    move(speed.x * dt * 60, speed.y * dt * 60);
    speed.multiplyScalar(Math.exp(-dt * 4));
  } else if (spinning && planet && !document.hidden) {
    move(-5 * dt, 0);
  }
  if (dirty) { dirty = false; place(); renderer.render(scene, camera); }
}

// ------------------------------------------------------------ fingers, mouse, keys
const fingers = new Map();
let lastTap = 0, tapAt = null;
const grip = () => {
  const [a, b] = [...fingers.values()];
  return { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, gap: Math.hypot(a.x - b.x, a.y - b.y), turn: Math.atan2(b.y - a.y, b.x - a.x) };
};
canvas.addEventListener('pointerdown', e => {
  canvas.setPointerCapture(e.pointerId);
  fingers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  spinning = false; flight = null; speed.set(0, 0);
  tapAt = fingers.size === 1 ? { x: e.clientX, y: e.clientY } : null;
});
canvas.addEventListener('pointermove', e => {
  const f = fingers.get(e.pointerId);
  if (!f) return;
  const now = { x: e.clientX, y: e.clientY };
  if (fingers.size === 1) {
    move(now.x - f.x, now.y - f.y);
    speed.lerp(new THREE.Vector2(now.x - f.x, now.y - f.y), 0.5);
    fingers.set(e.pointerId, now);
    if (tapAt && Math.hypot(now.x - tapAt.x, now.y - tapAt.y) > 10) tapAt = null;
  } else if (fingers.size === 2) {
    const a = grip();
    fingers.set(e.pointerId, now);
    const b = grip();
    zoom(a.gap / Math.max(1, b.gap));
    let twist = b.turn - a.turn;
    twist = Math.atan2(Math.sin(twist), Math.cos(twist));
    north.applyAxisAngle(focus, twist);
    move(b.x - a.x, b.y - a.y);
  } else fingers.set(e.pointerId, now);
});
const lift = e => {
  if (!fingers.delete(e.pointerId)) return;
  if (e.type !== 'pointerup' || calm || fingers.size) speed.set(0, 0);
  if (tapAt && e.type === 'pointerup') {
    if (e.timeStamp - lastTap < 320) { flyTo(focus.clone(), Math.max(MIN_DIST, dist * 0.45)); lastTap = 0; } else lastTap = e.timeStamp;
  }
};
canvas.addEventListener('pointerup', lift);
canvas.addEventListener('pointercancel', lift);
canvas.addEventListener('wheel', e => { e.preventDefault(); spinning = false; flight = null; zoom(Math.exp(THREE.MathUtils.clamp(e.deltaY, -120, 120) * 0.0015)); }, { passive: false });
canvas.addEventListener('keydown', e => {
  const d = { ArrowLeft: [40, 0], ArrowRight: [-40, 0], ArrowUp: [0, 40], ArrowDown: [0, -40] }[e.key];
  if (d) move(...d); else if (e.key === '+' || e.key === '=') zoom(0.8); else if (e.key === '-') zoom(1.25); else return;
  spinning = false; flight = null;
  e.preventDefault();
});
$('info').onclick = () => {
  const open = $('facts').hidden;
  $('facts').hidden = !open;
  $('info').setAttribute('aria-expanded', open);
};
$('file').onchange = async e => {
  const file = e.target.files[0];
  e.target.value = '';
  if (!file) return;
  try { await show(await file.arrayBuffer()); $('info').click(); flyTo(focus.clone(), startDist()); }
  catch (err) { alertLine(err); }
};
function alertLine(err) {
  $('sub').textContent = /not a planet/.test(err.message) ? err.message : 'Could not open that file';
}
canvas.addEventListener('webglcontextrestored', () => { dirty = true; });

renderer.setAnimationLoop(frame);
download('planet.glb').then(show).catch(e => { console.error(e); fail(e.message || 'Could not load the planet'); });
