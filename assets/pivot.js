'use strict';

// The pane beside a pivot table where its layout is chosen, as in a spreadsheet: tick a
// field, or drag it to an area. Julia does the calculations (see src/pivot.jl, which also
// describes a layout). The other scripts' functions are only used once the page has loaded.

const PIVOT_AREAS = [
  { id: 'filters', label: 'Filters', hint: 'Rows to include' },
  { id: 'columns', label: 'Columns', hint: 'Items across the top' },
  { id: 'rows', label: 'Rows', hint: 'Items down the side' },
  { id: 'values', label: 'Values', hint: 'Rows are counted' },
];

const PIVOT_AGGS = [
  { id: 'sum', label: 'Sum', numbers: true },
  { id: 'count', label: 'Count' },
  { id: 'distinct', label: 'Distinct count' },
  { id: 'mean', label: 'Mean', numbers: true },
  { id: 'median', label: 'Median', numbers: true },
  { id: 'min', label: 'Min' },
  { id: 'max', label: 'Max' },
  { id: 'std', label: 'Std. deviation', numbers: true },
];

const PIVOT_SHARES = [
  { id: null, label: 'Show the value itself' },
  { id: 'total', label: '% of total' },
  { id: 'row', label: '% of row' },
  { id: 'column', label: '% of column' },
];

const PIVOT_GROUPS = [
  { id: 'value', label: 'Each value' },
  { id: 'bins', label: 'Bins', for: 'number' },
  { id: 'year', label: 'Year', for: 'time' },
  { id: 'quarter', label: 'Quarter', for: 'time' },
  { id: 'month', label: 'Month', for: 'time' },
  { id: 'day', label: 'Day', for: 'datetime' },
  { id: 'hour', label: 'Hour of day', for: 'datetime' },
  { id: 'weekday', label: 'Weekday', for: 'time' },
  { id: 'monthofyear', label: 'Month of year', for: 'time' },
];

// The layouts chosen so far, so that a pivot table opens again as it was closed.
const pivotLayouts = new Map();

function pivotKey(ref, path) { return tabKey(ref, path) + '\u0000pivot'; }

function openPivot(ref, path, title) {
  const key = pivotKey(ref, path);
  if (!tabs.has(key)) tabs.set(key, new Tab(key, ref, path, `${title} pivot`, { path, title }));
  activateTab(key);
}

class PivotPane {
  constructor(tab, source) {
    this.tab = tab;
    this.source = source;
    this.layout = pivotLayouts.get(tab.key) ||
      { filters: [], columns: [], rows: [], values: [], totals: true, subtotals: true };
    this.fields = [];
    this.search = '';
    this.openFilter = null;   // the filter whose items are listed
    this.el = el('aside', { class: 'pivotpane', 'aria-label': 'Pivot table fields' });
  }

  path() { return [...this.source.path, { p: this.layout }]; }

  isEmpty() { return !['rows', 'columns', 'values'].some((a) => this.layout[a].length); }

  // The columns of the table, which may have changed since the last time.
  async loadFields() {
    const d = await this.tab.ask('describe', { ...this.tab.ref, path: this.source.path });
    if (d.kind !== 'table') throw new Error(`${this.source.title} is no longer a table.`);
    const before = JSON.stringify(this.fields);
    this.fields = d.columns;
    if (JSON.stringify(this.fields) !== before) this.draw();
  }

  field(col) { return this.fields.find((f) => f.name === col); }

  // What can be chosen for a field.
  kinds(f) {
    const kinds = [];
    if (!f) return kinds;
    if (f.numeric && !/\bBool\b/.test(f.eltype)) kinds.push('number');
    if (f.time) kinds.push('time');
    if (f.time && /DateTime/.test(f.eltype)) kinds.push('datetime');
    return kinds;
  }

  groups(col) {
    const kinds = this.kinds(this.field(col));
    return PIVOT_GROUPS.filter((g) => !g.for || kinds.includes(g.for));
  }

  aggs(col) {
    const f = this.field(col);
    return PIVOT_AGGS.filter((a) => !a.numbers || !f || f.numeric || f.eltype === 'Any');
  }

  // -- Changing the layout

  changed() {
    pivotLayouts.set(this.tab.key, this.layout);
    this.tab.path = this.path();
    this.draw();
    this.tab.load();
  }

  newItem(area, col) {
    const f = this.field(col), kinds = this.kinds(f);
    if (area === 'filters') return { col, exclude: [] };
    if (area === 'values') return { col, agg: kinds.includes('number') ? 'sum' : 'count' };
    // An item for every date or decimal number is rarely what one wants.
    return { col, group: kinds.includes('time') ? 'month' : kinds.includes('number') && f.float ? 'bins' : 'value' };
  }

