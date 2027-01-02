'use strict';

// The colors of heatmaps. Julia says where each number is between the lowest and the highest one of its
// matrix, row or column (see src/heatmap.jl), and here that becomes a color. The choice of colors is that of all
// tabs, and is kept in a cookie, for the reason that the layout is (see app.js).

// Above this many cells, turning a heatmap on asks first.
const HEAT_WARNING = 10_000_000;

// From the lowest to the highest value, in the light and the dark theme. What is faint is close to the page.
const ONE_HUE = { light: ['#f1f6ff', '#1f5fcc'], dark: ['#1d2535', '#7fb0ff'] };
const TWO_HUES = { light: ['#2166ac', '#f7f7f7', '#b2182b'], dark: ['#5b9bf0', '#23262d', '#f0705f'] };

// The sequential and diverging colormaps of Colors.jl, at equal distances: `colormap(name, 101)[1:5:101]`. They are the same in both themes.
// Colors.jl has no `RdGn`: it is `RdBu` with another second hue, `colormap("RdBu", 101; h2 = 130)`.
const COLORMAPS = {
  Blues: 'f5fdff e9f9fc dcf4fa cfeff8 c1eaf6 b3e3f4 a4ddf2 94d5f0 85cded 75c3ea 65b9e7 55aee2 47a2dc 3a95d5 2f87cb 2878bf 2269b0 1d599d 184989 123871 0a2858',
  Grays: 'ffffff f9f9f9 f2f2f2 ebebeb e4e4e4 dcdcdc d3d3d3 c9c9c9 bfbfbf b4b4b4 a9a9a9 9c9c9c 8f8f8f 818181 727272 626262 515151 3f3f3f 2d2d2d 1b1b1b 000000',
  Greens: 'fafff8 eafee1 dcfcce cff8be c2f3af b6eea1 a9e794 9ce089 90d97d 82d073 75c769 68bd60 5ab258 4ca650 3e9948 308b40 207d39 0f6d32 005d2a 004b22 00391a',
  Oranges: 'fffbf8 fff5ec ffeee0 ffe7d2 ffdfc4 ffd6b6 ffcda6 ffc296 ffb785 ffab73 ff9d60 ff8e4d ff7d38 fe6a20 f5590b e3500c cf470d b93d0d a3340c 8c2a0a 732007',
  Purples: 'fbfbfb f5f4fb f0eefa e9e7f9 e2dff8 dbd7f6 d3cff4 cbc6f1 c2bcee b9b2ea afa7e5 a49ce0 9990da 8e82d2 8275c9 7666bf 6a56b3 5f45a5 533394 481e80 3c0468',
  Reds: 'fff1ee ffe9e5 ffe1db ffd8d0 ffcec5 ffc4ba ffb9ad ffada1 ffa193 ff9385 ff8576 ff7567 ff6356 ff5044 f63a31 e72823 d21e1b bb1716 a31212 880e0e 6d0b0c',
  BrBG: '482400 6c400e 8d5c21 a87635 be8f4b cfa563 ddba7c e7cc98 eedcb4 f3ebd3 f7f6f6 ccf2f0 afe9e4 96dcd6 7dccc5 66bab1 4fa59b 3a8d82 257266 135449 04332a',
  PiYG: '8d1352 b03174 ca4f91 dd6ba9 eb85bd f59ecd fab4da fdc8e5 fedbed fcebf4 fbf9fc e8f5cd d5edaf c2e295 add57e 97c668 80b554 67a140 4e8b2e 34711d 19550c',
  PRGn: '45044c 6a257b 854999 9c67b1 b182c5 c49bd5 d3b1e1 e0c5ea ead7f1 f1e7f5 f7f6f7 ddf0d5 c7e6be b1d8a8 9ac993 81b77c 66a264 498a4a 2c6e2f 0e4f12 002d00',
  RdBu: '610102 951612 c03229 e05143 f5705f ff8d7b ffa797 ffbfb0 ffd4c9 ffe6df f9f8f9 ddf0fc c5e5f9 acd7f5 91c7f0 76b4e8 5b9edc 4285c9 2d69ad 1a4b87 082c59',
  RdGn: '610102 951612 c03229 e05143 f5705f ff8d7b ffa797 ffbfb0 ffd4c9 ffe6df f4fbec c9fac2 abf2a5 8ee68b 74d673 5bc45e 45ad4b 31943a 1f7729 0e5719 033509',
  RdYlGn: '991c2f b83841 d0554b e27050 ee8955 f5a15d f9b66b fbc97c fcda90 fde8a5 f6f7b4 d8f494 c0ec81 a8e272 8ed666 74c85c 58b754 3ba54c 168f44 00783b 005d2f',
  Spectral: '94143d b93055 d54e61 e96d63 f58a62 fca464 febc6e fed07f fde294 fcf1a9 fdfdbe e8f7ad cbf09f a5e895 6edf93 00d39b 00c4a8 00afb7 0093c1 006bba 503d92',
};
for (const [name, colors] of Object.entries(COLORMAPS)) COLORMAPS[name] = colors.split(' ').map((c) => `#${c}`);

