// Shared three.js scene for the interactive viewer (index.html) and the frame renderer (render.html).
// Scene units are micrometres: x east, y up (heights, stretched by zf), z south; the layout's
// bounding box is centred on the origin. Layout metadata comes from the .glb (asset.extras).
import * as THREE from "./vendor/three.module.min.js";
import { GLTFLoader } from "./vendor/addons/loaders/GLTFLoader.js";

export { THREE };

export function loadGlb(url, onProgress) {
  return new Promise((resolve, reject) => {
    new GLTFLoader().load(url, g => {
      const meta = g.parser.json.asset && g.parser.json.asset.extras;
      if (!meta || !meta.die_um) { reject(new Error("this .glb has no gds-3d-render metadata (make it with gds2glb.py)")); return; }
      resolve({ obj: g.scene, meta });
    }, onProgress, reject);
  });
}

export async function loadLabels(url) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`labels: HTTP ${r.status} for ${url}`);
  return parseLabels(await r.json());
}

export function parseLabels(data) {
  if (data && !Array.isArray(data)) data = data.labels || [];
  return data.map(L => Array.isArray(L) ? { name: L[0], x: L[1], y: L[2] } : L)
    .filter(L => L && L.name != null && isFinite(L.x) && isFinite(L.y));
}

export class LayoutScene {
  constructor(canvas, { pixelRatio = Math.min(devicePixelRatio, 2), anisotropy = true } = {}) {
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(pixelRatio);
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;
    this.anisotropy = anisotropy;
    this.scene = new THREE.Scene();
    this.camera = new THREE.PerspectiveCamera(35, 1, 1, 100000);
    this.scene.add(new THREE.HemisphereLight(0xffffff, 0x404050, 1.6));
    this.sun = new THREE.DirectionalLight(0xffffff, 1.8); this.scene.add(this.sun);
    this.fill = new THREE.DirectionalLight(0xffffff, 0.5); this.scene.add(this.fill);
    this.root = new THREE.Group(); this.scene.add(this.root);
    this.zf = 10; this.root.scale.y = this.zf;
    this.model = null; this.meta = null; this.slab = null;
    this.labels = []; this.labelBox = null; this.showLabels = true;
    this._v = new THREE.Vector3();
  }

  setModel({ obj, meta }) {
    if (this.model) this.root.remove(this.model);
    if (this.slab) { this.root.remove(this.slab); this.slab.geometry.dispose(); }
    const maxAniso = this.renderer.capabilities.getMaxAnisotropy();
    obj.traverse(o => {
      if (!o.isMesh) return;
      o.frustumCulled = false; // instanced boxes: the base box's bounds say nothing about the instances
      if (o.material && o.material.map) { if (this.anisotropy) o.material.map.anisotropy = maxAniso; }
      else if (o.material) o.material = new THREE.MeshStandardMaterial({ color: o.material.color.clone(), metalness: 0.1, roughness: 0.65 });
    });
    this.model = obj; this.meta = meta; this.root.add(obj);
    const [W, H] = meta.die_um, L = Math.max(W, H);
    // a substrate slab under the picture plane (up to 3 um thick before stretching), so the die has an edge
    const t = Math.min(3, Math.max(0.05, 0.004 * L));
    this.slab = new THREE.Mesh(new THREE.BoxGeometry(W, t, H),
      new THREE.MeshLambertMaterial({ color: new THREE.Color(meta.substrate_color || "#2a2c33").multiplyScalar(1.1) }));
    this.slab.position.y = -t / 2 - 0.02; this.root.add(this.slab);
    this.sun.position.set(-0.35 * L, 0.7 * L, 0.52 * L);
    this.fill.position.set(0.46 * L, 0.23 * L, -0.4 * L);
    this.topZ = Math.max(1, ...meta.layers.filter(l => l.kind === "boxes").map(l => l.z1));
  }

  // default height stretch: the stretched stack is about 4.5 % of the larger layout side
  autoZ() { return Math.min(50, Math.max(1, Math.round(0.045 * Math.max(...this.meta.die_um) / this.topZ))); }