  // Put a field, or an item of another area, before position `at` of an area.
  place(from, area, at = this.layout[area].length) {
    const l = this.layout;
    this.openFilter = null;
    if (from.area === area) {
      const [item] = l[area].splice(from.index, 1);
      l[area].splice(at > from.index ? at - 1 : at, 0, item);
    } else {
      const item = this.newItem(area, from.col);
      if (from.area) {
        const [old] = l[from.area].splice(from.index, 1);
        // The grouping stays the same between rows, columns and filters.
        if (area !== 'values' && old.group) Object.assign(item, { group: old.group }, old.width ? { width: old.width } : {});
      }
      l[area].splice(at, 0, item);
    }
    if (area === 'filters') this.openFilter = Math.min(at, l.filters.length - 1);
    this.changed();
  }

  remove(area, index) {
    this.openFilter = null;
    this.layout[area].splice(index, 1);
    this.changed();
  }

  // Ticking a field puts numbers in Values and anything else in Rows.
  tick(col, on) {
    if (on) this.place({ col }, this.kinds(this.field(col)).includes('number') ? 'values' : 'rows');
    else {
      this.openFilter = null;
      for (const { id } of PIVOT_AREAS) this.layout[id] = this.layout[id].filter((i) => i.col !== col);
      this.changed();
    }
  }

  // -- Drawing

  draw() {
    const focus = this.el.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const scroll = this.el.scrollTop;
    const listScroll = this.el.querySelector('.fields')?.scrollTop || 0;
    const l = this.layout;
    const check = (key, label) => {
      const box = el('input', { type: 'checkbox', 'data-key': key });
      box.checked = l[key];
      box.addEventListener('change', () => { l[key] = box.checked; this.changed(); });
      return el('label', {}, box, ` ${label}`);
    };
    const clear = el('button', { 'data-key': 'clear', title: 'Remove all fields', onclick: () => {
      for (const { id } of PIVOT_AREAS) l[id] = [];
      this.openFilter = null;
      this.changed();
    } }, 'Clear');
    this.el.replaceChildren(
      el('header', {}, el('h2', {}, 'Fields'), clear),
      ...(this.fields.length > 12 ? [this.searchBox()] : []),
      this.fieldList(),
      el('p', { class: 'muted' }, 'Tick a field, or drag it to an area.'),
      ...PIVOT_AREAS.map((a) => this.area(a)),
      el('div', { class: 'options' }, check('totals', 'Grand totals'), check('subtotals', 'Subtotals')));
    this.el.scrollTop = scroll;
    this.el.querySelector('.fields').scrollTop = listScroll;
    // An item that is gone leaves the focus to the button that adds one to its area.
    if (focus) for (const key of [focus, `add:${focus.split(':')[0]}`]) {
      const node = [...this.el.querySelectorAll('[data-key]')].find((n) => n.dataset.key === key);
      if (node) { node.focus(); break; }
    }
  }

  searchBox() {
    const input = el('input', { type: 'search', placeholder: 'Find a field', 'aria-label': 'Find a field', 'data-key': 'search' });
    input.value = this.search;
    input.addEventListener('input', () => {
      this.search = input.value;
      this.el.querySelector('.fields').replaceWith(this.fieldList());
    });
    return input;
  }

  fieldList() {
    const l = this.layout;
    const list = el('ul', { class: 'fields', 'aria-label': 'Fields' });
    const needle = this.search.toLowerCase();
    for (const f of this.fields) {
      if (!f.name.toLowerCase().includes(needle)) continue;
      const box = el('input', { type: 'checkbox', 'data-key': `field:${f.name}` });
      box.checked = PIVOT_AREAS.some(({ id }) => l[id].some((i) => i.col === f.name));
      box.addEventListener('change', () => this.tick(f.name, box.checked));
      const li = el('li', { draggable: 'true', title: `${f.name} :: ${f.eltype}` },
        el('label', {}, box, el('span', { class: 'mono' }, f.name), el('span', { class: 'muted' }, f.eltype)));
      this.draggable(li, { col: f.name });
      li.addEventListener('contextmenu', (e) => showMenu(e, PIVOT_AREAS.map((a) => ({
        label: `Add to ${a.label}`, action: () => this.place({ col: f.name }, a.id),
      }))));
      list.append(li);
    }
    // Dragging an item out of its area, back to the fields, removes it.
    this.dropTarget(list, () => this.drag.area, () => this.remove(this.drag.area, this.drag.index));
    return list;
  }

  draggable(node, from) {
    node.addEventListener('dragstart', (e) => {
      this.drag = from;
      e.dataTransfer.effectAllowed = 'move';
      e.dataTransfer.setData('text/plain', from.col ?? '');
    });
    node.addEventListener('dragend', () => { this.drag = null; });
  }