// The colormaps to choose from for one hue and for two, with what each is called. The first has the colors above.
const HEAT_MAPS = {
  one: { default: 'Default (fits the theme)', Blues: 'Blues', Grays: 'Grays', Greens: 'Greens', Oranges: 'Oranges', Purples: 'Purples', Reds: 'Reds' },
  two: {
    default: 'Default (fits the theme)', BrBG: 'BrBG (brown to blue-green)', PiYG: 'PiYG (pink to yellow-green)', PRGn: 'PRGn (purple to green)',
    RdBu: 'RdBu (red to blue)', RdGn: 'RdGn (red to green)', RdYlGn: 'RdYlGn (red to green via yellow)', Spectral: 'Spectral',
  },
};

const HEAT_PALETTES = {
  auto: ['Automatic', 'The two hues below if there are negative and positive numbers, or else the one hue'],
  one: ['One hue', 'From the lowest to the highest number'],
  two: ['Two hues', 'One for low numbers and one for high ones, which meet at zero or halfway'],
  custom: ['Your own', 'One, two or three colors'],
};

// `one` and `two` are the colormaps picked for one hue and for two. `colors` are those of the user's own palette, and
// `zero` says whether the middle one of three is for zero, as `two.zero` does for two hues.
let heatColors = { palette: 'auto', one: { map: 'default', invert: false }, two: { map: 'default', invert: false, zero: true }, colors: ['#2a9d8f', '#f4e9c9', '#d1495b'], zero: true };
{
  const saved = /(?:^|; )variable_explorer_heatmap=(auto|one|two|custom)_([01])_((?:[0-9a-f]{6}-?){1,3})_(\w+)-([01])_(\w+)-([01])-([01])(?:;|$)/.exec(document.cookie);
  const map = (kind, name, invert) => ({ map: Object.hasOwn(HEAT_MAPS[kind], name) ? name : 'default', invert: invert === '1' });
  if (saved) heatColors = { palette: saved[1], one: map('one', saved[4], saved[5]), two: { ...map('two', saved[6], saved[7]), zero: saved[8] === '1' }, zero: saved[2] === '1', colors: saved[3].split('-').filter(Boolean).map((c) => `#${c}`) };
}

function saveHeatColors() {
  const { palette, zero, colors, one, two } = heatColors;
  const map = (m) => `${m.map}-${m.invert ? 1 : 0}`;
  document.cookie = `variable_explorer_heatmap=${palette}_${zero ? 1 : 0}_${colors.map((c) => c.slice(1)).join('-')}_${map(one)}_${map(two)}-${two.zero ? 1 : 0}; max-age=31536000; path=/; samesite=strict`;
}

// The color at `t`, from 0 to 1, of a scale through `stops` at equal distances.
function mixStops(stops, t) {
  const at = Math.max(0, Math.min(1, t)) * (stops.length - 1);
  const k = Math.min(Math.floor(at), stops.length - 2);
  const part = (color, i) => parseInt(color.slice(i, i + 2), 16);
  return '#' + [1, 3, 5].map((i) => Math.round(part(stops[k], i) + (at - k) * (part(stops[k + 1], i) - part(stops[k], i))).toString(16).padStart(2, '0')).join('');
}

// The stops of the palette, and whether its middle is zero. `signed` says whether there are numbers on both sides of it.
function heatStops({ palette, colors, zero, ...maps }, signed) {
  const theme = isDark() ? 'dark' : 'light';
  if (palette === 'custom') return { stops: colors.length === 1 ? [isDark() ? '#181a1f' : '#ffffff', colors[0]] : colors, zero: zero && colors.length === 3 };
  const two = palette === 'two' || (palette === 'auto' && signed);
  const { map, invert } = two ? maps.two : maps.one;
  const stops = map === 'default' ? (two ? TWO_HUES : ONE_HUE)[theme] : COLORMAPS[map];
  return { stops: invert ? [...stops].reverse() : stops, zero: two && maps.two.zero };
}

// What row `k` of a block needs of the reply of Julia. The limits are those of the row, of each column, or the same for all. In a
// pivot table, a row has limits for each of its values, and so does all of it: `groups` says which value a column shows, from 1.
function heatRow({ levels, lo, hi, signed, groups, ngroups = 1 }, scale, k) {
  const line = (m) => (scale === 'col' ? m : (scale === 'row' ? k * ngroups : 0) + (groups ? groups[m] - 1 : 0));
  return levels[k].map((level, m) => (level === null ? null : { level, lo: lo[line(m)], hi: hi[line(m)], signed: signed[line(m)] }));
}

// The color of the cell in column `m` of the block, or `null`.
function heatColorOf(row, m) {
  const cell = row[m];
  if (!cell) return null;
  const { level, lo, hi, signed } = cell;
  const { stops, zero } = heatStops(heatColors, signed);
  if (!zero) return mixStops(stops, level);
  // The same distance from zero is equally strong on both sides.
  const far = Math.max(Math.abs(lo), Math.abs(hi));
  return mixStops(stops, far ? 0.5 + (lo / far + level * (hi / far - lo / far)) / 2 : 0.5);
}

