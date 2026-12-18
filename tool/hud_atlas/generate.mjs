// Generates lib/src/glass/preview/hud_atlas.dart: the 4-bit glyph and icon
// atlas the G2 HUD renderer draws from (GOLDEN_STANDARD_PROPOSAL.md §10,
// direction B).
//
//   cd tool/hud_atlas && npm ci && npm run generate
//
// Sources, pinned:
// - Inter 4.1 (SIL OFL 1.1), release zip verified by SHA-256 and cached in
//   .cache/ (gitignored). Licence: third_party/inter/LICENSE.txt.
// - Phosphor Icons core 2.1.1 duotone (MIT). Licence:
//   third_party/phosphor-icons/LICENSE.
// - Gesture glyphs: original, defined below.
//
// Every glyph and icon layer is rendered by resvg from its outline, then its
// coverage is quantized to 0..15 so the atlas matches the panel's 16 levels.
import { Resvg } from '@resvg/resvg-js';
import opentype from 'opentype.js';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const here = path.dirname(new URL(import.meta.url).pathname);
const repo = path.resolve(here, '../..');
const cache = path.join(here, '.cache');
const INTER_URL = 'https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip';
const INTER_SHA256 = '9883fdd4a49d4fb66bd8177ba6625ef9a64aa45899767dde3d36aa425756b11e';

function interFont(file) {
  fs.mkdirSync(cache, { recursive: true });
  const zip = path.join(cache, 'Inter-4.1.zip');
  if (!fs.existsSync(zip)) {
    execFileSync('curl', ['-sSL', '-o', zip, INTER_URL]);
  }
  const digest = createHash('sha256').update(fs.readFileSync(zip)).digest('hex');
  if (digest !== INTER_SHA256) {
    throw new Error(`Inter zip hash mismatch: ${digest}`);
  }
  const out = path.join(cache, file);
  if (!fs.existsSync(out)) {
    fs.writeFileSync(out, execFileSync('unzip', ['-p', zip, `extras/ttf/${file}`], { maxBuffer: 1 << 26 }));
  }
  return opentype.parse(fs.readFileSync(out).buffer.slice(0));
}

// --- Faces ---------------------------------------------------------------------
// name, font file, size px, character set.
const ASCII = Array.from({ length: 95 }, (_, i) => String.fromCharCode(32 + i)).join('');
const SYMBOLS = '·…●○▶▷×–—°±€';
const FACES = [
  { name: 'body', file: 'Inter-Regular.ttf', size: 20, chars: ASCII + SYMBOLS },
  { name: 'label', file: 'Inter-SemiBold.ttf', size: 11, chars: ASCII + SYMBOLS },
  { name: 'status', file: 'Inter-SemiBold.ttf', size: 15, chars: ASCII + SYMBOLS },
  { name: 'value', file: 'Inter-Regular.ttf', size: 24, chars: ASCII + SYMBOLS },
  { name: 'hero', file: 'InterDisplay-Light.ttf', size: 64, chars: '0123456789:.,%+-− ' },
];

