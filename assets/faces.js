'use strict';

// The styling of a styled string in its editor: a preview, and a panel that changes the face of the selected text.
// Julia works out both. It gets the changes since the editor was opened as steps, each with the text as it was then,
// so that they move along with what is typed after them (see src/faces.jl).

const FACE_CHOICES = {
  weight: ['thin', 'extralight', 'light', 'semilight', 'normal', 'medium', 'semibold', 'bold', 'extrabold', 'black'],
  slant: ['normal', 'italic', 'oblique'],
};
const FACE_ATTRIBUTES = ['font', 'height', 'weight', 'slant', 'foreground', 'background', 'underline', 'strikethrough', 'inverse'];
const INHERIT_HELP = 'Named faces that fill in what isn\'t set above. If several set the same, the first one counts.';

class FaceEditor {
  // `input` is the text field, `names` the faces to inherit from, and `ask` sends what it gets to Julia.
  constructor(input, names, ask) {
    this.input = input;
    this.names = names;
    this.ask = ask;
    this.steps = [];
    this.accepted = 0;       // how many of them Julia has accepted
    this.asked = 0;          // to ignore replies that come after a later one
    this.face = null;        // the face that the panel shows
    this.fields = {};        // for each attribute, a function that shows its value
    this.preview = el('pre', { class: 'text', tabindex: '0', role: 'group', 'aria-label': 'Preview' });
    this.button = el('button', { 'aria-expanded': 'false', title: 'Change the font, color and other styles of the selected text', onclick: () => this.toggle() }, 'Font face');
    this.clearBtn = el('button', { hidden: '', title: 'Remove all styles from the selected text', onclick: () => this.clear() }, 'Clear styles');
    this.where = el('span', { class: 'muted where', role: 'status' });
    this.panel = this.makePanel();
    this.panel.hidden = true;
    this.root = el('div', { class: 'facearea' }, this.preview, el('div', { class: 'facebar' }, this.button, this.clearBtn, this.where), this.panel);
    const later = () => { clearTimeout(this.timer); this.timer = setTimeout(() => this.update(), 150); };
    input.addEventListener('input', later);
    // Of the document, as not all browsers send it to the text field.
    const selected = () => {
      if (!input.isConnected) document.removeEventListener('selectionchange', selected);
      else if (document.activeElement === input && !this.panel.hidden) later();
    };
    this.watch = () => document.addEventListener('selectionchange', selected);
  }

  // Called once it is on the page.
  start() {
    this.watch();
    this.update();
  }

  // While the text is saved, after which Julia would refuse to preview the old version. `pause(false)` goes on.
  pause(on = true) {
    this.paused = on;
    this.asked++;            // ignore the reply to come
    clearTimeout(this.timer);
    if (!on) this.update();
  }

  toggle() {
    this.panel.hidden = this.clearBtn.hidden = !this.panel.hidden;
    this.button.setAttribute('aria-expanded', String(!this.panel.hidden));
    if (this.panel.hidden) this.where.textContent = '';
    else this.update();
  }

  // The selected part, or all of the text if nothing is.
  range() {
    const { selectionStart: from, selectionEnd: to, value } = this.input;
    return from === to ? { from: 0, to: value.length, all: true } : { from, to, all: false };
  }

  async update() {
    clearTimeout(this.timer);
    if (this.paused || !this.input.isConnected) return;
    const n = ++this.asked, value = this.input.value, { from, to, all } = this.range();
    let reply;
    try {
      reply = await this.ask({ value, from, to, styling: this.steps });
    } catch (err) {
      if (n !== this.asked || !this.input.isConnected) return;
      if (err.busy) { this.timer = setTimeout(() => this.update(), 500); return; }
      // Without the changes since the last reply, if there are any, as one was refused.
      if (this.steps.length > this.accepted) { this.steps.length = this.accepted; this.update(); }
      toast(err.message, true);
      return;
    }
    if (n !== this.asked || !this.input.isConnected) return;
    this.accepted = this.steps.length;
    this.preview.replaceChildren(...styledNodes(value, reply.styles));
    if (this.panel.hidden) return;
    const part = value.slice(from, to);
    this.where.textContent = all ? 'For the whole text. Select a part to change only that.' : `For “${part.length > 40 ? `${part.slice(0, 40)}…` : part}”`;
    this.face = reply.face;
    for (const show of Object.values(this.fields)) show(reply.face);
  }

  change(set) {
    const value = this.input.value, { from, to } = this.range();
    if (from === to) return;
    this.steps.push({ text: value, from, to, set });
    this.update();
  }

  clear() {
    this.change(Object.fromEntries([...FACE_ATTRIBUTES, 'inherit'].map((k) => [k, null])));
  }

  makePanel() {
    const rows = [
      this.fontField(),
      this.heightField(),
      this.choiceField('weight', FACE_CHOICES.weight.map((v) => [v, v])),
      this.choiceField('slant', FACE_CHOICES.slant.map((v) => [v, v])),
      this.colorField('foreground'),
      this.colorField('background'),
      this.underlineField(),
      this.choiceField('strikethrough', [['true', 'yes'], ['false', 'no']], (v) => v === 'true'),
      this.choiceField('inverse', [['true', 'yes'], ['false', 'no']], (v) => v === 'true'),
      this.inheritField(),
    ];
    return el('div', { class: 'facepanel', role: 'group', 'aria-label': 'Font face' }, ...rows);
  }

  row(name, ...controls) {
    return el('div', { class: 'facerow' }, el('span', { class: 'name' }, name), ...controls);
  }

