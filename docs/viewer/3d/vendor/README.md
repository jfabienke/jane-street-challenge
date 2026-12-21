Vendored three.js r187 (npm `three@0.187.0`), MIT licence (see `LICENSE` in this folder).

- `three.module.min.js`, `three.core.js`: `build/` files as minified by jsDelivr.
- `addons/`: `examples/jsm/loaders/GLTFLoader.js`, `examples/jsm/controls/OrbitControls.js`,
  `examples/jsm/utils/BufferGeometryUtils.js`, `examples/jsm/utils/SkeletonUtils.js`. The only change is the
  bare `from 'three'` import, rewritten to the relative path `'../../three.module.min.js'` so the viewer
  needs no import map or bundler.