function rasterize(svgBody, w, h) {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="${w}" height="${h}" fill="#000"/>${svgBody}</svg>`;
  const px = new Resvg(svg, { shapeRendering: 2 }).render().pixels;
  const levels = new Uint8Array(w * h);
  for (let i = 0; i < levels.length; i++) levels[i] = Math.round(px[i * 4] / 17);
  return levels;
}

function packNibbles(levels) {
  const packed = Buffer.alloc(Math.ceil(levels.length / 2));
  for (let i = 0; i < levels.length; i += 2) packed[i >> 1] = (levels[i] << 4) | (levels[i + 1] ?? 0);
  return packed.toString('base64');
}

function buildFace(face) {
  const font = interFont(face.file);
  const scale = face.size / font.unitsPerEm;
  const ascent = Math.ceil(font.ascender * scale);
  const glyphs = [];
  for (const ch of new Set(face.chars)) {
    const g = font.charToGlyph(ch);
    if (!g || (g.index === 0 && ch !== ' ')) continue;
    const advance16 = Math.round(g.advanceWidth * scale * 16);
    const p = g.getPath(0, 0, face.size);
    const bb = p.getBoundingBox();
    if (!isFinite(bb.x1) || bb.x2 <= bb.x1) {
      glyphs.push({ ch, advance16, left: 0, top: 0, w: 0, h: 0, data: '' });
      continue;
    }
    const left = Math.floor(bb.x1);
    const top = Math.floor(bb.y1);
    const w = Math.ceil(bb.x2) - left + 1;
    const h = Math.ceil(bb.y2) - top + 1;
    const d = g.getPath(-left, -top, face.size).toPathData(3);
    const levels = rasterize(`<path d="${d}" fill="#fff"/>`, w, h);
    glyphs.push({ ch, advance16, left, top, w, h, data: packNibbles(levels) });
  }
  // Kerning for printable ASCII pairs (GPOS pair adjustments).
  const kern = [];
  const letters = ASCII.slice(1);
  for (const a of letters) {
    for (const b of letters) {
      const v = font.getKerningValue(font.charToGlyph(a), font.charToGlyph(b));
      const px16 = Math.round(v * scale * 16);
      if (px16 !== 0) kern.push([a, b, px16]);
    }
  }
  return { ...face, ascent, glyphs, kern };
}

// --- Icons -----------------------------------------------------------------------
const PHOSPHOR = path.join(here, 'node_modules/@phosphor-icons/core/assets/duotone');
const ICONS = [
  'sparkle', 'robot', 'cell-signal-high', 'cell-signal-low', 'cell-signal-none', 'microphone',
  'battery-high', 'battery-medium', 'battery-low', 'timer', 'tray', 'check-circle', 'clock',
  'pencil-simple', 'lock-simple', 'warning', 'warning-circle', 'envelope-simple', 'calendar-blank',
  'trash', 'chat-text', 'trend-up', 'trend-down', 'cpu', 'hard-drives', 'heartbeat', 'pause-circle',
  'play-circle', 'circle', 'arrows-clockwise', 'list-bullets', 'sun', 'moon', 'chart-line-up',
];
const ICON_SIZES = [20, 24, 32];

function phosphorLayers(name, size) {
  const svg = fs.readFileSync(path.join(PHOSPHOR, `${name}-duotone.svg`), 'utf8');
  const parts = [...svg.matchAll(/<(path|circle|rect|line|polyline|polygon)\b([^>]*?)\/>/g)];
  const wrap = (sel) => `<g transform="scale(${size / 256})">${parts.filter(([, , a]) => sel(/opacity="0\.2"/.test(a)))
    .map(([, t, a]) => `<${t}${a.replace(/opacity="0\.2"/, '')} fill="#fff"/>`).join('')}</g>`;
  return { body: rasterize(wrap((b) => b), size, size), ink: rasterize(wrap((b) => !b), size, size) };
}

// Gesture glyphs: dots and arrows, owner-approved round 3. 24-unit grid.
function gestureLayers(kind, size) {
  const k = size / 24;
  const c = (cx, cy, r, fill, stroke = 0) => stroke
    ? `<circle cx="${cx}" cy="${cy}" r="${r}" fill="none" stroke="#fff" stroke-width="${stroke}"/>`
    : `<circle cx="${cx}" cy="${cy}" r="${r}" fill="#fff"/>`;
  const chevrons = '<path d="M7 7 L12 2 L17 7" fill="none" stroke="#fff" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>' +
    '<path d="M7 17 L12 22 L17 17" fill="none" stroke="#fff" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>';
  const layers = {
    tap: { ink: c(12, 12, 4), body: c(12, 12, 9, 0, 2) },
    hold: { ink: c(12, 12, 4) + c(12, 12, 9, 0, 3), body: '' },
    double: { ink: c(6.5, 12, 4) + c(17.5, 12, 4), body: c(6.5, 12, 6.5, 0, 1.5) + c(17.5, 12, 6.5, 0, 1.5) },
    swipe: { ink: chevrons, body: c(12, 10, 1.6) + c(12, 14, 1.6) },
  }[kind];
  const g = (s) => `<g transform="scale(${k})">${s}</g>`;
  return { ink: rasterize(g(layers.ink), size, size), body: rasterize(g(layers.body), size, size) };
}

// --- Emit Dart -------------------------------------------------------------------------
const dartString = (s) => `'${s.replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/\$/g, '\\$')}'`;
let out = `// GENERATED by tool/hud_atlas/generate.mjs. Do not edit by hand.
//
// 4-bit glyph and icon atlas for the G2 HUD renderer (direction B).
// Coverage is quantized to 0..15, two pixels per byte, high nibble first,
// row-major, base64.
//
// Inter 4.1 — Copyright (c) 2016 The Inter Project Authors. SIL Open Font
// License 1.1; see third_party/inter/LICENSE.txt.
// Phosphor Icons 2.1.1 — Copyright (c) 2023 Phosphor Icons. MIT; see
// third_party/phosphor-icons/LICENSE.
// Gesture glyphs — original to this repository.
//
// Pure Dart, no Flutter imports.
library;

/// One rasterized glyph: [advance16] is the pen advance in 1/16 px;
/// [left]/[top] place the bitmap relative to the pen on the baseline.
final class AtlasGlyph {
  const AtlasGlyph(this.advance16, this.left, this.top, this.width, this.height, this.data);

  final int advance16;
  final int left;
  final int top;
  final int width;
  final int height;
  final String data;
}

/// A face at one size: glyphs by character, kerning pairs in 1/16 px.
final class AtlasFace {
  const AtlasFace({required this.size, required this.ascent, required this.glyphs, required this.kerning});

  final int size;
  final int ascent;
  final Map<String, AtlasGlyph> glyphs;
  final Map<String, int> kerning;
}

/// A two-layer icon: [ink] (meaning) and [body] (context) coverage maps.
final class AtlasIcon {
  const AtlasIcon(this.size, this.ink, this.body);

  final int size;
  final String ink;
  final String body;
}

`;
for (const face of FACES.map(buildFace)) {
  out += `/// ${face.file.replace('.ttf', '')} ${face.size} px.\nconst AtlasFace atlasFace${face.name[0].toUpperCase()}${face.name.slice(1)} = AtlasFace(\n  size: ${face.size},\n  ascent: ${face.ascent},\n  glyphs: <String, AtlasGlyph>{\n`;
  for (const g of face.glyphs) {
    out += `    ${dartString(g.ch)}: AtlasGlyph(${g.advance16}, ${g.left}, ${g.top}, ${g.w}, ${g.h}, ${dartString(g.data)}),\n`;
  }
  out += `  },\n  kerning: <String, int>{\n`;
  for (const [a, b, v] of face.kern) out += `    ${dartString(a + b)}: ${v},\n`;
  out += `  },\n);\n\n`;
}
out += `/// Phosphor duotone icons and gesture glyphs, keyed \`name@size\`.\nconst Map<String, AtlasIcon> atlasIcons = <String, AtlasIcon>{\n`;
for (const size of ICON_SIZES) {
  for (const name of ICONS) {
    const l = phosphorLayers(name, size);
    out += `  ${dartString(`${name}@${size}`)}: AtlasIcon(${size}, ${dartString(packNibbles(l.ink))}, ${dartString(packNibbles(l.body))}),\n`;
  }
}
for (const size of [16, 20, 24]) {
  for (const kind of ['tap', 'hold', 'double', 'swipe']) {
    const l = gestureLayers(kind, size);
    out += `  ${dartString(`gesture-${kind}@${size}`)}: AtlasIcon(${size}, ${dartString(packNibbles(l.ink))}, ${dartString(packNibbles(l.body))}),\n`;
  }
}
out += `};\n`;
const target = path.join(repo, 'lib/src/glass/preview/hud_atlas.dart');
fs.writeFileSync(target, out);
console.log(`wrote ${path.relative(repo, target)} (${(out.length / 1024).toFixed(0)} KB)`);