  dropTarget(node, accepts, drop) {
    node.addEventListener('dragover', (e) => {
      if (!this.drag || !accepts()) return;
      e.preventDefault();
      node.classList.add('over');
    });
    node.addEventListener('dragleave', (e) => { if (!node.contains(e.relatedTarget)) node.classList.remove('over'); });
    node.addEventListener('drop', (e) => {
      node.classList.remove('over');
      if (!this.drag || !accepts()) return;
      e.preventDefault();
      drop(e);
      this.drag = null;
    });
  }

  area({ id, label, hint }) {
    const items = this.layout[id];
    const add = el('button', { 'data-key': `add:${id}`, title: `Add a field to ${label}`, 'aria-label': `Add a field to ${label}`, onclick: (e) => showMenu(below(e.currentTarget),
      this.fields.map((f) => ({ label: f.name, hint: f.eltype, action: () => this.place({ col: f.name }, id) }))) }, '+');
    const list = el('ul', {}, ...items.map((item, k) => this.item(id, item, k)));
    if (!items.length) list.append(el('li', { class: 'muted' }, hint));
    const box = el('section', { class: 'area', 'data-area': id }, el('h3', {}, label, add), list);
    this.dropTarget(box, () => true, (e) => {
      // Before the first item whose middle is below the pointer. A row count, which has no
      // field, only makes sense as a value.
      if (this.drag.col == null && id !== 'values') return;
      const at = [...list.querySelectorAll(':scope > .item')].findIndex((n) => {
        const r = n.getBoundingClientRect();
        return e.clientY < r.top + r.height / 2;
      });
      this.place(this.drag, id, at < 0 ? items.length : at);
    });
    return box;
  }

  itemLabel(area, item) {
    if (area === 'values') {
      const share = PIVOT_SHARES.find((s) => s.id === item.show);
      const agg = PIVOT_AGGS.find((a) => a.id === item.agg);
      return (item.col == null ? 'Count of rows' : `${agg.label} of ${item.col}`) + (item.show ? ` (${share.label})` : '');
    }
    const group = PIVOT_GROUPS.find((g) => g.id === item.group);
    return item.col + (group && group.id !== 'value' ? ` (${group.label.toLowerCase()})` : '');
  }

  filterText(f) {
    if (f.only) return `${f.only.length} chosen`;
    return f.exclude.length ? `all but ${f.exclude.length}` : 'all';
  }

  item(area, item, index) {
    const label = this.itemLabel(area, item);
    const known = item.col == null || this.field(item.col);
    const key = `${area}:${index}`;
    const li = el('li', { class: known ? 'item' : 'item gone', title: known ? label : `The table has no column ${item.col}` });
    const open = area === 'filters' && this.openFilter === index;
    const name = el('button', { class: 'name', 'data-key': key }, el('span', {}, label));
    name.addEventListener('click', () => {
      if (area === 'filters') { this.openFilter = open ? null : index; this.draw(); }
      else showMenu(below(name), this.itemMenu(area, item, index));
    });
    li.addEventListener('contextmenu', (e) => { if (!e.target.closest('.items')) showMenu(e, this.itemMenu(area, item, index)); });
    const remove = el('button', { title: 'Remove', 'aria-label': `Remove ${label}`, 'data-key': `${key}:remove`, onclick: () => this.remove(area, index) }, '×');
    const row = el('div', { draggable: 'true' }, name);
    this.draggable(row, { area, index, col: item.col });
    if (area === 'filters') {
      name.setAttribute('aria-expanded', String(open));
      name.append(el('span', { class: 'muted chosen' }, this.filterText(item)));
    }
    if (item.group === 'bins') row.append(this.widthInput(item, key));
    row.append(remove);
    li.append(row);
    if (open) li.append(this.filterItems(item, name.querySelector('.chosen')));
    return li;
  }

  widthInput(item, key) {
    const input = el('input', { type: 'number', min: '0', step: 'any', placeholder: 'width', title: 'Width of the bins; empty to choose it automatically', 'aria-label': `Width of the bins of ${item.col}`, 'data-key': `${key}:width` });
    input.value = item.width || '';
    input.addEventListener('change', () => {
      const w = Number(input.value);
      if (w > 0) item.width = w;
      else delete item.width;
      this.resetFilter(item);
      this.changed();
    });
    return input;
  }

  // Other bins or groups are other items, so what was chosen no longer means anything.
  resetFilter(item) {
    if (!this.layout.filters.includes(item)) return;
    delete item.only;
    item.exclude = [];
  }

