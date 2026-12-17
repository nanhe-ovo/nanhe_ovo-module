/*!
 * 南何ovo · 液态玻璃底栏（v1.14.0）
 * 源码基线：《南何ovo-液态玻璃源码》——
 *   app/prism_glass.dart        dockGlassStyle(brightness, ultra) / dockLensColor(...)
 *   prism_ui/lib/navigation_dock.dart  胶囊几何（高 62 / 内边距 4 / 内高 54）、_dockLayout 与透镜几何、弹簧参数
 *   prism_ui/shaders/liquid_glass.frag  GLSL 逐段移植为 WebGL1（圆角 SDF 法线 → bevel 折射位移 →
 *                                     色散分通道 → 饱和度/亮度 → 端部压暗 → 着色蒙版 → rim 高光 → 边缘暗线）
 * 三档：off 关闭（实色胶囊）/ standard 标准（blur 14 磨砂白玻璃 + 中性灰透镜）/ ultra 超清（b0 通透 + 折射 + 色散，
 *       静止无滑块，按下 / 拖动时抬起负折射透镜）。localStorage key「nanhe-glass」。
 * 背景纹理：把 .app-shell 克隆进 SVG foreignObject（内联当前样式表）→ Image → 2D canvas，
 *   抓到的是底栏丝带这一条（上下各多 96dp，滚动时按滚动差平移采样，停稳后重抓）。
 */