  // What to show for an attribute that isn't set: that it is mixed, or what it gets from the faces it inherits from.
  unset(face, k) {
    if (face.mixed.includes(k)) return 'mixed';
    const v = face.inherited[k];
    if (v === undefined) return 'not set';
    const text = v === true ? 'yes' : v === false ? 'no' : k === 'height' ? `${v.value}${v.unit === 'pt' ? ' pt' : '×'}` : v.kind ? [v.kind, v.color].filter(Boolean).join(', ') : v;
    return `inherited: ${text}`;
  }

  // A list of `options`, as pairs of a value and its text. The first, without a value, is for "not set".
  list(label, options, onchange) {
    const empty = el('option', { value: '' }, 'not set');
    const select = el('select', { 'aria-label': label, onchange: () => onchange(select.value) }, empty, ...options.map(([v, text]) => el('option', { value: v }, text)));
    // A value that isn't in the list is added to it.
    const show = (value, unset) => {
      empty.textContent = unset;
      if (value && ![...select.options].some((o) => o.value === value)) select.append(el('option', { value }, value));
      select.value = value;
    };
    return { select, show };
  }

  choiceField(k, options, parse = (v) => v) {
    const { select, show } = this.list(k, options, (v) => this.change({ [k]: v === '' ? null : parse(v) }));
    this.fields[k] = (face) => show(face[k] === null ? '' : String(face[k]), this.unset(face, k));
    return this.row(k, select);
  }

  fontField() {
    const input = el('input', { 'aria-label': 'font', spellcheck: 'false', onchange: () => this.change({ font: input.value.trim() || null }) });
    this.fields.font = (face) => { input.value = face.font || ''; input.placeholder = this.unset(face, 'font'); };
    return this.row('font', input);
  }

  heightField() {
    const set = () => {
      const value = input.value === '' ? null : Number(input.value);
      if (value === null && input.validity.badInput) return;
      this.change({ height: value === null ? null : { value, unit: unit.value } });
    };
    const input = el('input', { type: 'number', min: '0', step: 'any', 'aria-label': 'height', onchange: set });
    const unit = el('select', { 'aria-label': 'unit of the height', onchange: () => { if (input.value !== '') set(); } },
      el('option', { value: 'x' }, '× normal size'), el('option', { value: 'pt' }, 'points'));
    this.fields.height = (face) => {
      input.value = face.height ? String(face.height.value) : '';
      input.placeholder = this.unset(face, 'height');
      if (face.height) unit.value = face.height.unit;
    };
    return this.row('height', input, unit);
  }

  // A list of the colors of a terminal, and a field to pick any other. `change` gets the color or null.
  color(label, change) {
    const custom = el('input', { type: 'color', 'aria-label': `custom ${label}`, title: 'Pick any color', onchange: () => change(custom.value) });
    const colors = ['default', ...Object.keys(TERMINAL_COLORS)].map((c) => [c, c.replace('_', ' ')]);
    const { select, show } = this.list(label, colors, (v) => change(v || null));
    return {
      controls: [select, custom],
      show: (value, unset) => {
        show(value || '', unset);
        custom.value = /^#/.test(value || '') ? value : TERMINAL_COLORS[value] || '#808080';
      },
    };
  }

  colorField(k) {
    const { controls, show } = this.color(k, (v) => this.change({ [k]: v }));
    this.fields[k] = (face) => show(face[k], this.unset(face, k));
    return this.row(k, ...controls);
  }

  underlineField() {
    const k = 'underline';
    const { select, show } = this.list(k, [['false', 'none'], ...Object.keys(LINE_STYLES).map((s) => [s, s])],
      (v) => this.change({ [k]: v === '' ? null : v === 'false' ? false : { kind: v, color: this.face[k]?.color || null } }));
    // A color without a line gets one.
    const color = this.color('underline color', (v) => this.change({ [k]: { kind: this.face[k]?.kind || 'straight', color: v } }));
    this.fields[k] = (face) => {
      const line = face[k];
      show(line === null ? '' : line === false ? 'false' : line.kind, this.unset(face, k));
      color.show(line ? line.color : null, 'color of the text');
    };
    return this.row(k, select, ...color.controls);
  }

  inheritField() {
    const chosen = el('ol', { 'aria-label': 'inherited faces' });
    const add = el('select', { 'aria-label': 'add a face to inherit from' });
    const set = (names, focus) => { this.refocus = focus; this.change({ inherit: names }); };
    add.addEventListener('change', () => set([...this.face.inherit, add.value], null));
    this.fields.inherit = (face) => {
      const names = face.inherit;
      chosen.replaceChildren(...names.map((name, i) => el('li', {}, el('span', {}, name),
        i ? el('button', { 'aria-label': `Move ${name} up`, title: 'Let it go before the one above', onclick: () => set([...names.slice(0, i - 1), name, names[i - 1], ...names.slice(i + 1)], name) }, '↑') : null,
        el('button', { 'aria-label': `Remove ${name}`, title: 'Remove', 'data-name': name, onclick: () => set(names.filter((n) => n !== name), '') }, '×'))));
      const mixed = face.mixed.includes('inherit');
      add.replaceChildren(el('option', { value: '' }, mixed ? 'mixed: replace with…' : 'add…'), ...this.names.filter((n) => !names.includes(n)).map((n) => el('option', { value: n }, n)));
      // The button that was pressed is gone.
      if (this.refocus != null) ([...chosen.querySelectorAll('button[data-name]')].find((b) => b.dataset.name === this.refocus) || add).focus();
      this.refocus = null;
    };
    const row = this.row('inherit', chosen, add, el('span', { class: 'muted help' }, INHERIT_HELP));
    row.classList.add('wide');
    return row;
  }
}