  itemMenu(area, item, index) {
    const mark = (on, label) => (on ? '✓ ' : '') + label;
    const set = (key, value) => () => {
      item[key] = value;
      if (key === 'group') { delete item.width; this.resetFilter(item); }
      this.changed();
    };
    const menu = [];
    if (area === 'values') {
      if (item.col != null) for (const a of this.aggs(item.col)) menu.push({ label: mark(a.id === item.agg, a.label), action: set('agg', a.id) });
      for (const s of PIVOT_SHARES) menu.push({ label: mark(s.id === (item.show ?? null), s.label), action: set('show', s.id) });
    } else {
      const groups = this.groups(item.col);
      if (groups.length > 1) for (const g of groups) menu.push({ label: mark(g.id === (item.group || 'value'), g.label), action: set('group', g.id) });
    }
    const here = { area, index, col: item.col };
    if (index > 0) menu.push({ label: 'Move up', action: () => this.place(here, area, index - 1) });
    if (index < this.layout[area].length - 1) menu.push({ label: 'Move down', action: () => this.place(here, area, index + 2) });
    if (item.col != null) for (const a of PIVOT_AREAS) if (a.id !== area) menu.push({ label: `Move to ${a.label}`, action: () => this.place(here, a.id) });
    menu.push({ label: 'Remove', action: () => this.remove(area, index) });
    return menu;
  }

  // The items of a filter's field, to tick those to include.
  filterItems(filter, chosen) {
    const list = el('ul');
    const more = el('p', { class: 'muted' });
    const search = el('input', { type: 'search', placeholder: 'Find an item', 'aria-label': 'Find an item', 'data-key': 'filtersearch' });
    const apply = () => {
      // Not `changed`, which would draw this list again under the pointer.
      chosen.textContent = this.filterText(filter);
      pivotLayouts.set(this.tab.key, this.layout);
      this.tab.path = this.path();
      this.tab.load();
    };
    const all = (on) => () => {
      if (on) { delete filter.only; filter.exclude = []; } else { delete filter.exclude; filter.only = []; }
      for (const box of list.querySelectorAll('input')) box.checked = on;
      apply();
    };
    let latest = 0;
    const load = async () => {
      const turn = ++latest;
      const { col, group, width } = filter;
      let res;
      try {
        res = await request('pivot_items', { ...this.tab.ref, path: this.source.path, field: { col, group, width }, search: search.value });
      } catch (err) {
        more.textContent = err.message;
        return;
      }
      if (turn !== latest) return;
      list.replaceChildren(...res.items.map(({ id, count }) => {
        const box = el('input', { type: 'checkbox' });
        box.checked = filter.only ? filter.only.includes(id) : !filter.exclude.includes(id);
        box.addEventListener('change', () => {
          const listed = filter.only || filter.exclude;
          if (box.checked === !!filter.only) listed.push(id);
          else listed.splice(listed.indexOf(id), 1);
          apply();
        });
        return el('li', {}, el('label', {}, box, el('span', { class: 'mono' }, id === null ? 'missing' : id === '' ? '(empty text)' : id), el('span', { class: 'muted' }, formatCount(count))));
      }));
      more.textContent = res.total > res.items.length ? `The first ${formatCount(res.items.length)} of ${formatCount(res.total)}. Type to find others.` : res.total ? '' : 'Nothing found.';
    };
    search.addEventListener('input', load);
    load();
    return el('div', { class: 'items' },
      el('div', { class: 'itembar' }, search, el('button', { onclick: all(true) }, 'All'), el('button', { onclick: all(false) }, 'None')),
      list, more);
  }
}

// Where to open the menu of a button that may have been pressed with the keyboard.
function below(button) {
  const r = button.getBoundingClientRect();
  return { preventDefault() {}, clientX: r.left, clientY: r.bottom };
}

// The path and title of the rows of the table behind a pivot cell. The values and totals
// of the layout don't matter for them, so they are left out.
function pivotCellRows(pane, rowIds, colIds) {
  const { rows, columns, filters } = pane.layout;
  const text = [...rowIds, ...colIds].map((id) => id ?? 'missing').join(', ');
  return {
    path: [...pane.source.path, { d: { spec: { rows, columns, filters }, rows: rowIds, columns: colIds } }],
    title: `${pane.source.title} (${text || 'all'})`,
  };
}

// Nest columns under the headers they share.
function nestHeaders(defs, headsOf) {
  const out = [];
  for (const def of defs) {
    const heads = headsOf(def);
    let level = out;
    for (const h of heads.slice(0, -1)) {
      let group = level[level.length - 1];
      if (!group || !group.children || group.headerName !== h) level.push(group = { headerName: h, children: [] });
      level = group.children;
    }
    level.push(def);
  }
  return out;
}