  layerNames() { return this.meta ? this.meta.layers.map(l => l.name) : []; }
  setLayerVisible(name, on) { const o = this.model && this.model.getObjectByName(name); if (o) o.visible = on; }
  setZ(zf) { this.zf = zf; this.root.scale.y = zf; }
  setBackground(css) { this.scene.background = new THREE.Color(css); }

  setSize(w, h) {
    this.renderer.setSize(w, h, false); this.w = w; this.h = h;
    this.camera.aspect = w / h; this.camera.updateProjectionMatrix();
  }

  // labels: [{name, x, y, h?}] in GDS micrometres, drawn as HTML over the canvas
  setLabels(list, box) {
    this.labelBox = box || this.labelBox; if (!this.labelBox) return;
    this.labelBox.replaceChildren(); this.labels = [];
    if (!this.meta) return;
    const [ox, oy] = this.meta.origin_um || [0, 0], [W, H] = this.meta.die_um;
    for (const L of list) {
      const el = document.createElement("div"); el.className = "lbl"; el.textContent = L.name;
      this.labelBox.appendChild(el);
      this.labels.push({ el, x: L.x - (ox + W / 2), z: -(L.y - (oy + H / 2)), h: L.h, opacity: 1 });
    }
  }

  placeLabels(edgeFade = false) {
    const v = this._v, w = this.w, h = this.h;
    for (const L of this.labels) {
      v.set(L.x, (L.h != null ? L.h : this.topZ + 0.5) * this.zf, L.z).project(this.camera);
      let a = this.showLabels ? L.opacity : 0;
      if (edgeFade) a *= Math.min(1, Math.max(0, (0.9 - Math.abs(v.x)) / 0.1), Math.max(0, (0.9 - Math.abs(v.y)) / 0.1));
      else if (Math.abs(v.x) > 1.05 || Math.abs(v.y) > 1.05) a = 0;
      if (v.z >= 1) a = 0;
      L.el.style.display = a > 0.001 ? "" : "none";
      L.el.style.opacity = a;
      if (a > 0.001) L.el.style.transform = `translate(${(v.x + 1) / 2 * w}px, ${(1 - v.y) / 2 * h}px) translate(-50%,-110%)`;
    }
  }

  render(edgeFade = false) { this.renderer.render(this.scene, this.camera); this.placeLabels(edgeFade); }

  // a pose that fits the layout (all corners of its box inside the frame), from a raised south-west angle
  homePose(dir = [-0.28, 0.62, 0.73], margin = 0.9) {
    const [W, H] = this.meta.die_um, top = this.topZ * this.zf;
    const d = new THREE.Vector3(...dir).normalize(), cam = this.camera.clone(), v = new THREE.Vector3();
    const corners = [];
    for (const x of [-W / 2, W / 2]) for (const z of [-H / 2, H / 2]) for (const y of [0, top]) corners.push([x, y, z]);
    const fits = dist => {
      cam.position.copy(d).multiplyScalar(dist); cam.near = dist * 1e-3; cam.far = dist * 10;
      cam.lookAt(0, 0, 0); cam.updateProjectionMatrix(); cam.updateMatrixWorld();
      return corners.every(c => { v.set(...c).project(cam); return Math.abs(v.x) <= margin && Math.abs(v.y) <= margin && v.z < 1; });
    };
    let lo = 0.01 * Math.max(W, H), hi = 50 * Math.max(W, H);
    for (let i = 0; i < 40; i++) { const mid = Math.sqrt(lo * hi); if (fits(mid)) hi = mid; else lo = mid; }
    return { pos: d.multiplyScalar(hi).toArray(), tgt: [0, 0, 0] };
  }

  clip(dist) {
    const L = Math.max(...this.meta.die_um);
    this.camera.near = Math.max(0.05, dist * 0.002); this.camera.far = dist * 20 + 2 * L;
    this.camera.updateProjectionMatrix();
  }
}