(function () {
  'use strict';

  var nav = document.querySelector('.bottom-nav');
  var canvas = document.getElementById('dock-glass');
  if (!nav || !canvas) return;

  var STORE = 'nanhe-glass';
  var QUALITIES = { off: true, standard: true, ultra: true };
  var LABELS = { off: '关闭', standard: '标准', ultra: '超清' };
  var NOTES = {
    off: '关闭：底栏用实色胶囊，不启动 WebGL，最省电。',
    standard: '标准：磨砂白玻璃 —— blur 14、saturation 1.9 / 1.8、contrast +0.4 / -0.4、rim 0.32、hairline 0.30 / 0.12；选中项垫中性灰透镜胶囊（#E6E6EB / #3C3C44），弹簧滑动。',
    ultra: '超清：通透液态玻璃 —— refraction 60、bevel 20、dispersion 2.4、blur 0、tint 8% / 14%、rim 0.5；静止时无滑块（选中项直接落在玻璃上着主题色），按下 / 拖动时抬起负折射透镜（refraction -4.3、bevel 5.5、dispersion 6.5、rimBlur 1.5）。'
  };

  /* ---------- prism 常量 ---------- */
  var BAR_PAD = 4;          // _barPadding
  var LENS_GROWTH = 8;      // _lensGrowth
  var MIN_CELL = 54;        // _minCell
  var TITLE_ROOM = 12;      // _titleRoom
  var CROWDED_OVERLAP = 20; // _crowdedOverlap
  var ICON_FLOOR = 28 + 4;  // _iconSize + _labelInset * 2
  var MARGIN = 96;          // 底栏丝带上下多抓一段（dp），滚动时可平移采样
  var AA = 1.5;             // 透镜绘制外扩（dp），给边缘抗锯齿留像素
  /* 弹簧：SpringDescription.withDampingRatio(k, r) → c = 2 r sqrt(k)；
     withDurationAndBounce(400ms, .15) → r = .85，ωd = 2π / (T sqrt(1 - r²)) */
  var TRAVEL_K = 3204, TRAVEL_C = 96.2;   // _travelSpring
  var FOLLOW_K = 1024, FOLLOW_C = 57.6;   // _followSpring（拖动时）
  var PRESS_K = 311, PRESS_C = 20.9;      // _pressSpring（抬起 / 回落）

  /* ---------- 状态 ---------- */
  var quality = 'ultra';
  try { var savedQ = localStorage.getItem(STORE); if (QUALITIES[savedQ]) quality = savedQ; } catch (e) { /* WebView 可能禁止存储 */ }
  var dark = document.documentElement.dataset.theme === 'dark';
  var links = [].slice.call(nav.querySelectorAll('a[data-page]'));
  var buttons = [].slice.call(document.querySelectorAll('button[data-glass]'));

  var lensEl = document.createElement('span');
  lensEl.className = 'dock-lens';
  lensEl.setAttribute('aria-hidden', 'true');
  nav.insertBefore(lensEl, canvas.nextSibling);

  var gl = null, progGlass = null, progPresent = null, quadBuf = null;
  var texBackdrop = null, texBar = null, fbo = null;
  var glReady = false, webglTried = false, cssFallback = false;
  var SCALE = 1;
  var geo = null;
  var backdrop = document.createElement('canvas');
  var bctx = backdrop.getContext('2d');
  var mctx = document.createElement('canvas').getContext('2d');
  var snapshotReady = false;
  var snapBusy = false, snapDirty = false, snapTimer = 0, snapScrollY = 0, panY = 0;
  var cssCache = null;
  var posS = { v: 0, vel: 0 }, liftS = { v: 0, vel: 0 };
  var pos = 0, lift = 0, posTarget = 0, liftTarget = 0;
  var pressing = false, dragging = false, pointerId = null, downX = 0;
  var animRaf = 0, animLast = 0;
  var scrollTimer = 0, lastScrollRender = 0;

  /* ---------- 样式表（dockGlassStyle / LiquidGlassStyle.lens / .scale） ---------- */
  function rgba(hex, a) {
    return [((hex >> 16) & 255) / 255, ((hex >> 8) & 255) / 255, (hex & 255) / 255, a];
  }
  function barStyle(ultra, isDark) {
    if (ultra) {
      // dockGlassStyle(brightness, ultra: true)：通透 + 折射可见
      return {
        tint: isDark ? rgba(0x4A4A55, 0.14) : rgba(0xFFFFFF, 0.08),
        contrast: 0, blur: 0, refraction: 60, bevel: 20, dispersion: 2.4,
        saturation: isDark ? 2.15 : 2.25, brightness: isDark ? 1.12 : 1.05,
        rim: 0.5, rimWidth: 1.3, rimTail: 0.17, rimFocus: 1, rimAdded: 0.4,
        hairline: isDark ? 0.16 : 0.30, hairlineSide: 0.7, endShade: 0, rimBlur: 0
      };
    }
    // dockGlassStyle(brightness, ultra: false)：1.6.4 的奶白磨砂
    return {
      tint: isDark ? rgba(0x3A3A42, 0.46) : rgba(0xF7F7FA, 0.62),
      contrast: isDark ? -0.4 : 0.4, blur: 14, refraction: 60, bevel: 20, dispersion: 0,
      saturation: isDark ? 1.8 : 1.9, brightness: 1,
      rim: 0.32, rimWidth: 1.3, rimTail: 0, rimFocus: 0, rimAdded: 0,
      hairline: isDark ? 0.12 : 0.30, hairlineSide: 0.7, endShade: 0, rimBlur: 0
    };
  }
  // LiquidGlassStyle.lens(colorScheme).scale(amount)
  function lensStyle(isDark, amount) {
    var t = Math.max(0, Math.min(1, amount));
    return {
      tint: [1, 1, 1, 0],
      contrast: 0, blur: 0,
      refraction: -4.3 * t, bevel: 5.5,
      saturation: 1,
      brightness: 1 + ((isDark ? 1.33 : 1) - 1) * t,
      rim: (isDark ? 0.3 : 0.6) * t, rimWidth: 1.1,
      rimTail: 0, rimFocus: 0, rimAdded: 0,
      hairline: 0.42 * t, hairlineSide: 0.42 * t,
      endShade: 0.045 * t, dispersion: 6.5 * t, rimBlur: 1.5 * t
    };
  }

  /* ---------- GLSL（移植自 prism_ui/shaders/liquid_glass.frag） ---------- */
  var VS_GLASS = [
    'attribute vec2 aPos;',
    'uniform vec4 uQuad;',
    'uniform vec2 uCanvas;',
    'uniform float uFlip;',
    'varying vec2 vUv;',
    'void main() {',
    '  vUv = aPos;',
    '  vec2 p = uQuad.xy + aPos * uQuad.zw;',
    '  vec2 c = p / uCanvas * 2.0 - 1.0;',
    '  gl_Position = vec4(c.x, mix(c.y, -c.y, uFlip), 0.0, 1.0);',
    '}'
  ].join('\n');

  var FS_GLASS = [
    'precision highp float;',
    'uniform vec4 uQuad;',       // 画布坐标（dp）里本次绘制的四边形
    'uniform vec4 uPane;',       // 画布坐标（dp）里玻璃面板本身
    'uniform vec2 uTexSize;',    // 纹理尺寸（texel）
    'uniform vec2 uOffset;',     // 采样偏移（dp）：texel = (point + uOffset) / uDpPerTexel
    'uniform float uDpPerTexel;',
    'uniform float uMask;',      // 1 = 按面板 SDF 裁形并抗锯齿；输出预乘 alpha
    'uniform sampler2D uTexture;',
    'uniform vec4 uTint;',
    'uniform vec4 uShape;',      // W, H, bevel, frost sigma（dp）
    'uniform vec3 uOptics;',     // refraction（<0 = 凸透镜）, saturation, brightness
    'uniform vec3 uLight;',      // rim, rimWidth, endShade
    'uniform vec3 uEdge;',       // hairline, dispersion, rimBlur
    'uniform vec4 uRim;',        // rimTail, rimFocus, rimAdded, hairlineSide
    'uniform float uContrast;',
    'varying vec2 vUv;',
    '',
    'const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);',
    'const float kGoldenAngle = 2.39996322973;',
    'const float kFrostReach = 2.07846096908;',
    'const float kLine = 0.67;',
    'const float kLineCap = 0.298;',
    'const float kEndShade = 3.0;',
    'const float kPartReach = 10.0;',
    'const float kPartHold = 7.0;',
    'const float kRimTail = 4.5;',
    '',
    'vec4 texel(vec2 pixel) {',
    '  return texture2D(uTexture, (clamp(pixel, vec2(0.0), uTexSize - 1.0) + 0.5) / uTexSize);',
    '}',
    'vec4 sampleGlass(vec2 point) {',
    '  return texel((point + uOffset) / uDpPerTexel);',
    '}',
    'vec4 frostDisc16(vec2 center, vec2 reach, float falloff) {',
    '  float decay = exp(-falloff / 16.0);',
    '  float weight = sqrt(decay);',
    '  vec2 turn = vec2(cos(kGoldenAngle), sin(kGoldenAngle));',
    '  vec2 ray = vec2(1.0, 0.0);',
    '  vec4 sum = vec4(0.0);',
    '  float total = 0.0;',
    '  for (int i = 0; i < 16; i++) {',
    '    float spread = sqrt((float(i) + 0.5) / 16.0);',
    '    sum += texel(center + ray * reach * spread) * weight;',
    '    total += weight;',
    '    weight *= decay;',
    '    ray = vec2(ray.x * turn.x - ray.y * turn.y, ray.x * turn.y + ray.y * turn.x);',
    '  }',
    '  return sum / total;',
    '}',
    'vec4 frostDisc32(vec2 center, vec2 reach, float falloff) {',
    '  float decay = exp(-falloff / 32.0);',
    '  float weight = sqrt(decay);',
    '  vec2 turn = vec2(cos(kGoldenAngle), sin(kGoldenAngle));',
    '  vec2 ray = vec2(1.0, 0.0);',
    '  vec4 sum = vec4(0.0);',
    '  float total = 0.0;',
    '  for (int i = 0; i < 32; i++) {',
    '    float spread = sqrt((float(i) + 0.5) / 32.0);',
    '    sum += texel(center + ray * reach * spread) * weight;',
    '    total += weight;',
    '    weight *= decay;',
    '    ray = vec2(ray.x * turn.x - ray.y * turn.y, ray.x * turn.y + ray.y * turn.x);',
    '  }',
    '  return sum / total;',
    '}',
    'vec4 frostDisc64(vec2 center, vec2 reach, float falloff) {',
    '  float decay = exp(-falloff / 64.0);',
    '  float weight = sqrt(decay);',
    '  vec2 turn = vec2(cos(kGoldenAngle), sin(kGoldenAngle));',
    '  vec2 ray = vec2(1.0, 0.0);',
    '  vec4 sum = vec4(0.0);',
    '  float total = 0.0;',
    '  for (int i = 0; i < 64; i++) {',
    '    float spread = sqrt((float(i) + 0.5) / 64.0);',
    '    sum += texel(center + ray * reach * spread) * weight;',
    '    total += weight;',
    '    weight *= decay;',
    '    ray = vec2(ray.x * turn.x - ray.y * turn.y, ray.x * turn.y + ray.y * turn.x);',
    '  }',
    '  return sum / total;',
    '}',
    'vec4 sampleFrosted(vec2 point, float frost) {',
    '  vec2 sigma = vec2(frost / uDpPerTexel);',
    '  vec2 reach = max(sigma - 0.5, 0.0) * kFrostReach;',
    '  if (reach.x <= 0.0 || reach.y <= 0.0) return sampleGlass(point);',
    '  vec2 ratio = reach / sigma;',
    '  float falloff = 0.5 * ratio.x * ratio.y;',
    '  vec2 center = (point + uOffset) / uDpPerTexel;',
    '  float widest = max(sigma.x, sigma.y);',
    '  if (widest <= 2.0) return frostDisc16(center, reach, falloff);',
    '  if (widest <= 3.5) return frostDisc32(center, reach, falloff);',
    '  return frostDisc64(center, reach, falloff);',
    '}',
    'float roundedBoxDistance(vec2 p, vec2 halfSize, float radius) {',
    '  vec2 q = abs(p) - halfSize + radius;',
    '  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;',
    '}',
    'vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float radius) {',
    '  vec2 q = abs(p) - halfSize + radius;',
    '  vec2 n = q.x > 0.0 && q.y > 0.0 ? normalize(q) : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));',
    '  return n * vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);',
    '}',
    'void main() {',
    '  vec2 point = uQuad.xy + vUv * uQuad.zw;',
    '  vec2 halfSize = uPane.zw * 0.5;',
    '  float halfMinor = min(halfSize.x, halfSize.y);',
    '  vec2 centered = point - (uPane.xy + halfSize);',
    '  float radius = halfMinor;',
    '  float sd = roundedBoxDistance(centered, halfSize, radius);',
    '  float mask = 1.0;',
    '  if (uMask > 0.5) {',
    '    mask = clamp(0.5 - sd / uDpPerTexel, 0.0, 1.0);',
    '    if (mask <= 0.0) discard;',
    '  }',
    '  float inset = max(-sd, 0.0);',
    '  vec2 normal = roundedBoxNormal(centered, halfSize, radius);',
    '  bool lens = uOptics.x < 0.0;',
    '  float bevel = max(min(uShape.z, halfMinor * 0.5), 1e-3);',
    '  float rise = 1.0 - clamp(inset / bevel, 0.0, 1.0);',
    '  vec2 shift;',
    '  if (lens) {',
    '    shift = normal * -uOptics.x * smoothstep(0.0, bevel, inset) * (1.0 - smoothstep(bevel, halfMinor, inset));',
    '  } else {',
    '    float depth = min(uOptics.x, halfMinor) * (1.0 - sqrt(1.0 - rise * rise));',
    '    shift = -normal * depth;',
    '  }',
    '  float frost = uShape.w + uEdge.z * rise * rise;',
    '  vec4 base = sampleFrosted(point + shift, frost);',
    '  if (uEdge.y > 0.0 && inset < kPartReach) {',
    '    vec2 part = normal.yx * 0.5 * uEdge.y',
    '      * (0.6 + 0.4 * abs(normal.y) * max(1.0 - inset / kPartHold, 0.0))',
    '      * (1.0 - smoothstep(kPartHold, kPartReach, inset));',
    '    vec4 red = sampleFrosted(point + shift + part, frost);',
    '    vec4 blue = sampleFrosted(point + shift - part, frost);',
    '    vec3 covers = vec3(red.a, base.a, blue.a);',
    '    float widest = max(base.a, max(red.a, blue.a));',
    '    base = vec4(vec3(red.r, base.g, blue.b), widest);',
    '  }',
    '  float alpha = base.a;',
    '  vec3 color = base.rgb / max(alpha, 1e-4);',
    '  color = mix(vec3(dot(color, kLuma)), color, uOptics.y) * uOptics.z;',
    '  color *= 1.0 - uLight.z * abs(normal.x) * exp(-inset / kEndShade);',
    '  float clash = 0.0;',
    '  if (uContrast != 0.0) {',
    '    vec4 behind = sampleGlass(point);',
    '    float behindLuma = dot(behind.rgb / max(behind.a, 1e-4), kLuma);',
    '    clash = clamp((sign(uContrast) * (dot(uTint.rgb, kLuma) - behindLuma) - 0.3) / 0.5, 0.0, 1.0);',
    '  }',
    '  float cover = uTint.a + (1.0 - uTint.a) * clash * abs(uContrast);',
    '  float coverage = alpha * (1.0 - cover) + cover;',
    '  vec3 glass = color * alpha * (1.0 - cover) + uTint.rgb * cover;',
    '  float within = max(inset - kLine, 0.0);',
    '  float facing;',
    '  if (lens) {',
    '    facing = smoothstep(0.65, 0.95, abs(normal.y));',
    '  } else {',
    '    float rise2 = normal.y * normal.y;',
    '    float rise4 = rise2 * rise2;',
    '    float rise16 = rise4 * rise4 * rise4 * rise4;',
    '    facing = mix(rise2, 0.5 * rise2 * abs(normal.y) * (1.0 + rise16), uRim.y);',
    '  }',
    '  float band = clamp(1.0 - within / max(uLight.y, 1e-3), 0.0, 1.0);',
    '  float tail = clamp(1.0 - max(inset - kLine, 0.0) / kRimTail, 0.0, 1.0);',
    '  float shine = min(uLight.x * facing * mix(band, tail, uRim.x), 1.0);',
    '  glass += (vec3(coverage) - (1.0 - uRim.z) * glass) * shine;',
    '  float line = clamp((kLine - inset) / uDpPerTexel + 0.5, 0.0, 1.0);',
    '  float across = abs(normal.x);',
    '  float darken = mix(uEdge.x, uRim.w, across * across * across);',
    '  if ((uEdge.x > 0.0 || uRim.w > 0.0) && line > 0.0) {',
    '    vec4 under = sampleGlass(point);',
    '    vec3 dark = max(under.rgb - kLineCap * under.a, 0.22 * under.rgb);',
    '    glass = mix(glass, mix(under.rgb, dark, darken), line);',
    '    coverage = mix(coverage, under.a, line);',
    '  }',
    '  vec4 outc = vec4(min(glass, vec3(coverage)), coverage);',
    '  gl_FragColor = outc * mask;',
    '}'
  ].join('\n');

  var VS_PRESENT = [
    'attribute vec2 aPos;',
    'varying vec2 vUv;',
    'void main() {',
    '  vUv = aPos;',
    '  gl_Position = vec4(aPos.x * 2.0 - 1.0, 1.0 - aPos.y * 2.0, 0.0, 1.0);',
    '}'
  ].join('\n');

  var FS_PRESENT = [
    'precision mediump float;',
    'uniform sampler2D uTexture;',
    'varying vec2 vUv;',
    'void main() { gl_FragColor = texture2D(uTexture, vUv); }'
  ].join('\n');

  var UNIFORM_NAMES = ['uQuad', 'uPane', 'uCanvas', 'uTexSize', 'uOffset', 'uDpPerTexel', 'uMask', 'uTexture',
    'uTint', 'uShape', 'uOptics', 'uLight', 'uEdge', 'uRim', 'uContrast', 'uFlip'];

  /* ---------- WebGL 基础 ---------- */
  function compile(type, src) {
    var sh = gl.createShader(type);
    gl.shaderSource(sh, src);
    gl.compileShader(sh);
    if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
      if (window.console && console.warn) console.warn('glass shader: ' + gl.getShaderInfoLog(sh));
      gl.deleteShader(sh);
      return null;
    }
    return sh;
  }
  function link(vsSrc, fsSrc, names) {
    var vs = compile(gl.VERTEX_SHADER, vsSrc), fs = compile(gl.FRAGMENT_SHADER, fsSrc);
    if (!vs || !fs) return null;
    var p = gl.createProgram();
    gl.attachShader(p, vs);
    gl.attachShader(p, fs);
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) {
      if (window.console && console.warn) console.warn('glass link: ' + gl.getProgramInfoLog(p));
      return null;
    }
    p.u = {};
    for (var i = 0; i < names.length; i++) p.u[names[i]] = gl.getUniformLocation(p, names[i]);
    p.aPos = gl.getAttribLocation(p, 'aPos');
    return p;
  }
  function makeTexture() {
    var t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return t;
  }
  function ensureWebGL() {
    if (glReady) return true;
    if (webglTried) return false;
    webglTried = true;
    try {
      var opts = { alpha: true, antialias: false, depth: false, stencil: false, premultipliedAlpha: true, preserveDrawingBuffer: true, powerPreference: 'high-performance' };
      gl = canvas.getContext('webgl', opts) || canvas.getContext('experimental-webgl', opts);
      if (!gl) return false;
      progGlass = link(VS_GLASS, FS_GLASS, UNIFORM_NAMES);
      progPresent = link(VS_PRESENT, FS_PRESENT, ['uTexture']);
      if (!progGlass || !progPresent) { gl = null; return false; }
      quadBuf = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, quadBuf);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
      texBackdrop = makeTexture();
      glReady = true;
      return true;
    } catch (e) {
      gl = null;
      return false;
    }
  }
  function resizeGL() {
    if (!glReady || !geo) return;
    SCALE = Math.max(1, Math.min(2, window.devicePixelRatio || 1));
    var w = Math.max(1, Math.round(geo.cw * SCALE)), h = Math.max(1, Math.round(geo.ch * SCALE));
    if (canvas.width !== w) canvas.width = w;
    if (canvas.height !== h) canvas.height = h;
    if (fbo) gl.deleteFramebuffer(fbo);
    if (texBar) gl.deleteTexture(texBar);
    texBar = makeTexture();
    gl.bindTexture(gl.TEXTURE_2D, texBar);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texBar, 0);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  /* ---------- 绘制 ---------- */
  function drawPane(o) {
    var s = o.style, u = progGlass.u;
    gl.useProgram(progGlass);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadBuf);
    if (progGlass.aPos >= 0) {
      gl.enableVertexAttribArray(progGlass.aPos);
      gl.vertexAttribPointer(progGlass.aPos, 2, gl.FLOAT, false, 0, 0);
    }
    gl.uniform4f(u.uQuad, o.quad[0], o.quad[1], o.quad[2], o.quad[3]);
    gl.uniform4f(u.uPane, o.pane[0], o.pane[1], o.pane[2], o.pane[3]);
    gl.uniform2f(u.uCanvas, geo.cw, geo.ch);
    gl.uniform2f(u.uTexSize, o.texW, o.texH);
    gl.uniform2f(u.uOffset, o.offset[0], o.offset[1]);
    gl.uniform1f(u.uDpPerTexel, 1 / SCALE);
    gl.uniform1f(u.uFlip, o.flip);
    gl.uniform1f(u.uMask, 1);
    gl.uniform4f(u.uTint, s.tint[0], s.tint[1], s.tint[2], s.tint[3]);
    gl.uniform4f(u.uShape, o.pane[2], o.pane[3], s.bevel, s.blur);
    gl.uniform3f(u.uOptics, s.refraction, s.saturation, s.brightness);
    gl.uniform3f(u.uLight, s.rim, s.rimWidth, s.endShade);
    gl.uniform3f(u.uEdge, s.hairline, s.dispersion, s.rimBlur);
    gl.uniform4f(u.uRim, s.rimTail, s.rimFocus, s.rimAdded, s.hairlineSide);
    gl.uniform1f(u.uContrast, s.contrast);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, o.tex);
    gl.uniform1i(u.uTexture, 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
  function drawPresent() {
    var u = progPresent.u;
    gl.useProgram(progPresent);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadBuf);
    if (progPresent.aPos >= 0) {
      gl.enableVertexAttribArray(progPresent.aPos);
      gl.vertexAttribPointer(progPresent.aPos, 2, gl.FLOAT, false, 0, 0);
    }
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, texBar);
    gl.uniform1i(u.uTexture, 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }
  function renderAll() {
    if (!glReady || cssFallback || quality === 'off' || !geo || !snapshotReady) return;
    var W = geo.cw, H = geo.ch;
    // pass A：底栏玻璃 → FBO（texBar）
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.disable(gl.BLEND);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    drawPane({
      quad: [0, 0, W, H], pane: [geo.ox, geo.oy, geo.barW, geo.barH],
      texW: backdrop.width, texH: backdrop.height, offset: [0, MARGIN + panY],
      tex: texBackdrop, flip: 0, style: barStyle(quality === 'ultra', dark)
    });
    // pass B：FBO → 画布
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, canvas.width, canvas.height);
    drawPresent();
    // pass C：超清档的抬起透镜（负折射 + 色散），从 texBar 采样，预乘混合叠回画布
    if (quality === 'ultra' && lift > 0.004) {
      var r = lensRect(geo, true);
      var cx = geo.ox + r.x, cy = geo.oy + r.y;
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      drawPane({
        quad: [cx - AA, cy - AA, r.w + AA * 2, r.h + AA * 2],
        pane: [cx, cy, r.w, r.h],
        texW: canvas.width, texH: canvas.height, offset: [0, 0],
        tex: texBar, flip: 1, style: lensStyle(dark, lift)
      });
      gl.disable(gl.BLEND);
    }
  }

  /* ---------- 几何：prism navigation_dock.dart 的 _dockLayout / lensRect ---------- */
  function evenLayout(span, count, lens) {
    if (count <= 1) {
      return { inset: BAR_PAD, cells: [Math.max(span - BAR_PAD * 2, 0)], lenses: [span] };
    }
    var overlap = (lens * count - span) / (count - 1);
    var cell = Math.max(lens - overlap, 0);
    var cells = [], lenses = [];
    for (var i = 0; i < count; i++) { cells.push(cell); lenses.push(lens); }
    return { inset: overlap / 2, cells: cells, lenses: lenses };
  }
  function squeezeRooms(rooms, room) {
    var floor = Math.min(room / rooms.length, ICON_FLOOR);
    var wide = rooms.slice().sort(function (a, b) { return b - a; });
    var cut = 0, taken = 0;
    for (var count = 1; count <= wide.length; count++) {
      taken += wide[count - 1];
      cut = (taken - (room - (wide.length - count) * floor)) / count;
      if (count === wide.length || wide[count] - cut <= floor) break;
    }
    return rooms.map(function (w) { return Math.max(w - cut, floor); });
  }
  function titledLayout(span, rooms, overlap) {
    var room = Math.max(span - overlap, 0);
    var total = 0;
    for (var i = 0; i < rooms.length; i++) total += rooms[i];
    var cells = total <= room ? rooms.map(function (w) { return w * room / total; }) : squeezeRooms(rooms, room);
    return { inset: overlap / 2, cells: cells, lenses: cells.map(function (c) { return c + overlap; }) };
  }
  function dockLayout(span, titles) {
    var count = titles.length;
    if (count <= 3) return evenLayout(span, count, (span + BAR_PAD * 2 * (count - 1)) / Math.max(count, 1));
    var widest = 0;
    for (var i = 0; i < count; i++) if (titles[i] > widest) widest = titles[i];
    var rooms = titles.map(function (w) { return Math.max(MIN_CELL, w + TITLE_ROOM); });
    var shortTitles = widest + TITLE_ROOM <= MIN_CELL;
    var rest = shortTitles ? 40 / 3 : 28 / 3, reach = 40, most = 22, loose = 28, slack = 82;
    var wanted = 0;
    for (var j = 0; j < count; j++) wanted += rooms[j];
    if (span < wanted + slack) return titledLayout(span, rooms, CROWDED_OVERLAP);
    var lens = Math.max((span + rest * (count - 1)) / count, widest + reach);
    if ((lens * count - span) / (count - 1) > most) return titledLayout(span, rooms, loose);
    return evenLayout(span, count, lens);
  }
  function pitchAt(g, p) {
    var last = g.cells.length - 1;
    if (last < 1) return g.cells.length ? g.cells[0] : 1;
    var idx = Math.max(0, Math.min(last - 1, Math.floor(p)));
    return g.centers[idx + 1] - g.centers[idx];
  }
  function centerAt(g, p) {
    var last = g.cells.length - 1;
    if (!g.cells.length) return 0;
    if (last < 1) return g.centers[0] + p * pitchAt(g, 0);
    var idx = Math.max(0, Math.min(last - 1, Math.floor(p)));
    return g.centers[idx] + (p - idx) * pitchAt(g, p);
  }
  function lensAt(g, p) {
    var last = g.cells.length - 1;
    if (!g.cells.length) return 0;
    var c = Math.max(0, Math.min(last, p));
    var idx = Math.floor(c);
    if (idx >= last) return g.lensW[last];
    return g.lensW[idx] + (g.lensW[idx + 1] - g.lensW[idx]) * (c - idx);
  }
  function indexAt(g, dx) {
    var end = g.inset, last = g.cells.length - 1;
    for (var i = 0; i < last; i++) { end += g.cells[i]; if (dx < end) return i; }
    return Math.max(last, 0);
  }
  function positionAt(g, dx) {
    var last = g.cells.length - 1, i = 0;
    while (i < last - 1 && dx > g.centers[i + 1]) i++;
    return i + (dx - g.centers[i]) / Math.max(pitchAt(g, i), 1e-3);
  }
  // 透镜矩形（底栏内边距盒坐标，dp）：静止 lift=0 → 内高 54；抬起 lift=1 → 宽 +16、高 +16（_lensGrowth*2）
  function lensRect(g, lifted) {
    var l = lifted ? lift : 0;
    var growth = LENS_GROWTH * 2 * l;
    var w = lensAt(g, pos) + growth;
    var h = g.innerH + growth;
    return { x: BAR_PAD + centerAt(g, pos) - w / 2, y: BAR_PAD + (g.innerH - h) / 2, w: w, h: h };
  }
  function measureText(text, font) {
    mctx.font = font;
    return mctx.measureText(text).width;
  }
  function computeGeo() {
    var nr = nav.getBoundingClientRect();
    var cr = canvas.getBoundingClientRect();
    var cs = getComputedStyle(nav);
    var bl = parseFloat(cs.borderLeftWidth) || 0, bt = parseFloat(cs.borderTopWidth) || 0;
    var br = parseFloat(cs.borderRightWidth) || 0, bb = parseFloat(cs.borderBottomWidth) || 0;
    var barW = nr.width - bl - br, barH = nr.height - bt - bb;
    var cw = cr.width, ch = cr.height;
    if (!(barW > 8) || !(barH > 8) || !(cw > 8) || !(ch > 8)) return null;
    var span = barW - BAR_PAD * 2, innerH = barH - BAR_PAD * 2;
    var font = '650 10px ' + (getComputedStyle(document.body).fontFamily || 'sans-serif');
    var titles = links.map(function (a) { return measureText(a.textContent.trim(), font); });
    var lay = dockLayout(span, titles);
    var centers = [], start = lay.inset;
    for (var i = 0; i < lay.cells.length; i++) { centers.push(start + lay.cells[i] / 2); start += lay.cells[i]; }
    return {
      ox: (nr.left + bl) - cr.left, oy: (nr.top + bt) - cr.top,
      barW: barW, barH: barH, cw: cw, ch: ch,
      span: span, innerH: innerH, inset: lay.inset,
      cells: lay.cells, lensW: lay.lenses, centers: centers
    };
  }
  function layoutAnchors() {
    if (!geo) return;
    if (quality === 'off') {
      links.forEach(function (a) { a.style.left = ''; a.style.width = ''; });
      return;
    }
    links.forEach(function (a, i) {
      if (i >= geo.cells.length) return;
      a.style.left = (BAR_PAD + geo.centers[i] - geo.cells[i] / 2) + 'px';
      a.style.width = geo.cells[i] + 'px';
    });
  }
  function reloadGeo() {
    var g = computeGeo();
    if (!g) return;
    geo = g;
    layoutAnchors();
    resizeGL();
  }
  function currentIndex() {
    for (var i = 0; i < links.length; i++) if (links[i].getAttribute('aria-current') === 'page') return i;
    return 0;
  }

  /* ---------- 透镜 DOM（标准档的中性灰胶囊；超清档由着色器绘制） ---------- */
  function updateLensDom() {
    if (!geo || quality !== 'standard') return;
    var r = lensRect(geo, false);
    lensEl.style.width = r.w.toFixed(2) + 'px';
    lensEl.style.transform = 'translate3d(' + r.x.toFixed(2) + 'px,' + (r.y - BAR_PAD).toFixed(2) + 'px,0)';
  }

  /* ---------- 弹簧与帧循环 ---------- */
  /* 半隐式欧拉 + 子步积分：k = 3204（ω≈56.6）在 60Hz 下直接积分会发散，按 ≤4ms 子步保证稳定 */
  function stepSpring(dt, s, target, k, c) {
    var n = Math.max(1, Math.ceil(dt / 0.004));
    var h = dt / n;
    for (var i = 0; i < n; i++) {
      s.vel += (k * (target - s.v) - c * s.vel) * h;
      s.v += s.vel * h;
    }
    if (Math.abs(target - s.v) < 0.0005 && Math.abs(s.vel) < 0.004) { s.v = target; s.vel = 0; return false; }
    return true;
  }
  function tick(now) {
    animRaf = 0;
    if (quality === 'off') { animLast = 0; return; }
    var dt = animLast ? Math.min(Math.max((now - animLast) / 1000, 0.001), 0.034) : 0.016;
    animLast = now;
    var moving = false;
    if (stepSpring(dt, posS, posTarget, dragging ? FOLLOW_K : TRAVEL_K, dragging ? FOLLOW_C : TRAVEL_C)) moving = true;
    if (stepSpring(dt, liftS, liftTarget, PRESS_K, PRESS_C)) moving = true;
    pos = posS.v;
    lift = liftS.v;
    if (quality === 'standard') updateLensDom();
    if (!cssFallback) renderAll();
    if (moving) animRaf = requestAnimationFrame(tick); else animLast = 0;
  }
  function requestFrame() {
    if (!animRaf) animRaf = requestAnimationFrame(tick);
  }

  /* ---------- 指针：按下即抬起透镜，横向拖动连续跟随，松手落位并切页 ---------- */
  function localX(ev) {
    var cr = canvas.getBoundingClientRect();
    return ev.clientX - cr.left - geo.ox - BAR_PAD;
  }
  function clampIndex(g, i) { return Math.max(0, Math.min(g.cells.length - 1, i)); }
  function onPointerDown(ev) {
    if (quality === 'off' || !geo || !links.length) return;
    if (ev.pointerType === 'mouse' && ev.button !== 0) return;
    pressing = true; dragging = false; pointerId = ev.pointerId;
    downX = ev.clientX;
    posTarget = clampIndex(geo, indexAt(geo, localX(ev)));
    if (quality === 'ultra') liftTarget = 1;
    try { nav.setPointerCapture(ev.pointerId); } catch (e) { /* 老 WebView 无指针捕获 */ }
    requestFrame();
  }
  function onPointerMove(ev) {
    if (!pressing || ev.pointerId !== pointerId || !geo) return;
    if (!dragging && Math.abs(ev.clientX - downX) > 6) dragging = true;
    if (dragging) {
      posTarget = clampIndex(geo, positionAt(geo, localX(ev)));
      requestFrame();
    }
  }
  function onPointerUp(ev) {
    if (!pressing || ev.pointerId !== pointerId) return;
    pressing = false;
    var cancelled = ev.type === 'pointercancel';
    try { nav.releasePointerCapture(ev.pointerId); } catch (e) { /* 同上 */ }
    dragging = false;
    if (!geo) { liftTarget = 0; requestFrame(); return; }
    var idx = cancelled ? currentIndex() : clampIndex(geo, indexAt(geo, localX(ev)));
    posTarget = idx;
    liftTarget = 0;
    if (!cancelled && idx !== currentIndex()) {
      var a = links[idx];
      if (a) location.hash = a.getAttribute('href');
    }
    requestFrame();
  }

  /* ---------- 背景快照：SVG foreignObject → Image → 2D canvas → 纹理 ---------- */
  function escapeXml(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }
  function collectCss() {
    var out = '';
    for (var i = 0; i < document.styleSheets.length; i++) {
      var rules;
      try { rules = document.styleSheets[i].cssRules; } catch (e) { continue; }
      if (!rules) continue;
      for (var j = 0; j < rules.length; j++) out += rules[j].cssText + '\n';
    }
    return out;
  }
  function pageBg() {
    var bg = getComputedStyle(document.body).backgroundColor;
    if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') return dark ? '#0d0e12' : '#f1f2f4';
    return bg;
  }
  function buildSnapshotSvg() {
    var shell = document.querySelector('.app-shell');
    if (!shell) return '';
    var clone = shell.cloneNode(true);
    var navInClone = clone.querySelector('.bottom-nav');
    if (navInClone && navInClone.parentNode) navInClone.parentNode.removeChild(navInClone);
    var w = Math.max(1, Math.round(window.innerWidth || document.documentElement.clientWidth || 0));
    var H = window.innerHeight || document.documentElement.clientHeight || 0;
    if (!H) return '';
    var h = H + MARGIN + 24;
    var scrollY = Math.max(0, window.scrollY || window.pageYOffset || 0);
    if (!cssCache) cssCache = collectCss();
    // SVG 文档里没有 <html>：把 :root 改写到 <svg> 上承载整套 CSS 变量与 data-theme
    var css = cssCache.replace(/:root/g, 'svg');
    var bodyCs = getComputedStyle(document.body);
    var divStyle = 'width:' + w + 'px;height:' + h + 'px;position:relative;overflow:hidden;background:' + pageBg()
      + ';color:var(--text);font-size:14px;line-height:1.6;box-sizing:border-box;font-family:' + String(bodyCs.fontFamily).replace(/"/g, "'");
    // XMLSerializer 会把 <input> 等空元素写成自闭合并补齐 xmlns，outerHTML 是 HTML 序列化，塞进 SVG 会解析失败
    var markup;
    if (window.XMLSerializer) {
      try { markup = new XMLSerializer().serializeToString(clone); } catch (e) { markup = clone.outerHTML; }
    } else {
      markup = clone.outerHTML;
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" viewBox="0 0 ' + w + ' ' + h + '" data-theme="' + (dark ? 'dark' : 'light') + '">'
      + '<foreignObject x="0" y="0" width="' + w + '" height="' + h + '">'
      + '<div xmlns="http://www.w3.org/1999/xhtml" style="' + divStyle + '">'
      + '<style>' + escapeXml(css) + '</style>'
      + '<div style="position:absolute;left:0;top:' + (-scrollY) + 'px;width:' + w + 'px">' + markup + '</div>'
      + '</div></foreignObject></svg>';
  }
  function failToCss() {
    if (cssFallback) return;
    cssFallback = true;
    snapshotReady = false;
    nav.dataset.glassFallback = 'css';
    layoutAnchors();
    requestFrame();
  }
  function drawBackdrop(img) {
    var cr = canvas.getBoundingClientRect();
    var stripW = Math.max(1, cr.width), stripH = Math.max(1, cr.height + MARGIN * 2);
    var tw = Math.max(1, Math.round(stripW * SCALE)), th = Math.max(1, Math.round(stripH * SCALE));
    if (backdrop.width !== tw) backdrop.width = tw;
    if (backdrop.height !== th) backdrop.height = th;
    bctx.setTransform(tw / stripW, 0, 0, th / stripH, 0, 0);
    bctx.fillStyle = pageBg();
    bctx.fillRect(0, 0, stripW, stripH);
    // 源矩形允许越界：SVG 图片比视口多渲染一段，负坐标由 drawImage 按规范裁掉
    bctx.drawImage(img, cr.left, cr.top - MARGIN, stripW, stripH, 0, 0, stripW, stripH);
    gl.bindTexture(gl.TEXTURE_2D, texBackdrop);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, backdrop);
    snapScrollY = Math.max(0, window.scrollY || window.pageYOffset || 0);
  }
  function scheduleSnapshot(delay) {
    if (quality === 'off' || cssFallback) return;
    clearTimeout(snapTimer);
    snapTimer = setTimeout(takeSnapshot, delay == null ? 90 : delay);
  }
  function takeSnapshot() {
    snapTimer = 0;
    if (quality === 'off' || cssFallback || !glReady || !geo) return;
    if (snapBusy) { snapDirty = true; return; }
    var svg;
    try { svg = buildSnapshotSvg(); } catch (e) { failToCss(); return; }
    if (!svg) return;
    snapBusy = true;
    var img = new Image();
    img.decoding = 'async';
    img.onload = function () {
      snapBusy = false;
      if (quality === 'off' || cssFallback) return;
      try { drawBackdrop(img); } catch (e) { failToCss(); return; }
      snapshotReady = true;
      panY = 0;
      requestFrame();
      if (snapDirty) { snapDirty = false; scheduleSnapshot(40); }
    };
    img.onerror = function () {
      snapBusy = false;
      failToCss();
    };
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
  }

  /* ---------- 档位 ---------- */
  function syncUi() {
    nav.dataset.glass = quality;
    var cur = document.getElementById('glass-current');
    if (cur) cur.textContent = LABELS[quality];
    var note = document.getElementById('glass-note');
    if (note) note.textContent = NOTES[quality];
    buttons.forEach(function (b) {
      b.setAttribute('aria-pressed', b.getAttribute('data-glass') === quality ? 'true' : 'false');
    });
  }
  function applyQuality(reset) {
    syncUi();
    dark = document.documentElement.dataset.theme === 'dark';
    if (quality === 'off') {
      layoutAnchors();
      lensEl.style.width = '';
      lensEl.style.transform = '';
      return;
    }
    if (!ensureWebGL()) cssFallback = true; else cssFallback = false;
    if (cssFallback) nav.dataset.glassFallback = 'css'; else nav.removeAttribute('data-glass-fallback');
    reloadGeo();
    if (reset) {
      posTarget = currentIndex();
      posS.v = posTarget; posS.vel = 0;
      liftTarget = 0; liftS.v = 0; liftS.vel = 0;
      pos = posS.v; lift = 0;
    }
    updateLensDom();
    requestFrame();
    scheduleSnapshot(0);
  }
  function refresh() {
    if (quality === 'off') return;
    var d = document.documentElement.dataset.theme === 'dark';
    if (d !== dark) {
      dark = d; cssCache = null;
      scheduleSnapshot(0);
      requestFrame();
      return;
    }
    reloadGeo();
    if (!pressing && geo) { posTarget = currentIndex(); requestFrame(); }
    scheduleSnapshot(40);
  }

  /* ---------- 事件 ---------- */
  nav.addEventListener('pointerdown', onPointerDown);
  nav.addEventListener('pointermove', onPointerMove);
  nav.addEventListener('pointerup', onPointerUp);
  nav.addEventListener('pointercancel', onPointerUp);
  // 横向拖动时不能触发链接的原生拖拽，否则浏览器会发 pointercancel 打断透镜
  nav.addEventListener('dragstart', function (ev) { ev.preventDefault(); });

  buttons.forEach(function (btn) {
    btn.addEventListener('click', function () {
      var q = btn.getAttribute('data-glass');
      if (!QUALITIES[q] || q === quality) return;
      quality = q;
      try { localStorage.setItem(STORE, q); } catch (e) { /* 忽略 */ }
      applyQuality(true);
    });
  });

  window.addEventListener('scroll', function () {
    if (quality === 'off' || cssFallback || !snapshotReady) { scheduleSnapshot(160); return; }
    panY = Math.max(0, window.scrollY || window.pageYOffset || 0) - snapScrollY;
    var now = (window.performance && performance.now) ? performance.now() : Date.now();
    if (quality === 'ultra' || now - lastScrollRender > 60) { lastScrollRender = now; requestFrame(); }
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(function () { scheduleSnapshot(0); }, 150);
  }, { passive: true });

  window.addEventListener('resize', function () { reloadGeo(); scheduleSnapshot(140); });
  if (window.ResizeObserver) {
    var ro = new ResizeObserver(function () { reloadGeo(); scheduleSnapshot(140); });
    ro.observe(nav);
  }
  if (window.MutationObserver) {
    // 主题切换 → 换整套明暗参数并重抓背景
    new MutationObserver(function () {
      var d = document.documentElement.dataset.theme === 'dark';
      if (d === dark) return;
      dark = d; cssCache = null;
      if (quality !== 'off') { requestFrame(); scheduleSnapshot(0); }
    }).observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });

    // 页面内容变化（状态刷新、列表筛检、切页…）→ 防抖重抓；底栏自身的变动不算
    var shell = document.querySelector('.app-shell');
    if (shell) {
      new MutationObserver(function (muts) {
        if (quality === 'off' || cssFallback) return;
        for (var i = 0; i < muts.length; i++) {
          var t = muts[i].target;
          if (t === nav || (t && t.nodeType === 1 && nav.contains(t))) continue;
          if (t && t.nodeType !== 1 && t.parentNode && (t.parentNode === nav || nav.contains(t.parentNode))) continue;
          scheduleSnapshot(110);
          return;
        }
      }).observe(shell, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['hidden', 'class', 'data-state', 'aria-pressed'] });
    }
  }

  window.NanheGlass = {
    refresh: refresh,
    get quality() { return quality; },
    // 供自检 / 自动化测试读取内部状态（只读快照）
    debug: function () {
      return {
        quality: quality, fallback: cssFallback, glReady: glReady, snapshotReady: snapshotReady,
        snapBusy: snapBusy, lift: lift, pos: pos, posTarget: posTarget, panY: panY,
        geo: geo ? { ox: geo.ox, oy: geo.oy, barW: geo.barW, barH: geo.barH, cw: geo.cw, ch: geo.ch, cells: geo.cells, lensW: geo.lensW, centers: geo.centers, inset: geo.inset } : null
      };
    }
  };

  /* 启动：先把透镜对齐当前页，再交给 applyQuality 建立 WebGL 与首帧 */
  posTarget = currentIndex();
  posS.v = posTarget;
  applyQuality(true);
})();