function drawHeatmaps() { for (const tab of tabs.values()) if (tab.heat) tab.drawHeat(); }

// Ask for the palette. Nothing changes until the user agrees.
function pickHeatColors() {
  const title = newId();
  const picked = { ...heatColors, one: { ...heatColors.one }, two: { ...heatColors.two }, colors: [...heatColors.colors] };
  // Those that are left out are kept for when they are wanted again.
  const own = { low: picked.colors.length > 1 ? picked.colors[0] : '#2a9d8f', middle: picked.colors.length > 2 ? picked.colors[1] : '#f4e9c9', high: picked.colors[picked.colors.length - 1] };
  const count = el('select', { 'aria-label': 'Number of colors' }, ...[1, 2, 3].map((n) => el('option', { value: String(n) }, String(n))));
  count.value = String(picked.colors.length);
  const field = (key, label) => {
    const input = el('input', { type: 'color' });
    input.value = own[key];
    input.addEventListener('input', () => { own[key] = input.value; draw(); });
    return el('label', {}, label, input);
  };
  const fields = { low: field('low', 'Lowest'), middle: field('middle', 'Middle'), high: field('high', 'Highest') };
  const zeroBox = el('input', { type: 'checkbox' });
  zeroBox.checked = picked.zero;
  const zero = el('label', {}, zeroBox, 'The middle is zero');
  const custom = el('div', { class: 'heatoptions', role: 'group', 'aria-label': 'Your own colors' }, el('label', {}, 'Number of colors', count), fields.low, fields.middle, fields.high, zero);
  // The colormaps are also those of the automatic choice, so they can always be picked.
  const mapPicker = (kind) => {
    const name = HEAT_PALETTES[kind][0];
    const select = el('select', { 'aria-label': `Colormap: ${name}` }, ...Object.entries(HEAT_MAPS[kind]).map(([id, label]) => el('option', { value: id }, label)));
    select.value = picked[kind].map;
    select.addEventListener('change', () => { picked[kind].map = select.value; draw(); });
    const invert = el('button', { type: 'button', title: 'Swap the colors of the two ends', 'aria-label': `Invert: ${name}`, 'aria-pressed': String(picked[kind].invert) }, 'Invert');
    invert.addEventListener('click', () => {
      picked[kind].invert = !picked[kind].invert;
      invert.setAttribute('aria-pressed', String(picked[kind].invert));
      draw();
    });
    if (kind === 'one') return el('div', { class: 'heatoptions' }, select, invert);
    const zero = el('input', { type: 'checkbox' });
    zero.checked = picked.two.zero;
    zero.addEventListener('change', () => { picked.two.zero = zero.checked; });
    return el('div', { class: 'heatoptions', role: 'group', 'aria-label': name }, select, invert, el('label', {}, zero, 'The middle is zero'));
  };
  const swatches = {};
  const choices = Object.entries(HEAT_PALETTES).flatMap(([id, [label, text]]) => {
    const radio = el('input', { type: 'radio', name: title, value: id });
    radio.checked = id === picked.palette;
    radio.addEventListener('change', () => { picked.palette = id; draw(); });
    // The automatic one is either of the next two.
    if (id !== 'auto') swatches[id] = el('span', { class: 'swatch', 'aria-hidden': 'true' });
    const choice = el('label', { class: 'choice' }, radio, el('span', {}, label, el('span', { class: 'muted' }, text), swatches[id]));
    return id in HEAT_MAPS ? [choice, mapPicker(id)] : [choice];
  });
  const draw = () => {
    const n = Number(count.value);
    picked.colors = [n > 1 && own.low, n > 2 && own.middle, own.high].filter(Boolean);
    picked.zero = zeroBox.checked;
    custom.hidden = picked.palette !== 'custom';
    fields.low.hidden = n < 2;
    fields.middle.hidden = zero.hidden = n < 3;
    for (const [id, swatch] of Object.entries(swatches)) swatch.style.background = `linear-gradient(to right, ${heatStops({ ...picked, palette: id }, true).stops.join(', ')})`;
  };
  count.addEventListener('change', draw);
  zeroBox.addEventListener('change', draw);
  draw();
  const close = () => { box.close(); box.remove(); };
  const submit = (e) => {
    e.preventDefault();
    close();
    heatColors = picked;
    saveHeatColors();
    drawHeatmaps();
  };
  const box = el('dialog', { class: 'confirm', 'aria-labelledby': title, oncancel: close },
    el('form', { onsubmit: submit }, el('p', { id: title }, 'Colors of heatmaps'), el('fieldset', { 'aria-labelledby': title }, ...choices), custom,
      el('div', {}, el('button', { type: 'button', onclick: close }, 'Cancel'), el('button', { class: 'primary' }, 'Use these colors'))));
  document.body.append(box);
  box.showModal();
  box.querySelector('input[type="radio"]:checked').focus();
}
