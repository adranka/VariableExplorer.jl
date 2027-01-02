'use strict';

// ---------------------------------------------------------------------------
// Connection to Julia

const TOKEN = new URLSearchParams(location.search).get('token') || '';
const COLUMN_PAGE = 100;   // columns per page for wide matrices and tables
const BLOCK_SIZE = 100;    // rows per request
const MAX_REQUEST_BYTES = 15e6;   // HTTP.jl closes the connection on a message of more than 16 MiB
// A tab with a request that takes Julia longer than this, in seconds, is slow: twice in a row, or once. As in src/slow.jl.
const SLOW = 0.2, VERY_SLOW = 1;

let ws = null;
let READONLY = true;   // until Julia says otherwise
let nextId = 1;
const pending = new Map();

function connect() {
  ws = new WebSocket(`ws://${location.host}/ws?token=${encodeURIComponent(TOKEN)}`);
  ws.onopen = () => setStatus('');
  ws.onmessage = (ev) => {
    let msg;
    try { msg = JSON.parse(ev.data); } catch { return; }
    handleMessage(msg);
  };
  ws.onclose = () => {
    for (const p of pending.values()) p.reject(new Error('disconnected'));
    pending.clear();
    endRefresh();
    setStatus('Disconnected from Julia. Reconnecting…', true);
    setTimeout(connect, 1500);
  };
}

// `timed` is called with the seconds that Julia took for the reply.
function request(type, body, timed = () => {}) {
  return new Promise((resolve, reject) => {
    if (!ws || ws.readyState !== WebSocket.OPEN) {
      reject(new Error('not connected'));
      return;
    }
    const id = nextId++;
    pending.set(id, { resolve, reject, timed });
    ws.send(JSON.stringify({ id, type, ...body }));
  });
}

// Errors for the log of `variable_explorer(debug = true)`, until Julia says whether there is one.
let logging = null;
const unlogged = [];

function logError(text) {
  if (logging === false) return;
  unlogged.push(text);
  if (unlogged.length > 100) unlogged.shift();
  if (logging) sendLog();
}

function sendLog() {
  if (!ws || ws.readyState !== WebSocket.OPEN) return;   // sent after reconnecting
  for (const text of unlogged.splice(0)) request('log', { text }).catch(() => {});
}

function describeError(err) {
  if (!(err instanceof Error)) return String(err);
  return err.stack && err.stack.includes(err.message) ? err.stack : `${err}\n${err.stack || ''}`;
}

window.addEventListener('error', (ev) => logError(`${ev.message} (${ev.filename}:${ev.lineno})\n${ev.error ? describeError(ev.error) : ''}`));
window.addEventListener('unhandledrejection', (ev) => logError(`Unhandled: ${describeError(ev.reason)}`));

function handleMessage(msg) {
  switch (msg.type) {
    case 'reply': {
      const p = pending.get(msg.id);
      if (!p) return;
      pending.delete(msg.id);
      p.timed(msg.seconds || 0);
      if (msg.ok) p.resolve(msg.data);
      else {
        const err = new Error(msg.error);
        err.gone = !!msg.gone;
        err.busy = !!msg.busy;
        p.reject(err);
      }
      break;
    }
    case 'hello':
      READONLY = !!msg.readonly;
      logging = !!msg.debug;
      if (logging) sendLog();
      else unlogged.length = 0;
      document.getElementById('load').hidden = READONLY;
      setVariables('', msg.module, msg.vars, msg.refreshed);
      setStandins(msg.standins);
      if (msg.locals) startLocals(msg.locals);
      else endLocals(0);
      break;
    case 'locals':
      startLocals(msg);
      break;
    case 'locals_end':
      endLocals();
      break;
    case 'standins':
      setStandins(msg.names);
      break;
    case 'update':
      applyUpdate(msg);
      if (msg.command && !msg.scope && endRefresh()) toast('Refreshed the variables');
      break;
    case 'refresh':
      for (const tab of tabs.values()) tab.refreshing = true;
      break;
    case 'renamed':
      columnRenamed(msg);
      break;
    case 'renamed_variable':
      variableRenamed(msg);
      break;
    case 'edited':
      for (const tab of tabs.values()) if (tab.editId !== msg.from) tab.markStale(true);
      break;
  }
}

// A column of the table at `path` has a new name. Tabs of this table, and the layout of its pivot table, know columns by name.
function columnRenamed({ name, scope, path, old, new: now }) {
  const at = JSON.stringify(path);
  for (const tab of tabs.values()) {
    if (!tab.pivot && tab.ref.name === name && tab.ref.scope === scope && JSON.stringify(tab.path) === at) tab.columnRenamed(old, now);
  }
  const layout = pivotLayouts.get(pivotKey({ name, scope }, path));
  if (layout) for (const { id } of PIVOT_AREAS) for (const item of layout[id]) if (item.col === old) item.col = now;
}

// A variable of the module has a new name. Its tabs follow it. The list changes with the `update` that comes next, which also loads
// the tabs again.
function variableRenamed({ old, new: now }) {
  const from = tabKey({ scope: '', name: old }, []).slice(0, -2), to = tabKey({ scope: '', name: now }, []).slice(0, -2);
  const rename = (key) => to + key.slice(from.length);
  for (const key of [...pivotLayouts.keys()].filter((k) => k.startsWith(to))) pivotLayouts.delete(key);   // of an earlier variable
  for (const [key, layout] of [...pivotLayouts]) {
    if (!key.startsWith(from)) continue;
    pivotLayouts.delete(key);
    pivotLayouts.set(rename(key), layout);
  }
  for (const tab of [...tabs.values()].filter((t) => t.key.startsWith(from))) {
    const key = rename(tab.key);
    closeTab(key);   // left from an earlier variable of that name
    tabs.delete(tab.key);
    tabs.set(key, tab);
    tab.variableRenamed(key, now);
  }
}

function setStatus(text, bad = false) {
  const el = document.getElementById('status');
  el.textContent = text;
  el.classList.toggle('bad', bad);
}

// Have a screen reader say `text`. The element is always in the page, as one that has just been
// shown is often not read.
let announceTimer = null;

function announce(text) {
  const box = document.getElementById('announcer');
  box.textContent = '';   // so that the same text is read again
  clearTimeout(announceTimer);
  announceTimer = setTimeout(() => { box.textContent = text; }, 50);
}

// An error as the window shows it. Those of Julia start with a lowercase letter, as is usual there. A name or
// code at the start stays as it is.
function errorText(message) { return message.replace(/^[a-z]+(?=[\s'])/, (word) => word[0].toUpperCase() + word.slice(1)); }

// Set the text of an element that is read when it changes, which it isn't if it stays the same.
function setText(node, text) { if (node.textContent !== text) node.textContent = text; }

// Replace the buttons of a group, keeping the focus on the one in the same place.
function replaceButtons(box, buttons) {
  const i = [...box.children].indexOf(document.activeElement);
  box.replaceChildren(...buttons);
  if (i >= 0) box.children[i]?.focus();
}

// Redraw what is in `host`, keeping the focus on the control with the same `data-focus`, or if that
// can't be used now, on one beside it.
function keepFocus(host, redraw) {
  const key = host.contains(document.activeElement) ? document.activeElement.dataset.focus : null;
  redraw();
  if (!key) return;
  const node = host.querySelector(`[data-focus="${key}"]`);
  if (node && !node.disabled) node.focus();
  else host.querySelector('.colpager :is(button, input, select):not(:disabled)')?.focus();
}

let lastId = 0;
function newId() { return `ve-${++lastId}`; }

// ---------------------------------------------------------------------------
// Grid theme, light or dark as the rest of the page (see theme.js)

const grids = new Set();

function gridTheme() {
  return agGrid.themeQuartz
    .withPart(isDark() ? agGrid.colorSchemeDark : agGrid.colorSchemeLight)
    .withParams({ fontSize: 13, headerFontSize: 13, spacing: 5, wrapperBorderRadius: 0, wrapperBorder: false, inputBorder: { color: 'var(--control-border)' } });
}

function updateGridThemes() {
  for (const api of grids) if (!api.isDestroyed()) api.setGridOption('theme', gridTheme());
  drawHeatmaps();
}

systemDark.addEventListener('change', updateGridThemes);

document.getElementById('themebtn').addEventListener('click', (e) => showMenu(below(e.currentTarget), Object.entries(THEMES).map(([to, label]) => ({
  label: `${to === theme ? '✓ ' : ''}${label}`,
  action: () => { setTheme(to); updateGridThemes(); },
}))));

// `label` is the name of the grid for screen readers.
function createGrid(el, label, options) {
  const api = agGrid.createGrid(el, {
    theme: gridTheme(),
    ensureDomOrder: true,   // screen readers read the rows in the order of the page
    // Tab leaves the grid, as it would take thousands of them to get past a long one. The arrow keys
    // go from cell to cell, and while editing Tab still goes to the next one. From the headers it goes to
    // the cells.
    tabToNextCell: (p) => (p.editing && p.nextCellPosition) || false,
    tabToNextHeader: (p) => (p.backwards || !p.api.getDisplayedRowCount() ? false : { headerRowIndex: -1, column: p.api.getFocusedCell()?.column ?? p.previousHeaderPosition.column }),
    ...options,
  });
  api.setGridAriaProperty('label', label);
  grids.add(api);
  return api;
}

function destroyGrid(api) {
  if (!api) return;
  grids.delete(api);
  if (!api.isDestroyed()) api.destroy();
}

// The id of the column whose header is at `target`, or `null`.
function headerColumn(target) {
  const header = target.closest('.ag-header-cell');
  return header && !header.matches('.ag-floating-filter') ? header.getAttribute('col-id') : null;
}

// The menu item that opens a menu to move and resize a column, for those who can't drag its header. That
// menu stays open, to click more than once.
function columnLayoutItem(ev, api, colId, movable = true) {
  const column = api.getColumn(colId);
  const resize = (by) => () => {
    const { minWidth = 50 } = column.getColDef();
    api.setColumnWidths([{ key: colId, newWidth: Math.max(minWidth, column.getActualWidth() + by) }]);
    announce(`${column.getActualWidth()} pixels wide`);
  };
  const move = (by) => () => {
    // Not past the row numbers, which stay at the start.
    const shown = api.getAllDisplayedColumns().filter((c) => c.getPinned() === column.getPinned());
    const next = shown[shown.indexOf(column) + by];
    if (next) {
      api.moveColumns([colId], api.getAllGridColumns().indexOf(next));
      api.ensureColumnVisible(colId);
    }
    announce(`Column ${shown.indexOf(column) + (next ? by : 0) + 1} of ${shown.length}`);
  };
  return { label: movable ? 'Move or resize…' : 'Resize…', action: () => showMenu(ev, [
    ...(movable ? [{ label: 'Move left', stay: true, action: move(-1) }, { label: 'Move right', stay: true, action: move(1) }] : []),
    { label: 'Wider', stay: true, action: resize(20) },
    { label: 'Narrower', stay: true, action: resize(-20) },
    { label: 'Fit to contents', stay: true, action: () => { api.autoSizeColumns([colId]); announce(`${column.getActualWidth()} pixels wide`); } },
  ]) };
}

// Numbers are shown with 7 significant digits, in Julia's style (1.0, 1.0e9); the
// tooltip has the full value.
function formatNumber(v, isFloat) {
  if (typeof v !== 'number') return v == null ? '' : String(v);
  const a = Math.abs(v);
  if (!isFloat && Number.isInteger(v)) return String(v);
  if (a !== 0 && (a >= 1e7 || a < 1e-4)) {
    const [mant, exp] = v.toExponential(6).split('e');
    let m = mant.replace(/0+$/, '');
    if (m.endsWith('.')) m += '0';
    return `${m}e${exp.replace('+', '')}`;
  }
  if (Number.isInteger(v)) return v.toFixed(1);
  return String(Number(v.toPrecision(7)));
}

// Formats the user can pick for a column of numbers. They change only what is shown:
// sorting, filtering, editing and copying use the value itself. The scales are those of
// `autoscale` in Format.jl.
const NUMBER_FORMATS = [
  { id: 'default', label: 'Default' },
  { id: 'commas', label: 'Commas', example: '1,234,567' },
  { id: 'metric', label: 'Metric', example: '1.235M', base: 1000, units: ['', 'k', 'M', 'G', 'T', 'P', 'E', 'Z', 'Y'], small: ['m', 'μ', 'n', 'p'] },
  { id: 'binary', label: 'Binary', example: '1.177Mi', base: 1024, units: ['', 'Ki', 'Mi', 'Gi', 'Ti', 'Pi', 'Ei', 'Zi', 'Yi'] },
  { id: 'finance', label: 'Finance', example: '1.235m', base: 1000, units: ['', 'k', 'm', 'b', 't'] },
];

function formatAs(id, v, isFloat) {
  // Integers too big for a JavaScript number arrive as text.
  const bigInt = typeof v === 'string' && /^-?\d+$/.test(v);
  const f = NUMBER_FORMATS.find((x) => x.id === id);
  if (!f || f.id === 'default' || !(bigInt || typeof v === 'number')) return formatNumber(v, isFloat);
  if (f.id === 'commas') {
    if (bigInt || (!isFloat && Number.isInteger(v))) return String(v).replace(/\B(?=(\d{3})+$)/g, ',');
    const a = Math.abs(v);
    return a >= 1000 && a < 1e15 ? v.toLocaleString('en-US', { maximumFractionDigits: 2 }) : formatNumber(v, isFloat);
  }
  return autoscale(Number(v), f) ?? formatNumber(v, isFloat);
}

// `v` with 4 significant digits and a unit, or null if no unit fits.
function autoscale(v, { base, units, small = [] }) {
  if (v === 0) return '0';
  const round = (x) => Number(x.toPrecision(4));
  let x = Math.abs(v), k = 0;
  while (round(x) >= base && k < units.length - 1) { x /= base; k++; }
  while (round(x) < 1 && -k < small.length) { x *= base; k--; }
  if (round(x) >= 10 * base || x < 1e-4) return null;
  return (v < 0 ? '-' : '') + round(x) + (k < 0 ? small[-k - 1] : units[k]);
}

function fullValue(v, isFloat) {
  if (typeof v === 'number' && isFloat && Number.isInteger(v) && Math.abs(v) < 1e15) return v.toFixed(1);
  return v == null ? '' : String(v);
}

// ---------------------------------------------------------------------------
// Variable list

// The variables of the module, and, while a debugger such as Infiltrator.jl has stopped the
// program, those it can use there. A variable is known by a `ref`: its name and scope.
const scopes = { '': { title: '', vars: new Map() }, locals: null };
let shownScope = '';
let followLocals = true;   // show the locals when the program stops, unless the user went back
let localsTimer = null;
let varApi = null;
let varSelection = null;   // which variables are selected, for the actions that take several

// The type of a variable with how it is declared: `const Int64`, `::Int64`, or `Int64 (::Real)` if other
// types fit it too.
function typeText(d) {
  if (!d.declared) return d.type;
  if (d.declared === 'const') return `const ${d.type}`;
  return d.declared === `::${d.type}` ? d.declared : `${d.type} (${d.declared})`;
}

function typeTip(d) {
  if (!d.declared) return d.type;
  return d.declared === 'const' ? `${d.type}. A constant, so it can't be set to another value.`
    : `${d.type}. Declared as ${d.name || 'x'}${d.declared}, so it can only be set to values of that type.`;
}

function varRef(name) { return { name, scope: shownScope }; }

function initVariableList() {
  varApi = createGrid(document.getElementById('vargrid'), 'Variables', {
    columnDefs: [
      { field: 'name', headerName: 'Name', sort: 'asc', comparator: (a, b) => a.localeCompare(b, undefined, { sensitivity: 'base', numeric: true }), cellClass: 'mono', width: 110, minWidth: 60, cellAriaRole: 'rowheader' },
      { field: 'preview', headerName: 'Value', flex: 3, minWidth: 120, cellClass: 'mono', tooltipField: 'preview' },
      { field: 'size', headerName: 'Size', width: 100, minWidth: 60, cellClass: 'mono' },
      {
        colId: 'type', headerName: 'Type', flex: 2, minWidth: 90, cellClass: 'mono',
        valueGetter: (p) => p.data && typeText(p.data),
        tooltipValueGetter: (p) => p.data && typeTip(p.data),
        comparator: (a, b, m, n) => m.data.type.localeCompare(n.data.type) || a.localeCompare(b),
      },
    ],
    defaultColDef: { resizable: true, sortable: true },
    getRowId: (p) => p.data.name,
    rowSelection: { mode: 'multiRow', checkboxes: false, headerCheckbox: false, enableClickSelection: false },
    onSelectionChanged: updateCount,
    // A double click starts with a click, whose temporary tab it then keeps. With Ctrl or Shift, clicks only select.
    onRowClicked: (e) => { if (varSelection.pick(e.node, e.event)) openTab(varRef(e.data.name), [], e.data.name, true); },
    onRowDoubleClicked: (e) => { if (!e.event.shiftKey && !e.event.ctrlKey && !e.event.metaKey) openTab(varRef(e.data.name), [], e.data.name); },
    onCellKeyDown: (e) => {
      if (!e.data) return;
      // Of several that are selected, Enter opens only the focused one, as in VS Code.
      if (e.event.key === 'Enter') { varSelection.only(e.node); openTab(varRef(e.data.name), [], e.data.name); }
      else if (e.event.key === ' ') { varSelection.only(e.node); openTab(varRef(e.data.name), [], e.data.name, true); }
      else if (isCopyKey(e.event)) { e.event.preventDefault(); copyValue(varTarget(e.data.name)); }
      else if (isCopyKey(e.event, true)) { e.event.preventDefault(); copyValue(varTarget(e.data.name), 'julia'); }
    },
    onCellContextMenu: (e) => {
      if (!e.data) return;
      // On one of several that are selected, the menu is for all of them.
      if (!e.node.isSelected()) varSelection.only(e.node);
      const names = varSelection.rows().map((node) => node.data.name);
      if (names.length > 1) {
        const scope = shownScope;
        showMenu(e.event, [
          { label: 'Copy names', action: () => copyText(names.join('\n'), `Copied ${formatCount(names.length)} names`) },
          { label: `Save ${countVariables(names.length)} as JLD2…`, action: () => saveVariables(names, scope) },
          ...(READONLY || scope ? [] : [{ label: `Delete ${countVariables(names.length)}…`, action: () => deleteVariables(names) }]),
        ]);
        return;
      }
      const t = varTarget(e.data.name);
      showMenu(e.event, [
        { label: 'Open', action: () => openTab(t.ref, [], t.title) },
        ...(e.data.kind === 'table' ? [{ label: 'Pivot table', action: () => openPivot(t.ref, [], t.title) }] : []),
        { label: 'Copy name', action: () => copyText(e.data.name, `Copied the name ${e.data.name}`) },
        { label: 'Copy', hint: 'Ctrl+C', action: () => copyValue(t) },
        { label: 'Copy as Julia code', hint: 'Ctrl+Shift+C', action: () => copyValue(t, 'julia') },
        { label: exportLabel(e.data.tabular), action: () => exportValue(t) },
        { label: 'Save as JLD2…', action: () => saveVariables([t.ref.name], t.ref.scope) },
        // A debugger's locals can't be added to, renamed or deleted.
        ...(READONLY || shownScope ? [] : [
          { label: 'Duplicate…', action: () => duplicateVariable(t.ref) },
          { label: 'Rename…', action: () => renameVariable(t.ref) },
          { label: 'Delete…', action: () => deleteVariables([t.ref.name]) },
        ]),
      ]);
    },
    preventDefaultOnContextMenu: true,
    overlayNoRowsTemplate: '<span class="muted">No variables yet. Create one in the REPL.</span>',
    tooltipShowDelay: 600,
    animateRows: false,
  });
  varSelection = new RowSelection(document.getElementById('vargrid'), varApi);
  document.getElementById('vargrid').addEventListener('contextmenu', (ev) => {
    const colId = headerColumn(ev.target);
    if (colId) showMenu(ev, [columnLayoutItem(ev, varApi, colId)]);
  });
  document.getElementById('filter').addEventListener('input', (e) => {
    varApi.setGridOption('quickFilterText', e.target.value);
    updateCount();
  });
}

// Ask for a new name of a variable of the module.
function renameVariable(ref) {
  return newVariableDialog({
    question: `Rename ${ref.name} to`,
    label: 'New name',
    detail: `Functions that use ${ref.name} aren't changed, and no longer find it.`,
    start: ref.name,
    button: 'Rename',
    groups: () => [],
    busy: `Renaming ${ref.name}…`,
    create: (value) => request('rename', { ...ref, value }),
    done: (name) => `Renamed ${ref.name} to ${name}`,
  });
}

// Delete the variables of the module called `names`, if the user confirms it.
async function deleteVariables(names) {
  const { vars } = scopes[''];
  const consts = names.filter((name) => vars.get(name)?.declared === 'const').length;
  const note = "This can't be undone." + (consts ? ` The memory of ${names.length === 1 ? 'a constant' : 'constants'} is only freed when Julia restarts.` : '');
  const what = names.length === 1 ? names[0] : countVariables(names.length);
  if (!await (names.length === 1 ? confirmDialog(`Delete ${what}?`, note, 'Delete', false) : confirmDialog(`Delete ${what}? ${note}`, listNames(names), 'Delete'))) return;
  const at = Math.min(...names.map((name) => varApi.getRowNode(name)?.rowIndex ?? Infinity));
  const done = working(`Deleting ${what}…`);
  try {
    const deleted = await request('delete', { names, scope: '' });
    toast(deleted.length ? `Deleted ${deleted.length === 1 ? deleted[0] : countVariables(deleted.length)}` : 'Already deleted');
    // The focus was in a row that is gone, so it goes to the one that took its place.
    const last = varApi.getDisplayedRowCount() - 1;
    if (!shownScope && last >= 0 && at < Infinity && (document.activeElement === document.body || document.activeElement.closest('#vargrid'))) {
      varApi.ensureIndexVisible(Math.min(at, last));
      varApi.setFocusedCell(Math.min(at, last), 'name');
    }
  } catch (err) {
    toast(errorText(err.message), true);
  } finally {
    done();
  }
}

// Ask for the name of a duplicate, and how to make it.
async function duplicateVariable(ref) {
  let kinds;
  try {
    kinds = await request('duplicate_kinds', ref);
  } catch (err) {
    toast(errorText(err.message), true);
    return;
  }
  const option = (value, label, code, text) => {
    const off = !kinds.includes(value);
    return { value, label, code: (name) => `${name} = ${code}`, text: off ? 'This type has no method for copy.' : text, off };
  };
  await newVariableDialog({
    question: `Duplicate ${ref.name} as`,
    start: freeName(`${ref.name}_copy`),
    button: 'Duplicate',
    // Of a value in which nothing can change, all are the same.
    groups: () => (kinds.length === 1 ? [] : [{
      id: 'kind',
      legend: 'How to duplicate it',
      picked: ['copy', 'deepcopy', 'alias'].find((kind) => kinds.includes(kind)),
      options: [
        option('alias', 'Alias', ref.name, 'Another name for the same object. A change inside one shows in both.'),
        option('copy', 'Shallow copy', `copy(${ref.name})`, 'Copies the outer object. What is inside it, such as arrays in an array, is still shared.'),
        option('deepcopy', 'Deep copy', `deepcopy(${ref.name})`, 'Copies everything inside too, so nothing is shared.'),
      ],
    }]),
    busy: `Duplicating ${ref.name}…`,
    create: (value, { kind = 'alias' }) => request('duplicate', { ...ref, value, kind }),
    done: (name) => `Duplicated ${ref.name} as ${name}`,
  });
}

// Ask for the name of a variable made from a part of a tab, and how to make it. `part` is what Julia is told of it (see
// `on_extract_info`), `what` what it is called here, `start` a name for it, and `show` goes to it.
async function extractVariable(part, what, start, show = showVariable) {
  let choices;
  try {
    choices = await request('extract_info', part);
  } catch (err) {
    toast(errorText(err.message), true);
    return;
  }
  const { name: from } = part;
  const shapes = [...new Set(choices.map((c) => c.shape))];
  const KINDS = {
    alias: ['Alias', `The same object, not a copy. A change inside one shows in both.${part.part === 'cell' ? '' : ` Adding or removing elements can break ${from}.`}`],
    view: ['View', `Shares memory with ${from}. A change inside one shows in both.`],
    copy: ['Shallow copy', 'A change of its elements doesn\'t show in the other. What is inside them, such as arrays in an array, is still shared.'],
    deepcopy: ['Deep copy', 'Copies everything inside too, so nothing is shared.'],
  };
  await newVariableDialog({
    question: `New variable from ${what}`,
    start: freeName(start),
    button: 'Create',
    groups: ({ shape = shapes[0] }) => {
      const kinds = choices.filter((c) => c.shape === shape);
      return [
        ...(shapes.length > 1 ? [{ id: 'shape', legend: 'Shape', picked: shape, options: shapes.map((value) => ({ value, label: value === 'vector' ? 'Vector' : 'Matrix' })) }] : []),
        // With only one way there is nothing to choose, but its type is shown.
        { id: 'kind', legend: 'How to make it', picked: kinds[0].kind, note: kinds.length === 1 ? kinds[0].type : null,
          options: kinds.map(({ kind, type }) => ({ value: kind, label: KINDS[kind][0], code: () => type, text: KINDS[kind][1] })) },
      ];
    },
    busy: `Creating a variable from ${from}…`,
    create: (value, { shape = shapes[0], kind }) => request('extract', { ...part, value, shape, kind }),
    done: (name) => `Created ${name}`,
    show,
  });
}

// `name`, or if a variable has it already, with a number behind it.
function freeName(name) {
  const { vars } = scopes[''];
  let free = name;
  for (let i = 2; vars.has(free); i++) free = `${name}${i}`;
  return free;
}

// Ask for the name of a new variable, and once it exists go to it with `show`, by default in the list. `groups` gives the choices to make: of each its
// `id`, `legend`, `options` and the value of the one that is `picked` at first, or a `note` in place of the options. It is called
// again with what was picked when that changes. `create` gets the name and what was picked. The dialog stays open if Julia
// refuses the name. `label` is what screen readers call the input, and `detail` a text below it.
async function newVariableDialog({ question, label = 'Name of the new variable', detail, start, button: action, groups, busy, create, done: message, show = showVariable }) {
  const ids = { title: newId(), error: newId() };
  const input = el('input', { class: 'mono', spellcheck: 'false', autocomplete: 'off', 'aria-label': label, 'aria-describedby': ids.error });
  input.value = start;
  const error = el('p', { id: ids.error, class: 'problem', role: 'alert' });
  const picks = {};
  const host = el('div', { class: 'choices' });
  let codes = [];
  const drawCodes = () => codes.forEach((draw) => draw());
  const draw = () => {
    codes = [];
    const focused = host.contains(document.activeElement) ? document.activeElement : null;
    const at = focused && [focused.dataset.group, focused.value];
    host.replaceChildren(...groups(picks).map(({ id, legend, options, picked, note }) => {
      if (!options.some((o) => o.value === picks[id] && !o.off)) picks[id] = picked;
      if (note) return el('p', { class: 'muted' }, 'Type: ', el('span', { class: 'mono' }, note));
      return el('fieldset', {}, el('legend', {}, legend), ...options.map(({ value, label, code, text, off }) => {
        const radio = el('input', { type: 'radio', name: `${ids.title}-${id}`, value, 'data-group': id });
        radio.checked = value === picks[id];
        radio.disabled = !!off;
        radio.addEventListener('change', () => { picks[id] = value; draw(); });
        const shown = el('span', { class: 'mono' });
        if (code) codes.push(() => { shown.textContent = code(input.value.trim() || '…'); });
        return el('label', { class: off ? 'choice off' : 'choice' }, radio, el('span', {}, code ? `${label}: ` : label, shown, text ? el('span', { class: 'muted' }, text) : null));
      }));
    }));
    drawCodes();
    if (at) [...host.querySelectorAll('input')].find((r) => r.dataset.group === at[0] && r.value === at[1])?.focus();
  };
  draw();
  input.addEventListener('input', () => { drawCodes(); error.textContent = ''; });
  const button = el('button', { class: 'primary' }, action);
  const close = () => { box.close(); box.remove(); };
  const submit = async (e) => {
    e.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    error.textContent = '';
    const done = working(busy);
    try {
      const name = await create(input.value, picks);
      close();
      toast(message(name));
      show(name);
    } catch (err) {
      // It may have been closed meanwhile.
      if (box.isConnected) { error.textContent = errorText(err.message); input.focus(); } else toast(errorText(err.message), true);
    } finally {
      done();
      button.disabled = false;
    }
  };
  const box = el('dialog', { class: 'confirm', 'aria-labelledby': ids.title, oncancel: close },
    el('form', { onsubmit: submit }, el('p', { id: ids.title }, question), input, error, detail ? el('p', { class: 'muted' }, detail) : null, host,
      el('div', {}, el('button', { type: 'button', onclick: close }, 'Cancel'), button)));
  document.body.append(box);
  box.showModal();
  input.focus();
  input.select();
}

// Make what a tab shows a variable of its own, if it is a part of an array or table: a block of cells, a row, a column, a cell,
// or the rows behind a cell of a pivot table. The tab then shows that variable. Returns the items for the tab's menu.
function tabVariableItem(tab) {
  const path = tab.rootPath, step = path[path.length - 1];
  if (READONLY || tab.ref.scope || tab.pivot || !tab.desc || !step) return [];
  const all = { r0: 0, r1: Number.MAX_SAFE_INTEGER };
  const columnName = (col) => (typeof col === 'number' ? `col${col}` : col);
  const inside = path.slice(0, -1);
  let part, end;
  if (step.rows || step.d) {
    part = { path, part: 'cells', range: all };
    end = step.d ? 'rows' : step.cols?.length === 1 ? columnName(step.cols[0]) : 'part';
  } else if (step.row) {
    part = { path: inside, part: 'cells', range: { r0: step.row - 1, r1: step.row } };
    end = 'row';
  } else if (step.col) {
    // Columns of a matrix are counted from 1 in a path, and from 0 in a range.
    part = { path: inside, part: 'cells', range: { ...all, cols: [typeof step.col === 'number' ? step.col - 1 : step.col] } };
    end = columnName(step.col);
  } else if (step.a || step.t) {
    part = { path, part: 'cell' };
    end = 'cell';
  } else return [];
  const show = (name) => { if (tabs.has(tab.key)) retargetTab(tab, name); else showVariable(name); };
  return [{ label: 'New variable from this tab…', action: () => extractVariable({ ...tab.ref, ...part, version: tab.desc.version }, tab.rootTitle, partName(tab.ref, end), show) }];
}

// Put a tab of the variable `name`, which holds what `old` shows, in its place.
function retargetTab(old, name) {
  const ref = { name, scope: '' }, key = tabKey(ref, []);
  focusPane(old.pane);
  const tab = new Tab(key, ref, [], name);
  tabs.set(key, tab);
  moveTab(tab, old.button);
  // It has the same columns, unless a single one became a vector.
  if (old.desc.kind === 'table' && old.desc.ncols > 1) Object.assign(tab, { view: old.view, gridState: old.gridState, formats: old.formats });
  activateTab(key);
  closeTab(old.key);
  showVariable(name, false);
  tab.tabEl.focus({ preventScroll: true });
}

// A name for a variable made from a part of `ref`.
function partName(ref, end) { return `${ref.name}_${end}`.normalize('NFC').replace(/[^\p{L}\p{N}_]+/gu, '_').replace(/_+$/, ''); }

// Select a variable of the module in the list and go to it, if it is shown.
function showVariable(name, focus = true) {
  const node = shownScope ? null : varApi.getRowNode(name);
  if (!node?.displayed) return;
  varSelection.only(node);
  varApi.ensureIndexVisible(node.rowIndex);
  if (focus) varApi.setFocusedCell(node.rowIndex, 'name');
}

function setVariables(scope, title, list, refreshed) {
  scopes[scope] = { title, vars: new Map(list.map((v) => [v.name, v])), refreshed };
  if (scope === shownScope) showScope(scope);
  drawScopeSwitch();
  for (const tab of tabs.values()) {
    if (tab.ref.scope !== scope) continue;
    if (scopes[scope].vars.has(tab.ref.name)) tab.markStale();
    else tab.setGone(true);
  }
}

function showScope(scope) {
  // The other scope may have variables of the same names.
  if (scope !== shownScope) varSelection.clear();
  shownScope = scope;
  varApi.setGridOption('rowData', [...scopes[scope].vars.values()]);
  // Loading sets variables of the module; a debugger's locals can't be set.
  const load = document.getElementById('load');
  load.disabled = !!scope;
  load.title = scope ? `Go to ${scopes[''].title} to load variables` : 'Load the variables of a JLD2 file';
  updateCount();
  drawRefreshed();
  drawScopeSwitch();
}

function drawScopeSwitch() {
  const { title } = scopes[shownScope];
  const label = document.getElementById('module');
  label.textContent = `· ${title}`;
  label.title = title;
  const box = document.getElementById('scopes');
  box.hidden = !scopes.locals;
  const button = (scope, text) => el('button', {
    'aria-pressed': String(scope === shownScope),
    title: scope ? `Variables at ${scopes[scope].title}` : `Variables of ${scopes[scope].title}`,
    onclick: () => { followLocals = !!scope; showScope(scope); },
  }, text);
  replaceButtons(box, scopes.locals ? [button('', scopes[''].title), button('locals', 'Locals')] : []);
}

function startLocals(msg) {
  clearTimeout(localsTimer);
  setVariables('locals', msg.title, msg.vars, msg.refreshed);
  if (followLocals) showScope('locals');
}

// The program went on. It may stop again at once, as in a loop, so don't flicker.
function endLocals(delay = 600) {
  clearTimeout(localsTimer);
  localsTimer = setTimeout(() => {
    if (!scopes.locals) return;
    scopes.locals = null;
    showScope('');
    for (const tab of tabs.values()) if (tab.ref.scope === 'locals') tab.setGone(true);
  }, delay);
}

function applyUpdate(msg) {
  const scope = msg.scope || '';
  if (!scopes[scope]) return;
  const { vars } = scopes[scope];
  scopes[scope].refreshed = msg.refreshed;
  drawRefreshed();
  const add = [], update = [], remove = [];
  for (const v of [...msg.added, ...msg.changed]) {
    (vars.has(v.name) ? update : add).push(v);
    vars.set(v.name, v);
  }
  for (const name of msg.removed) {
    if (vars.has(name)) remove.push(vars.get(name));
    vars.delete(name);
  }
  if (scope === shownScope && (add.length || update.length || remove.length)) {
    varApi.applyTransaction({ add, update, remove });
    const flash = update.map((v) => varApi.getRowNode(v.name)).filter(Boolean);
    if (flash.length) varApi.flashCells({ rowNodes: flash, columns: ['preview', 'size', 'type'] });
    updateCount();
  }
  const changed = new Set([...msg.added, ...msg.changed].map((v) => v.name));
  const removed = new Set(msg.removed);
  for (const tab of tabs.values()) {
    if (tab.ref.scope !== scope) continue;
    if (removed.has(tab.ref.name)) tab.setGone(true);
    // After each command every open tab refreshes, because an in-place edit such as
    // `v[1] = 99` changes the contents without changing the variable. Not one that is slow to load, as
    // the REPL has to wait for that.
    else if (changed.has(tab.ref.name)) { tab.refreshing = false; tab.markStale(); }
    else if (msg.command) tab.afterCommand();
  }
}

function updateCount() {
  const shown = varApi.getDisplayedRowCount();
  const total = scopes[shownScope].vars.size;
  const selected = varSelection.rows().length;
  setText(document.getElementById('count'), (shown === total ? `${total} variable${total === 1 ? '' : 's'}` : `${shown} of ${total}`)
    + (selected > 1 ? `, ${selected} selected` : ''));
}

// ---------------------------------------------------------------------------
// Refreshing by hand, for what a background task changed inside a variable

let refreshDone = null;   // called when the refresh that the user asked for has ended

// Returns whether there was one.
function endRefresh() {
  const done = refreshDone;
  refreshDone = null;
  done?.();
  return !!done;
}

async function refresh() {
  // Before asking, as the update may come before the answer.
  refreshDone ??= working('Refreshing the variables…');
  try {
    const { busy } = await request('refresh', {});
    if (busy && endRefresh()) toast('Julia is running a command. The variables refresh when it finishes.');
  } catch (err) {
    endRefresh();
    toast(err.message === 'not connected' || err.message === 'disconnected' ? 'Not connected to Julia, so the variables can\'t be refreshed.' : errorText(err.message), true);
  }
}

// When all values of the variables listed were last read. The timed checks in between only see
// variables that were set to something else, so they don't count.
function drawRefreshed() {
  const { refreshed } = scopes[shownScope];
  let when = 'not yet';
  if (refreshed) {
    const at = new Date(refreshed);
    const today = at.toDateString() === new Date().toDateString();
    when = today ? at.toLocaleTimeString() : at.toLocaleString();
  }
  setText(document.getElementById('refreshtip'), `Refresh variables. Last refreshed: ${when}`);
}

// A tooltip that, unlike a `title`, also shows when the keyboard gets to `button`. As WCAG 1.4.13 asks,
// Escape hides it, and it stays while the mouse is on it.
function initTooltip(button, tip, draw) {
  let timer = null;
  const later = (f, ms) => { clearTimeout(timer); timer = setTimeout(f, ms); };
  const hide = () => { clearTimeout(timer); tip.hidden = true; };
  const show = () => {
    clearTimeout(timer);
    draw();
    tip.hidden = false;
    const b = button.getBoundingClientRect(), t = tip.getBoundingClientRect();
    tip.style.left = `${Math.max(8, Math.min(b.left, document.documentElement.clientWidth - t.width - 8))}px`;
    tip.style.top = `${b.bottom + t.height + 4 > innerHeight ? Math.max(0, b.top - t.height - 4) : b.bottom + 4}px`;
  };
  const leave = () => later(() => { if (!button.matches(':focus-visible')) hide(); }, 200);
  button.addEventListener('pointerenter', () => later(show, 300));
  button.addEventListener('pointerleave', leave);
  tip.addEventListener('pointerenter', () => clearTimeout(timer));
  tip.addEventListener('pointerleave', leave);
  button.addEventListener('focus', () => { if (button.matches(':focus-visible')) show(); });
  button.addEventListener('blur', hide);
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') hide(); }, true);
  window.addEventListener('resize', hide);
  window.addEventListener('scroll', hide, true);
}

document.getElementById('refresh').addEventListener('click', refresh);
initTooltip(document.getElementById('refresh'), document.getElementById('refreshtip'), drawRefreshed);

// The zoom of the Electron window, shown unless it is 100%. A browser has its own.
(function initZoom() {
  const zoom = window.electronZoom;   // from electron-preload.js
  if (!zoom) return;
  const button = document.getElementById('zoom');
  let shown = 100;
  zoom.onChange((percent) => {
    if (percent === shown) return;
    shown = percent;
    if (percent === 100 && document.activeElement === button) document.getElementById('refresh').focus();
    button.hidden = percent === 100;
    button.textContent = `${percent}%`;
    button.setAttribute('aria-label', `${percent}%, reset zoom`);
    announce(`Zoom ${percent}%`);
  });
  button.addEventListener('mousedown', (e) => e.preventDefault());   // leaves the focus where it was
  button.addEventListener('click', () => zoom.reset());
})();

// ---------------------------------------------------------------------------
// Tabs

const tabs = new Map();
const PAGE_ID = Math.random().toString(36).slice(2);   // tells the tabs of this window from another's

// The tabs are in one pane, or in two beside or above each other. Each has its own tab bar and
// shows one of its tabs. New tabs open in the focused one, whose tab the keyboard acts on.
class Pane {
  constructor() {
    this.active = null;   // the tab shown
    this.bar = el('nav', { class: 'tabs', role: 'tablist', 'aria-label': 'Open variables' });
    this.bar.addEventListener('keydown', (e) => this.keydown(e));
    this.bodies = el('div', { class: 'tabbodies' });
    this.el = el('div', { class: 'pane' }, this.bar, this.bodies);
    for (const type of ['pointerdown', 'focusin']) this.el.addEventListener(type, () => focusPane(this), true);
  }

  count() { return this.bar.children.length; }

  // The arrow keys, Home and End go from tab to tab, and Delete closes one.
  keydown(e) {
    if (e.ctrlKey || e.metaKey || e.altKey || e.shiftKey || !this.active) return;
    const { button } = this.active, { children } = this.bar;
    const i = [...children].indexOf(button), n = children.length;
    const to = { ArrowLeft: (i - 1 + n) % n, ArrowRight: (i + 1) % n, Home: 0, End: n - 1 }[e.key];
    if (to !== undefined) {
      e.preventDefault();
      const tab = [...tabs.values()].find((t) => t.button === children[to]);
      activateTab(tab.key);
      tab.tabEl.focus();
    } else if (e.key === 'Delete') {
      e.preventDefault();
      closeTab(this.active.key);
    }
  }

  show(tab) {
    if (this.active && this.active !== tab) this.active.setActive(false);
    this.active = tab;
    if (!tab) return;
    tab.setActive(true);
    tab.button.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }
}

const detail = document.getElementById('detail');
const empty = document.getElementById('empty');   // out of the page for a moment when its pane goes
const divider = el('div', { id: 'divider', role: 'separator', tabindex: '0', 'aria-label': 'Resize panes', 'aria-valuemin': '10', 'aria-valuemax': '90', 'aria-valuenow': '50', title: 'Drag to resize, double-click for equal sizes, right-click for a menu' });
const panes = [new Pane()];
let focusedPane = panes[0];
let splitRatio = 0.5;   // the share of the first pane
detail.append(panes[0].el);
focusPane(panes[0]);
updateEmpty();

function activeTab() { return focusedPane.active; }

function focusPane(pane) {
  if (!panes.includes(pane)) return;
  focusedPane = pane;
  for (const p of panes) p.el.classList.toggle('focused', p === pane);
}

function updateEmpty() {
  empty.style.display = tabs.size ? 'none' : '';
  panes[0].bodies.append(empty);
}

function setSplitRatio(ratio) {
  splitRatio = Math.max(0.1, Math.min(0.9, ratio));
  divider.setAttribute('aria-valuenow', String(Math.round(100 * splitRatio)));
  detail.style.setProperty('--split', String(splitRatio));
}

// Whether there is one pane, with a tab to leave behind.
function canSplit() { return panes.length === 1 && panes[0].count() > 1; }

// Move `tab` to a new pane, on the right or, if `down`, below.
function splitWith(tab, down) {
  if (!canSplit()) return;
  const pane = new Pane();
  panes.push(pane);
  detail.classList.add('split');
  detail.classList.toggle('down', down);
  divider.setAttribute('aria-orientation', down ? 'horizontal' : 'vertical');
  setSplitRatio(0.5);
  detail.append(divider, pane.el);
  moveToPane(tab, pane);
}

// Move `tab` to the other pane, before the tab button `next`, or last without one.
function moveToPane(tab, pane, next = null) {
  const from = tab.pane;
  if (from === pane) return;
  tab.setTemporary(false);   // the other pane may have one already
  const neighbour = tab.neighbour();
  // Elements lose their scroll position when they move in the document.
  const scrolled = [...tab.body.querySelectorAll('*')].filter((n) => n.scrollTop || n.scrollLeft).map((n) => [n, n.scrollTop, n.scrollLeft]);
  if (from.active === tab) from.show(null);
  pane.bar.insertBefore(tab.button, next);
  pane.bodies.append(tab.body);
  tab.pane = pane;
  if (!from.active) from.show(neighbour);
  if (!from.count()) removePane(from);
  activateTab(tab.key);
  for (const [n, top, left] of scrolled) { n.scrollTop = top; n.scrollLeft = left; }
}

function removePane(pane) {
  if (panes.length === 1) return;
  panes.splice(panes.indexOf(pane), 1);
  pane.el.remove();
  divider.remove();
  detail.classList.remove('split', 'down');
  updateEmpty();
  focusPane(panes[0]);
}

function tabKey(ref, path) { return ref.scope + '\u0000' + ref.name + '\u0000' + JSON.stringify(path); }

// A `temporary` tab takes the place of the pane's last one, unless that was kept. Opening its value
// in the usual way keeps it.
function openTab(ref, path, title, temporary = false) {
  const key = tabKey(ref, path);
  let tab = tabs.get(key), replaced = null;
  if (!tab) {
    if (temporary) replaced = [...tabs.values()].find((t) => t.temporary && t.pane === focusedPane);
    tab = new Tab(key, ref, path, title);
    tabs.set(key, tab);
    tab.setTemporary(temporary);
    if (replaced) moveTab(tab, replaced.button);
  } else if (!temporary) tab.setTemporary(false);
  activateTab(key);
  if (replaced) closeTab(replaced.key);   // after the new one opened, as a pane without tabs goes away
  announce(`Opened ${title}`);
}

function activateTab(key) {
  const tab = tabs.get(key);
  if (!tab) return;
  // The tab shown before is about to be hidden, and would take the focus with it.
  const { active } = tab.pane;
  const hidden = active && active !== tab && active.body.contains(document.activeElement);
  tab.pane.show(tab);
  focusPane(tab.pane);
  updateEmpty();
  if (hidden) tab.tabEl.focus({ preventScroll: true });
}

function closeTab(key) {
  const tab = tabs.get(key);
  if (!tab) return;
  const { pane } = tab;
  const neighbour = tab.neighbour();
  const focused = tab.button.contains(document.activeElement) || tab.body.contains(document.activeElement);
  if (pane.active === tab) pane.show(null);
  tab.destroy();
  tabs.delete(key);
  if (!pane.active) pane.show(neighbour);
  if (!pane.count()) removePane(pane);
  updateEmpty();
  if (focused) focusTabs();
}

// Move the focus to the tab shown, or without one to the list of variables.
function focusTabs() {
  if (activeTab()) activeTab().tabEl.focus({ preventScroll: true });
  else document.getElementById('filter').focus();
}

// Close `closing`, tabs of one pane. If the one shown is among them, `keep` is shown instead.
function closeTabs(closing, keep = null) {
  if (keep && closing.includes(keep.pane.active)) activateTab(keep.key);
  // The one shown goes last, so that no tab about to close is shown, and loaded, in between.
  for (const tab of closing) if (tab !== tab.pane.active) closeTab(tab.key);
  for (const tab of closing) closeTab(tab.key);
}

// Rearranging tabs: drag one along the bar, or press Ctrl+Shift+PageUp or PageDown. Dragging it to
// the right or bottom edge splits the view, and to the other pane moves it there.

// Put `tab` before the tab button `next` of its bar, or last without one.
function moveTab(tab, next) {
  if (next === tab.button || tab.button.nextElementSibling === next) return;
  tab.pane.bar.insertBefore(tab.button, next);
}

function showTabMenu(tab, ev) {
  const other = panes.find((p) => p !== tab.pane);
  // The tabs of this pane, in the order of its bar.
  const byButton = new Map([...tabs.values()].map((t) => [t.button, t]));
  const all = [...tab.pane.bar.children].map((b) => byButton.get(b));
  const left = all.slice(0, all.indexOf(tab)), right = all.slice(all.indexOf(tab) + 1);
  const move = (next) => () => { moveTab(tab, next); tab.button.scrollIntoView({ block: 'nearest', inline: 'nearest' }); };
  showMenu(ev, [
    ...(tab.temporary ? [{ label: 'Keep open', action: () => tab.setTemporary(false) }] : []),
    ...tabVariableItem(tab),
    ...(left.length ? [{ label: 'Move left', hint: 'Ctrl+Shift+PgUp', action: move(tab.button.previousElementSibling) }] : []),
    ...(right.length ? [{ label: 'Move right', hint: 'Ctrl+Shift+PgDn', action: move(tab.button.nextElementSibling?.nextElementSibling ?? null) }] : []),
    ...(canSplit() ? [
      { label: 'Split right', action: () => splitWith(tab, false) },
      { label: 'Split down', action: () => splitWith(tab, true) },
    ] : []),
    ...(other ? [{ label: 'Move to other pane', action: () => moveToPane(tab, other) }] : []),
    { label: 'Close', hint: 'Ctrl+W', action: () => closeTab(tab.key) },
    ...(all.length > 1 ? [{ label: 'Close others', action: () => closeTabs([...left, ...right], tab) }] : []),
    ...(right.length ? [{ label: 'Close to the right', action: () => closeTabs(right, tab) }] : []),
    ...(left.length ? [{ label: 'Close to the left', action: () => closeTabs(left, tab) }] : []),
    ...(all.length > 1 ? [{ label: 'Close all', action: () => closeTabs(all) }] : []),
  ]);
}

const dropZone = el('div', { id: 'dropzone', hidden: '' });
detail.append(dropZone);

// Where `tab` goes if it is dropped at a point, and the box to highlight: a new pane if it is in
// the last third of the only one, or the other pane. `null` if it stays in its pane.
function dropTarget(tab, x, y) {
  const inside = (r) => x >= r.left && x < r.right && y >= r.top && y < r.bottom;
  const other = panes.find((p) => p !== tab.pane);
  if (other) {
    const box = other.el.getBoundingClientRect();
    if (!inside(box)) return null;
    return { box, drop: () => {
      const bar = other.bar.getBoundingClientRect();
      const next = inside(bar) ? [...other.bar.children].find((b) => { const r = b.getBoundingClientRect(); return x < r.left + r.width / 2; }) : null;
      moveToPane(tab, other, next || null);
    } };
  }
  const r = tab.pane.bodies.getBoundingClientRect();
  if (!canSplit() || !inside(r)) return null;
  const right = (x - r.left) / r.width, down = (y - r.top) / r.height;
  if (Math.max(right, down) < 2 / 3) return null;
  const below = down > right;
  const box = below ? new DOMRect(r.left, r.top + r.height / 2, r.width, r.height / 2) : new DOMRect(r.left + r.width / 2, r.top, r.width / 2, r.height);
  return { box, drop: () => splitWith(tab, below) };
}

function showDropZone(target) {
  dropZone.hidden = !target;
  if (!target) return;
  const { box } = target, base = detail.getBoundingClientRect();
  Object.assign(dropZone.style, { left: `${box.left - base.left}px`, top: `${box.top - base.top}px`, width: `${box.width}px`, height: `${box.height}px` });
}

function startTabDrag(tab, down) {
  if (down.button !== 0 || down.target.classList.contains('close')) return;
  const { bar } = tab.pane;
  let x = down.clientX, y = down.clientY, timer = null, target = null;
  // Move the tab past each neighbour whose middle the pointer has crossed.
  const place = () => {
    const middle = (b) => { const r = b.getBoundingClientRect(); return r.left + r.width / 2; };
    let next = tab.button.nextElementSibling, prev = tab.button.previousElementSibling;
    if (next && x > middle(next)) {
      while (next && x > middle(next)) next = next.nextElementSibling;
      moveTab(tab, next);
    } else if (prev && x < middle(prev)) {
      while (prev.previousElementSibling && x < middle(prev.previousElementSibling)) prev = prev.previousElementSibling;
      moveTab(tab, prev);
    }
  };
  const move = (e) => {
    if (!(e.buttons & 1) || !tabs.has(tab.key)) { stop(); return; }   // released outside the window, or closed
    x = e.clientX;
    y = e.clientY;
    if (!timer) {
      if (Math.hypot(x - down.clientX, y - down.clientY) < 5) return;   // a click
      activateTab(tab.key);
      tab.button.classList.add('dragging');
      // Scroll the bar while the pointer is at one of its ends.
      timer = setInterval(() => {
        if (target) return;
        const box = bar.getBoundingClientRect(), was = bar.scrollLeft;
        bar.scrollLeft += x < box.left + 20 ? -15 : x > box.right - 20 ? 15 : 0;
        if (bar.scrollLeft !== was) place();
      }, 30);
    }
    target = dropTarget(tab, x, y);
    showDropZone(target);
    if (!target) place();
  };
  const drop = () => {
    const to = target;
    stop();
    if (to && tabs.has(tab.key)) to.drop();
  };
  const cancel = (e) => { if (e.key === 'Escape') { e.stopPropagation(); stop(); } };
  const stop = () => {
    clearInterval(timer);
    target = null;
    showDropZone(null);
    tab.button.classList.remove('dragging');
    window.removeEventListener('pointermove', move);
    window.removeEventListener('pointerup', drop);
    window.removeEventListener('pointercancel', stop);
    window.removeEventListener('keydown', cancel, true);
  };
  window.addEventListener('pointermove', move);
  window.addEventListener('pointerup', drop);
  window.addEventListener('pointercancel', stop);
  window.addEventListener('keydown', cancel, true);   // before whatever has the focus
}

document.addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && e.shiftKey && !e.altKey && (e.key === 'PageUp' || e.key === 'PageDown') && activeTab()) {
    e.preventDefault();
    e.stopPropagation();
    const tab = activeTab(), { previousElementSibling: prev, nextElementSibling: next } = tab.button;
    if (e.key === 'PageUp' && prev) moveTab(tab, prev);
    if (e.key === 'PageDown' && next) moveTab(tab, next.nextElementSibling);
    tab.button.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }
}, true);   // before a grid scrolls by a page

document.addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'w' && activeTab()) {
    e.preventDefault();
    closeTab(activeTab().key);
  }
  if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'g' && activeTab() && !activeTab().goBtn.hidden) {
    e.preventDefault();   // a browser finds the next match with it
    activeTab().askGoTo();
  }
  if (e.key === 'Escape') hideChartTip();
  if (e.target === document.body) activeTab()?.selection?.keydown(e);
});
document.addEventListener('paste', (e) => { if (e.target === document.body) activeTab()?.selection?.pasted(e); });

function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') node.className = v;
    else if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else node.setAttribute(k, v);
  }
  for (const c of children) if (c != null) node.append(c);
  return node;
}

// Docstrings come as HTML that Julia made of their Markdown, but a package can also write its own.
// So only these elements are kept, without their attributes, and of others the text inside. The parts of
// Julia code that have a color are those that src/docs.jl marks.
const DOC_TAGS = new Set(['P', 'PRE', 'CODE', 'UL', 'OL', 'LI', 'EM', 'STRONG', 'BLOCKQUOTE', 'HR', 'BR', 'TABLE', 'THEAD', 'TBODY', 'TR', 'TH', 'TD', 'DIV', 'SUP', 'SUB']);

function docNodes(parent) {
  return [...parent.childNodes].flatMap((n) => {
    if (n.nodeType === Node.TEXT_NODE) return [n.data];
    if (n.nodeType !== Node.ELEMENT_NODE || n.matches('script, style, template')) return [];
    const tag = n.tagName, inside = docNodes(n);
    // Below the headings of the panel.
    if (/^H[1-6]$/.test(tag)) return [el(`h${Math.min(6, Number(tag[1]) + 3)}`, {}, ...inside)];
    // Links to other docstrings (`@ref`) lead nowhere here.
    if (tag === 'A' && /^https?:/i.test(n.getAttribute('href') || '')) return [el('a', { href: n.getAttribute('href'), target: '_blank', rel: 'noopener noreferrer' }, ...inside)];
    if (tag === 'IMG') return [n.getAttribute('alt') || ''];
    if (tag === 'SPAN' && /^code-[a-z]+$/.test(n.className) && n.closest('pre')) return [el('span', { class: n.className }, ...inside)];
    if (!DOC_TAGS.has(tag)) return inside;
    const kind = ['admonition', 'admonition-title'].find((c) => n.classList.contains(c));
    return [el(tag.toLowerCase(), kind ? { class: kind } : {}, ...inside)];
  });
}

// What the 16 colors of a terminal look like as a background, and on one. Other text has those of style.css,
// which can be read on the page in either theme.
const TERMINAL_COLORS = {
  black: '#1c1a23', red: '#a51c2c', green: '#25a268', yellow: '#e5a509', blue: '#195eb3', magenta: '#803d9b', cyan: '#0097a7', white: '#dddcd9',
  bright_black: '#76757a', bright_red: '#ed333b', bright_green: '#33d079', bright_yellow: '#f6d22c', bright_blue: '#3583e4', bright_magenta: '#bf60ca', bright_cyan: '#26c6da', bright_white: '#f6f5f4',
};

// `name` is that of such a color, or `foreground`, `background` or `#rrggbb`.
function cssColor(name, solid = false) {
  if (name.startsWith('#')) return name;
  if (name === 'foreground') return 'var(--fg)';
  if (name === 'background') return 'var(--bg)';
  return solid ? TERMINAL_COLORS[name] : `var(--ansi-${name.replace('_', '-')})`;
}

// Black or white, whichever is easier to read on `background`.
function inkOn(background) {
  if (background === 'var(--fg)') return 'var(--bg)';
  if (background === 'var(--bg)') return 'var(--fg)';
  const [r, g, b] = [1, 3, 5].map((i) => {
    const c = parseInt(background.slice(i, i + 2), 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.179 ? '#000000' : '#ffffff';
}

const LINE_STYLES = { straight: 'solid', double: 'double', curly: 'wavy', dotted: 'dotted', dashed: 'dashed' };

// The text with its styles, which are in order and don't overlap (see src/styles.jl).
function styledNodes(text, styles) {
  const nodes = [];
  let at = 0;
  for (const s of styles) {
    if (s.from >= text.length) break;   // the text was too long to send
    nodes.push(text.slice(at, s.from), styledNode(text.slice(s.from, s.to), s));
    at = s.to;
  }
  nodes.push(text.slice(at));
  return nodes;
}

function styledNode(text, s) {
  const link = /^https?:/i.test(s.link || '');
  const node = link ? el('a', { href: s.link, target: '_blank', rel: 'noopener noreferrer' }) : el('span');
  // Within the other, as each line can have its own color and style.
  node.append(s.strikethrough ? el('s', {}, text) : text);
  const [color, background] = s.inverse ? [s.background, s.color || 'foreground'] : [s.color, s.background];
  const { style } = node;
  if (background) {
    style.backgroundColor = cssColor(background, true);
    style.color = color ? cssColor(color, true) : inkOn(cssColor(background, true));
  } else if (color) style.color = cssColor(color);
  if (s.weight) style.fontWeight = s.weight;
  if (s.weight < 400) style.opacity = '0.8';   // few fonts have a lighter version, and terminals dim it
  if (s.slant) style.fontStyle = s.slant;
  if (s.size) style.fontSize = `${s.size}em`;
  if (s.font) style.fontFamily = `${JSON.stringify(s.font)}, var(--mono)`;
  if (s.underline) {
    style.textDecorationLine = 'underline';
    style.textDecorationStyle = LINE_STYLES[s.underline.kind] || 'solid';
    if (s.underline.color) style.textDecorationColor = cssColor(s.underline.color);
  }
  return node;
}

class Tab {
  // `source`, the path and title of a table, makes this the tab of its pivot table.
  constructor(key, ref, path, title, source = null) {
    this.key = key;
    this.editId = `${PAGE_ID} ${key}`;
    this.pane = focusedPane;
    this.ref = ref;
    this.pivot = source && new PivotPane(this, source);
    this.path = source ? this.pivot.path() : path;
    this.arrayPath = path;
    this.asTable = false;        // whether the other view is shown: a table of an array's keys or stored values, or a picture
    this.pickedView = false;     // whether the user chose between the two
    this.otherView = {};         // the state of the view not shown, array or table
    this.rootPath = path;
    this.rootTitle = title;
    this.section = null;         // the name of the section shown, such as the coefficients of a model
    this.pickedSection = false;  // whether the user chose what to show
    this.sectionInfo = null;     // the last description, which has the names of the sections
    this.failedSection = null;   // the first section if it couldn't be shown, and why: { name, note }
    this.sectionViews = new Map();   // the state of the sections not shown, by name
    this.colKeys = {};           // the keys of the columns on this page, by column
    this.title = title;
    this.active = false;
    this.temporary = false;      // whether the next variable that is clicked takes its place
    this.closed = false;
    this.stale = false;
    this.loading = false;
    this.cost = 0;               // the longest that a request took since the tab was last loaded, in seconds
    this.wasSlow = false;        // whether one was slow the time before
    this.outdated = false;       // whether it wasn't loaded after a command, as that is slow
    this.refreshing = false;     // whether the next update is for a refresh that was asked for
    this.relabel = false;        // whether the contents have to be drawn again as the variable was renamed
    this.desc = null;
    this.editing = false;        // whether an editor is shown, so that nothing may be drawn over it
    this.editor = null;          // the open editor of a text, also while another section or view is shown
    this.gridApi = null;
    this.colStart = 0;
    this.slice = null;           // what an array with over 2 dimensions shows: { pos, r, c }
    this.formats = new Map();    // number formats the user picked, by column
    this.heat = null;            // what the colors of the heatmap compare: 'all', 'row', 'col' or 'array', or `null` for no heatmap
    this.renamed = null;         // the last column renamed since the grid was drawn: { old, now }
    this.gridLayout = null;      // the order and widths of the columns, and the scroll position, for the grid drawn after that
    this.summary = null;         // the column summarized beside the grid: { col, name }
    this.pages = new Map();      // first entry shown of a tree's lists, by path
    this.openEntries = new Map();   // what is in those, while the tree is drawn again, by path
    this.expanded = new Set();   // tree entries the user opened, kept across refreshes

    // `button` is what moves along the bar: the tab itself, and the button that closes it. A list of
    // tabs may hold nothing else, so screen readers don't see that button: they have the Delete key
    // and the menu.
    const bodyId = newId(), tabId = newId();
    this.tabEl = el('button', { id: tabId, role: 'tab', title, tabindex: '-1', 'aria-controls': bodyId, 'aria-keyshortcuts': 'Delete' },
      el('span', { class: 'label' }, title),
      ref.scope ? el('span', { class: 'tag' }, 'local') : null);
    this.button = el('div', { class: 'tab', role: 'presentation' }, this.tabEl,
      el('button', { class: 'close', title: 'Close (Ctrl+W)', tabindex: '-1', 'aria-hidden': 'true' }, '×'));
    this.button.addEventListener('click', (e) => {
      if (e.target.classList.contains('close')) closeTab(this.key);
      else activateTab(this.key);
    });
    this.button.addEventListener('dblclick', (e) => { if (!e.target.classList.contains('close')) this.setTemporary(false); });
    this.button.addEventListener('pointerdown', (e) => startTabDrag(this, e));
    this.button.addEventListener('contextmenu', (e) => showTabMenu(this, e));
    this.button.addEventListener('auxclick', (e) => { if (e.button === 1) closeTab(this.key); });
    this.pane.bar.append(this.button);

    this.nameEl = el('span', { class: 'name' }, title);
    this.typeEl = el('span', { class: 'type' });
    this.sizeEl = el('span', { class: 'muted' });
    this.banner = el('div', { class: 'banner', hidden: '' });
    this.outdatedBar = el('div', { class: 'outdated', hidden: '' },
      el('button', { onclick: () => this.refresh() }, 'Refresh'),
      el('span', { class: 'muted' }, "This may be out of date. It's slow to load, which the REPL has to wait for, so it isn't loaded again after each command."));
    this.content = el('div', { class: 'content' });
    this.viewEl = el('span', { class: 'muted', role: 'status' });
    this.exportBtn = el('button', { title: 'Save to a file', onclick: () => exportValue(this.target()) }, 'Export…');
    this.summaryBtn = el('button', { title: 'Statistics and plots of a column', 'aria-expanded': 'false', hidden: '', onclick: () => this.toggleSummary() }, 'Summary');
    this.heatBtn = el('button', { title: 'Color the numbers by their value', 'aria-haspopup': 'menu', 'aria-pressed': 'false', hidden: '', onclick: (e) => this.heatMenu(e) }, 'Heatmap');
    this.goBtn = el('button', { title: 'Go to a row and column (Ctrl+G)', 'aria-haspopup': 'dialog', 'aria-keyshortcuts': 'Control+G', hidden: '', onclick: () => this.askGoTo() }, 'Go to…');
    this.pivotBtn = el('button', { title: 'Summarize this table in a pivot table', hidden: '', onclick: () => openPivot(this.ref, this.path, this.title) }, 'Pivot');
    this.editBtn = el('button', { title: 'Change the value', hidden: '', onclick: () => this.startEdit() }, 'Edit');
    this.sizeBtn = el('button', { title: 'Show the picture at its own size, instead of fitting it to the tab', hidden: '', onclick: () => this.toggleSize() }, 'Actual size');
    this.viewBtns = [['Array', false], ['Table', true]]
      .map(([label, on]) => el('button', { onclick: () => { this.pickedView = true; this.showAsTable(on); } }, label));
    this.viewSwitch = el('span', { class: 'switch', role: 'group', 'aria-label': 'Show as', hidden: '' }, ...this.viewBtns);
    this.sectionSwitch = el('span', { class: 'switch', role: 'group', 'aria-label': 'Section', hidden: '' });
    const copyBtn = el('button', { title: 'Copy all of it to the clipboard', onclick: () => copyValue(this.target()) }, 'Copy');
    // Not for a pivot table, which has a pane there already.
    this.docsBtn = source ? null : el('button', { title: 'Show the docstrings of the variable and its type', 'aria-expanded': 'false', onclick: () => this.toggleDocs() }, 'Docs');
    this.docs = null;            // the pane with the docstrings, if it is open
    const juliaBtn = el('button', { title: 'Copy Julia code that rebuilds it, to paste into the REPL', onclick: () => copyValue(this.target(), 'julia') }, 'Copy as Julia');
    this.body = el('div', { class: 'tabbody', id: bodyId, role: 'tabpanel', 'aria-labelledby': tabId },
      el('div', { class: 'info' }, this.nameEl, this.typeEl, this.sizeEl, this.viewEl,
        el('span', { class: 'actions' }, this.sectionSwitch, this.viewSwitch, this.sizeBtn, this.goBtn, this.summaryBtn, this.heatBtn, this.pivotBtn, this.editBtn, copyBtn, juliaBtn, this.exportBtn, this.docsBtn)),
      this.banner, this.outdatedBar, this.row = el('div', { class: 'tabrow' }, this.content, source ? this.pivot.el : null));
    this.pane.bodies.append(this.body);
    this.drawTitle();
    this.load();
  }

  // The path of the matrix in the grid: for an array with over 2 dimensions, a slice.
  gridPath() {
    if (!this.slice) return this.path;
    const { pos, r, c } = this.slice;
    return [...this.path, { s: [...pos], r: r + 1, c: c + 1 }];
  }

  // Show an array with names or keys as a grid, or as a table with a row for each element;
  // a sparse one as a grid, or as a table with a row for each value it stores.
  // Each keeps its own place: the slice of one, the sorting and filters of the other.
  showAsTable(on) {
    if (on === this.asTable) return;
    const { slice, view, gridState, colStart, heat } = this;
    const other = this.otherView;
    this.otherView = { slice, view, gridState, colStart, heat };
    this.asTable = on;
    this.path = on ? [...this.arrayPath, { v: 'table' }] : this.arrayPath;
    this.slice = other.slice || null;
    this.view = other.view || null;
    this.gridState = other.gridState;
    this.colStart = other.colStart || 0;
    this.heat = other.heat || null;
    this.viewEl.textContent = '';
    this.closeSummary();
    if (this.editor) { this.desc = null; this.clear(); }
    this.switchEditor();
    this.load();
  }

  // Show a section of the value, or with `null` the value itself. Each keeps its own state.
  showSection(name) {
    if (name === this.section) return;
    const { asTable, pickedView, otherView, slice, view, gridState, colStart, formats, heat } = this;
    this.sectionViews.set(this.section, { asTable, pickedView, otherView, slice, view, gridState, colStart, formats, heat });
    this.closeSummary();
    Object.assign(this, { asTable: false, pickedView: false, otherView: {}, slice: null, view: null, gridState: undefined, colStart: 0, formats: new Map(), heat: null },
      this.sectionViews.get(name));
    this.section = name;
    if (this.sectionInfo) this.drawSections(this.sectionInfo);
    this.arrayPath = name === null ? this.rootPath : [...this.rootPath, { section: name }];
    this.path = this.asTable ? [...this.arrayPath, { v: 'table' }] : this.arrayPath;
    this.title = name === null ? this.rootTitle : `${this.rootTitle} ${name}`;
    this.viewEl.textContent = '';
    this.desc = null;
    this.clear();
    this.switchEditor();
    this.load();
  }

  // After another section or view was picked, whose path is now that of the tab: show the open editor
  // again if it belongs here. Elsewhere it is kept as it is, with what was typed.
  switchEditor() {
    this.editing = !!this.editor && JSON.stringify(this.path) === JSON.stringify(this.editor.path);
    if (!this.editing) return;
    this.desc = this.editor.desc;
    this.drawInfo(this.desc);
    this.showEditor();
  }

  showEditor() {
    const { nodes, faces } = this.editor;
    this.editBtn.hidden = true;
    this.content.append(...nodes);
    if (faces) faces.start();
  }

  // Say where the edit is that isn't saved yet, if that is another section or view than the one shown.
  editNote(d) {
    if (!this.editor || this.editing || !this.editor.changed()) return '';
    const { section } = this.editor;
    const where = section === this.section ? d.plainview : section ?? d.sectionplain;
    return where ? `your edit in ${where} isn't saved yet` : '';
  }

  drawSections(d) {
    this.sectionInfo = d;
    this.sectionSwitch.hidden = !d.sections;
    if (!d.sections) return;
    replaceButtons(this.sectionSwitch, (d.plainfirst ? [null, ...d.sections] : [...d.sections, null]).map((name) => el('button', {
      'aria-pressed': String(name === this.section),
      title: name === null ? 'Show the value itself' : '',
      onclick: () => { this.pickedSection = true; this.showSection(name); },
    }, name ?? d.sectionplain)));
  }

  // What Copy and Export act on: a table as it is sorted and filtered in this tab, or
  // the slice shown of an array with over 2 dimensions.
  target() {
    const kind = this.desc ? this.desc.kind : null;
    let title = this.title;
    if (this.slice) {
      const { pos, r, c } = this.slice;
      title += `[${pos.map((p, k) => (k === r || k === c ? ':' : p + this.desc.firsts[k] - 1)).join(', ')}]`;
      if (r > c) title = `permutedims(${title})`;
    }
    return { ref: this.ref, path: this.gridPath(), title, view: kind === 'table' ? this.view : null };
  }

  // The tab beside this one, to show when it goes.
  neighbour() {
    const button = this.button.nextElementSibling || this.button.previousElementSibling;
    return [...tabs.values()].find((t) => t.button === button) || null;
  }

  setActive(on) {
    this.active = on;
    this.button.classList.toggle('active', on);
    this.tabEl.setAttribute('aria-selected', String(on));
    this.tabEl.tabIndex = on ? 0 : -1;
    this.body.classList.toggle('active', on);
    if (on && this.stale) this.load();
  }

  // As `request`, for what loading the tab takes.
  ask(type, body) { return request(type, body, (seconds) => { this.cost = Math.max(this.cost, seconds); }); }

  // As for the previews in the list, a single time that isn't very long may be a coincidence.
  isSlow() { return this.cost > VERY_SLOW || (this.cost > SLOW && this.wasSlow); }

  // A command ended, which may have changed the value. One that isn't shown loads when it is, and one that
  // couldn't load because of the command does so now.
  afterCommand() {
    const { refreshing } = this;
    this.refreshing = false;
    if (this.isSlow() && this.active && !this.stale && !this.loading && !refreshing) this.setOutdated(true);
    else this.markStale();
  }

  setOutdated(on) {
    if (on === this.outdated) return;
    this.outdated = on;
    const focused = this.outdatedBar.contains(document.activeElement);
    this.outdatedBar.hidden = !on;
    if (focused) this.tabEl.focus();   // the button is gone
    this.describeTab();
  }

  async refresh() {
    const done = working(`Loading ${this.title}…`);
    try { await this.load(); } finally { done(); }
  }

  // `edited` says that a value was edited, maybe inside an open entry of a tree, which the description
  // of the tree doesn't show.
  markStale(edited = false) {
    this.stale = true;
    if (edited) this.redrawTree = true;
    if (this.active) this.load();
  }

  setGone(gone) {
    this.gone = gone;
    this.button.classList.toggle('gone', gone);
    this.banner.hidden = !gone;
    this.describeTab();
  }

  setTemporary(on) {
    if (on === this.temporary) return;
    this.temporary = on;
    this.button.classList.toggle('temporary', on);
    this.drawTitle();
    this.describeTab();
  }

  // Show the title, in the bar of tabs and above the contents.
  drawTitle() {
    this.tabEl.title = this.temporary ? `${this.rootTitle} (temporary, double-click to keep it open)` : this.rootTitle;
    this.tabEl.querySelector('.label').textContent = this.rootTitle;
    this.nameEl.textContent = this.rootTitle;
    this.banner.textContent = `${this.rootTitle} ${this.ref.scope ? 'is out of scope' : 'no longer exists'}. Showing its last contents.`;
  }

  // The variable is called `now` from here on, and this tab is found under `key`.
  variableRenamed(key, now) {
    const { name } = this.ref;
    // Titles are code that starts with the name, or with `permutedims(` of a slice.
    const rename = (title) => {
      const at = title.match(/^(permutedims\()*/)[0].length;
      return title.startsWith(name, at) ? title.slice(0, at) + now + title.slice(at + name.length) : title;
    };
    this.key = key;
    this.ref = { ...this.ref, name: now };
    this.rootTitle = rename(this.rootTitle);
    this.title = rename(this.title);
    if (this.pivot) this.pivot.source = { ...this.pivot.source, title: rename(this.pivot.source.title) };
    this.drawTitle();
    this.describeTab();
    if (this.gridApi && !this.gridApi.isDestroyed()) this.gridApi.setGridAriaProperty('label', this.title);
    // The entries of a tree, and the labels of a text or picture, have the old name.
    this.relabel = this.redrawTree = true;
  }

  // Say what the look of the tab shows.
  describeTab() {
    const text = [this.temporary && 'Temporary tab.', this.outdated && 'May be out of date.', this.gone && this.banner.textContent].filter(Boolean).join(' ');
    if (text) this.tabEl.setAttribute('aria-description', text);
    else this.tabEl.removeAttribute('aria-description');
  }

  async load() {
    if (this.closed) return;
    if (this.loading) { this.reloadAfter = true; return; }
    this.loading = true;
    this.stale = false;
    this.setOutdated(false);
    const { cost, wasSlow } = this;
    this.wasSlow = cost > SLOW;
    this.cost = 0;
    const { asTable, section, redrawTree, ref } = this;
    this.redrawTree = false;
    try {
      if (this.pivot) await this.pivot.loadFields();
      const d = await this.ask('describe', { ...this.ref, path: this.path, from: this.pageStart(this.path) });
      await this.loadOpenEntries(d, redrawTree);
      if (this.closed) return;
      this.setGone(false);
      this.loadDocs();
      if (section !== this.section) return;   // the user switched meanwhile, which loads the other one
      // Don't throw away what the user is typing, also if the variable is something else now. If the value
      // changed meanwhile, saving is refused because the version is old. The tab loads again after the edit.
      if (this.editing) { this.redrawTree ||= redrawTree; return; }
      const sections = this.pivot ? [] : d.sections || [];
      if (section !== null && !sections.includes(section)) {   // the variable is something else now
        this.pickedSection = false;
        this.showSection(null);
      }
      else if (sections.length && section === null && !d.plainfirst && !this.pickedSection && !(this.desc && this.desc.sections)) {
        // The buttons, in case the section can't be shown.
        this.drawSections(d);
        this.showSection(sections[0]);
      }
      else if (this.asTable && !d.tableview) this.showAsTable(false);   // the variable is something else now
      // A big array of zeros starts with the values that aren't, and a plot or image with its picture,
      // also if the variable was something else before.
      else if (d.opentable && !this.asTable && !this.pickedView && (!this.desc || (d.plainview && !this.desc.tableview))) this.showAsTable(true);
      // Not what was asked for last, if the user switched views meanwhile.
      else if (asTable === this.asTable) this.render(d, redrawTree);
    } catch (err) {
      if (this.closed) return;
      this.redrawTree ||= redrawTree;
      if (err.gone && ref !== this.ref) this.markStale();   // it was renamed meanwhile
      else if (err.gone) this.setGone(true);
      else if (err.busy) {
        // The update after the command loads the tab again.
        this.stale = true;
        Object.assign(this, { cost, wasSlow });
        if (!this.desc) this.showError('Julia is running a command. This tab loads when it finishes.');
      }
      else if (this.editing) this.stale = true;   // as above
      else if (section !== null && section === this.section && !this.pickedSection && err.message !== 'not connected' && err.message !== 'disconnected') {
        // The tab opened with this section by itself, so show the value instead.
        this.failedSection = { name: section, note: `${section} can't be shown: ${err.message.split('\n')[0].slice(0, 200)}` };
        this.pickedSection = true;
        this.showSection(null);
      }
      else if (!this.desc) {
        // What is left from the section shown before.
        if (section !== null) {
          this.sizeEl.textContent = '';
          for (const b of [this.viewSwitch, this.editBtn]) b.hidden = true;
        }
        this.showError(errorText(err.message));
      }
      else if (err.message === 'not connected' || err.message === 'disconnected') this.stale = true;
      else this.showError(errorText(err.message));
    } finally {
      this.loading = false;
      if (this.reloadAfter) { this.reloadAfter = false; this.load(); }
    }
  }

  // Load what is in the open entries of a tree that is about to be drawn again. If they were empty until it is there, the focus
  // would be lost for that long, and the keys that are pressed.
  async loadOpenEntries(d, redrawTree) {
    this.openEntries = new Map();
    if (d.kind !== 'tree' || !this.tree || (!redrawTree && sameDescription(this.desc, d))) return;
    const loaded = new Map();
    await Promise.all([...this.expanded].map(async (key) => {
      const path = JSON.parse(key), from = this.pageStart(path);
      try { loaded.set(key, { from, data: await this.ask('children', { ...this.ref, path, from }) }); } catch { /* it is asked for again, which shows the error */ }
    }));
    this.openEntries = loaded;
  }

  render(d, redrawTree = false) {
    const prev = this.desc;
    this.applySlice(d);
    // Nothing to redraw if only the version moved (for example after an in-place edit
    // the text view can't see), unless it is a grid, whose rows may have changed.
    const redraw = this.relabel || (d.kind === 'tree' && redrawTree && this.expanded.size > 0);
    this.relabel = false;
    if (prev && !redraw && d.kind !== 'grid' && d.kind !== 'table' && sameDescription(prev, d)) {
      this.desc = d;
      return;
    }
    this.desc = d;
    if (this.renamed) {
      const has = (name) => d.kind === 'table' && d.columns.some((c) => c.name === name);
      if (has(this.renamed.now) || !has(this.renamed.old)) this.renamed = null;   // or else this was asked for before
    }
    if (this.failedSection && this.failedSection.name === this.section) this.failedSection = null;   // it works now
    this.drawInfo(d);
    if (this.pivot && this.pivot.isEmpty()) { this.showPivotHint(); return; }
    if (this.summary && !this.findSummaryColumn(d)) this.closeSummary();
    const sameShape = prev && prev.kind === d.kind && (d.kind === 'grid' || d.kind === 'table') &&
      prev.nrows === d.nrows && prev.ncols === d.ncols &&
      ['dims', 'firsts', 'dimnames', 'haskeys', 'dimkeys', 'unit', 'choices'].every((k) => JSON.stringify(prev[k]) === JSON.stringify(d[k])) &&
      JSON.stringify(prev.columns) === JSON.stringify(d.columns) && prev.rowfirst === d.rowfirst && prev.colfirst === d.colfirst;
    if (sameShape && this.gridApi && !this.gridApi.isDestroyed()) {
      this.gridApi.refreshInfiniteCache();
      this.loadSummary();
      return;
    }
    const scroller = this.content.querySelector('.text, .tree');
    const scroll = scroller && prev && prev.kind === d.kind ? [scroller.scrollTop, scroller.scrollLeft] : null;
    // The header that was used to rename a column keeps the focus.
    const header = this.gridLayout && this.content.contains(document.activeElement) ? headerColumn(document.activeElement) : null;
    const place = header && prev.columns.findIndex((c) => `col:${c.name}` === header);
    this.clear();
    if (d.kind === 'grid' || d.kind === 'table') this.renderGrid(d);
    else if (d.kind === 'tree') this.renderTree(d);
    else if (d.kind === 'image') this.renderImage(d);
    else this.renderText(d);
    // The focus was in the editor, which is gone.
    if (this.edited && document.activeElement === document.body && !this.editBtn.hidden) this.editBtn.focus();
    this.edited = false;
    if (header && d.kind === 'table' && d.columns[place]) this.gridApi.setFocusedHeader(`col:${d.columns[place].name}`);
    if (scroll) {
      const restore = () => {
        const el2 = this.content.querySelector('.text, .tree');
        if (el2) [el2.scrollTop, el2.scrollLeft] = scroll;
      };
      restore();
      setTimeout(restore, 150);   // again once re-opened tree entries have loaded
    }
  }

  // The bar above the content: the type, the size and the buttons.
  drawInfo(d) {
    this.typeEl.textContent = typeText(d);
    this.typeEl.title = d.declared ? typeTip({ ...d, name: this.ref.name }) : '';
    this.sizeEl.textContent = [d.size, d.note, this.section === null && this.failedSection && this.failedSection.note, d.kind === 'grid' && d.unit && `in ${d.unit}`, this.editNote(d)].filter(Boolean).join(' · ');
    this.exportBtn.textContent = d.kind === 'image' ? 'Export image…' : exportLabel(isGridKind(d.kind));
    this.editBtn.hidden = !(d.editable && d.kind === 'text');
    this.sizeBtn.hidden = d.kind !== 'image' || !!d.error;
    this.drawSections(d);
    this.viewSwitch.hidden = !d.tableview;
    if (d.tableview) {
      const stored = d.tableview !== 'Table';
      this.viewBtns[0].textContent = d.plainview || 'Array';
      this.viewBtns[1].textContent = d.tableview;
      this.viewBtns[0].title = stored ? 'Show as a grid, with its zeros' : 'Show as a grid, with its keys as row and column headers';
      this.viewBtns[1].title = stored ? 'Show as a table, with one row for each value that is stored' : 'Show as a table, with one row for each element';
      if (d.plainview) {
        this.viewBtns[0].title = `Show as ${{ Array: 'a grid of its colors', Fields: 'a tree of its fields', Text: 'text' }[d.plainview]}`;
        this.viewBtns[1].title = 'Show as a picture';
      }
    }
    this.viewBtns.forEach((b, k) => b.setAttribute('aria-pressed', String(this.asTable === (k === 1))));
    // The rows of a pivot table have labels instead of numbers.
    this.goBtn.hidden = !isGridKind(d.kind) || !d.ncols || !d.nrows || !!this.pivot;
    // The totals among its rows would count twice in a summary of a pivot table.
    this.summaryBtn.hidden = !isGridKind(d.kind) || !d.ncols || !!this.pivot;
    this.heatBtn.hidden = !isGridKind(d.kind) || !d.ncols || (!!this.pivot && this.pivot.isEmpty()) || !(d.kind === 'table' ? d.columns : [d]).some((c) => c.heat && !c.label);
    // The variable may be something else now.
    if (this.heat && !this.heatScales(d).some(([scale]) => scale === this.heat)) this.heat = this.heatBtn.hidden ? null : 'all';
    this.drawHeatButton();
    this.pivotBtn.hidden = d.kind !== 'table' || !d.ncols || !!this.pivot;
  }

  // Make `d` describe the slice shown, keeping the user's choice while it still exists.
  applySlice(d) {
    if (d.kind !== 'grid' || d.ndims <= 2) { this.slice = null; return; }
    const old = this.slice && this.slice.pos.length === d.ndims ? this.slice : { pos: d.dims.map(() => 1), r: 0, c: 1 };
    const { r, c } = old;
    this.slice = { pos: old.pos.map((p, k) => Math.max(1, Math.min(p, d.dims[k]))), r, c };
    d.nrows = d.dims.includes(0) ? 0 : d.dims[r];
    d.ncols = d.dims[c];
    d.rowfirst = d.firsts[r];
    d.colfirst = d.firsts[c];
  }

  // Choose which dimensions are the rows and columns, and the index in each of the others.
  slicePicker(d) {
    const s = this.slice;
    const bar = el('div', { class: 'colpager slicer', role: 'group', 'aria-label': 'Slice' });
    const redraw = () => {
      this.applySlice(this.desc);
      this.colStart = 0;
      keepFocus(this.content, () => { this.clear(); this.renderGrid(this.desc); });
    };
    const dimSelect = (key, other, text) => {
      const select = el('select', { 'data-focus': key }, ...d.dims.map((n, k) => el('option', { value: String(k) }, `${dimName(d, k)} (${n})`)));
      select.value = String(s[key]);
      select.addEventListener('change', () => {
        const k = Number(select.value);
        // Choosing the dimension the other one has swaps the two.
        this.slice = { ...s, [key]: k, [other]: k === s[other] ? s[key] : s[other] };
        redraw();
      });
      return el('label', {}, `${text} `, select);
    };
    bar.append(dimSelect('r', 'c', 'Rows'), dimSelect('c', 'r', 'Columns'));
    d.dims.forEach((n, k) => {
      if (k === s.r || k === s.c) return;
      const first = d.firsts[k];
      const last = first + n - 1;
      const name = dimName(d, k, 'dimension');
      // The keys to choose from, unless there are too many of them.
      const keys = d.dimkeys && d.dimkeys[k];
      const input = keys
        ? el('select', { 'aria-label': `Key in ${name}` }, ...keys.map((key, i) => el('option', { value: String(first + i) }, key)))
        : el('input', { type: 'number', min: String(first), max: String(last), 'aria-label': `Index in ${name}` });
      const prev = el('button', { title: `Previous in ${name}`, 'aria-label': `Previous in ${name}`, onclick: () => go(s.pos[k] - 1) }, '◀');
      const next = el('button', { title: `Next in ${name}`, 'aria-label': `Next in ${name}`, onclick: () => go(s.pos[k] + 1) }, '▶');
      const show = () => {
        const focused = document.activeElement;
        input.value = n ? String(s.pos[k] + first - 1) : '';
        if (keys) input.title = `Index ${input.value}`;
        input.disabled = n === 0;
        prev.disabled = s.pos[k] <= 1;
        next.disabled = s.pos[k] >= n;
        // A button that can't be used any more doesn't keep the focus.
        if ((prev.disabled && focused === prev) || (next.disabled && focused === next)) input.focus();
      };
      const go = (pos) => {
        const p = Math.max(1, Math.min(pos, n));
        if (Number.isInteger(p) && p !== s.pos[k]) {
          s.pos[k] = p;
          this.gridApi.purgeInfiniteCache();
          this.loadSummary();
        }
        show();
      };
      input.addEventListener('change', () => go(parseInt(input.value, 10) - first + 1));
      show();
      // Filled in when the rows arrive.
      const keyEl = d.haskeys && d.haskeys[k] && !keys ? el('span', { class: 'mono', 'data-dim': String(k) }) : null;
      bar.append(el('span', { class: 'dim' }, `${dimName(d, k)} `, prev, input, next, el('span', { class: 'muted' }, first === 1 ? `of ${n}` : `${first}–${last}`), keyEl));
    });
    return bar;
  }

  clear() {
    this.treeFocused = !!this.tree && this.tree.contains(document.activeElement);
    this.tree = null;
    destroyGrid(this.gridApi);
    this.gridApi = null;
    this.content.replaceChildren();
  }

  showPivotHint() {
    this.sizeEl.textContent = '';
    this.viewEl.textContent = '';
    this.clear();
    this.content.append(el('div', { class: 'pivothint' },
      el('p', {}, `Choose fields of ${this.pivot.source.title} to lay out the pivot table.`),
      el('p', { class: 'muted' }, 'Drag them to Rows, Columns and Values, or tick them.')));
  }

  showError(message) {
    this.clear();
    this.content.append(el('div', { class: 'error' }, message));
  }

  renderText(d) {
    this.renderReadRows(d);
    const pre = el('pre', { class: 'text', tabindex: '0', role: 'group', 'aria-label': `Value of ${this.title}` });
    pre.append(...(d.styles ? styledNodes(d.text, d.styles) : [d.text]));
    if (d.editable) pre.addEventListener('dblclick', () => { if (!window.getSelection().toString()) this.startEdit(); });
    this.content.append(pre);
    if (d.truncated) this.content.append(el('div', { class: 'banner' }, 'Too long to show in full: only the start is shown.'));
  }

  // A plot or an image, made to fit the tab. A click shows it at its own size, and back.
  // It is an <img>, so scripts in an SVG don't run.
  renderImage(d) {
    if (d.error) { this.showError(errorText(d.error)); return; }
    const img = el('img', { src: d.image, alt: `Picture of ${this.title}`, draggable: 'false', title: 'Click to switch between fitting the tab and actual size' });
    const box = el('div', { class: `picture${d.pixels ? ' pixels' : ''}${this.actualSize ? ' actual' : ''}`, tabindex: '0', role: 'group', 'aria-label': 'Picture' }, img);
    this.sizeBtn.setAttribute('aria-pressed', String(!!this.actualSize));
    img.addEventListener('click', () => this.toggleSize());
    this.content.append(box);
  }

  toggleSize() {
    this.actualSize = this.content.querySelector('.picture').classList.toggle('actual');
    this.sizeBtn.setAttribute('aria-pressed', String(this.actualSize));
  }

  // Edit a number, string, symbol or character variable, which Julia rebinds, or a field, dictionary or cell that holds one.
  startEdit() {
    const d = this.desc;
    if (!d || !d.editable || d.kind !== 'text' || this.editing) return;
    if (d.choices) { this.pickValue(this.editBtn, d, this.path, this.title); return; }
    const { path, title, section } = this;
    this.editing = true;
    this.setTemporary(false);
    const multiline = d.editkind === 'string';
    const input = multiline
      ? el('textarea', { class: 'editor', spellcheck: 'false', 'aria-label': `New value of ${title}` })
      : el('input', { class: 'editor line', spellcheck: 'false', 'aria-label': `New value of ${title}` });
    input.value = d.edittext;
    const start = input.value;   // an <input> or <textarea> changes some line breaks
    const faces = d.facenames && new FaceEditor(input, d.facenames, (args) => request('restyle', { ...this.ref, path, version: d.version, ...args }));
    const done = () => {
      if (this.editor !== editor) return;
      this.editor = null;
      if (this.editing) this.edited = true;   // not if it was saved while another section is shown
      this.editing = false;
      this.desc = null;   // draw it again whatever comes back
      this.load();
    };
    const save = async () => {
      try {
        if (faces) faces.pause();
        const styling = faces ? { styling: faces.steps } : {};
        if (path.length) await this.setField(path, d, input.value, styling);
        else await request('set_value', { ...this.ref, value: input.value, version: d.version, from: this.editId, ...styling });
        toast(`Changed ${title}`);
        done();
      } catch (err) {
        toast(errorText(err.message), true);
        if (/changed since/.test(err.message)) done();
        else if (faces) faces.pause(false);
      }
    };
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') { e.preventDefault(); done(); }
      else if (e.key === 'Enter' && (!multiline || e.ctrlKey || e.metaKey)) { e.preventDefault(); save(); }
    });
    const hint = multiline ? 'Ctrl+Enter to save, Esc to cancel' : 'Enter to save, Esc to cancel';
    const bar = el('div', { class: 'editbar' },
      el('button', { class: 'primary', onclick: save }, 'Save'),
      el('button', { onclick: done }, 'Cancel'),
      el('span', { class: 'muted' }, multiline ? `${hint}. The text is saved as typed, without quotes.${d.styles && d.styles.length ? ' Its styling moves along with it.' : ''}` : `${hint}. ${d.example}`));
    this.clear();
    const editor = { path, section, desc: d, faces, nodes: [bar, input, ...(faces ? [faces.root] : [])], changed: () => input.value !== start || !!faces && faces.steps.length > 0 };
    this.editor = editor;
    this.showEditor();
    input.focus();
    if (!multiline) input.select();
  }

  // Pick the value of an enum, which `d` describes, from a menu below `anchor`.
  pickValue(anchor, d, path, title) {
    this.setTemporary(false);
    const pick = async (value) => {
      if (value === d.edittext) return;
      try {
        if (path.length) await this.setField(path, d, value);
        else await request('set_value', { ...this.ref, value, version: d.version, from: this.editId });
        toast(`Changed ${title}`);
      } catch (err) {
        toast(errorText(err.message), true);
      }
      this.edited = true;
      this.markStale();
    };
    const r = anchor.getBoundingClientRect();
    showMenu({ clientX: r.left, clientY: r.bottom, preventDefault() {} }, d.choices.map((value) => {
      const current = value === d.edittext;
      return { label: `${current ? '✓ ' : ''}${value}`, focus: current, action: () => pick(value) };
    }));
  }

  // Set the field of a mutable struct, the value of a dictionary, or the cell, at `path`, which `d` described when the edit started.
  setField(path, d, value, styling = {}) {
    this.redrawTree = true;   // before Julia sends an `update`, so that the tree is drawn again only once
    return request('set_field', { ...this.ref, path, value, old: d.edittext, version: d.version, from: this.editId, ...styling });
  }

  // Edit a field in its entry `li` of the tree. As in a grid, leaving the editor saves too.
  async editField(li, path, title) {
    if (this.editing) return;
    let d;
    try {
      d = await request('describe', { ...this.ref, path });
    } catch (err) {
      toast(errorText(err.message), true);
      return;
    }
    if (this.editing || !this.tree) return;
    // The tree may have been drawn again meanwhile.
    if (!this.tree.contains(li)) li = [...this.tree.querySelectorAll('[role="treeitem"]')].find((n) => n.dataset.entry === li.dataset.entry);
    if (!li) return;
    if (!d.editable || d.kind !== 'text') { toast(`${title} can't be edited`, true); this.markStale(true); return; }
    if (d.choices) { this.pickValue(li.querySelector('.val'), d, path, title); return; }
    this.editing = true;
    this.setTemporary(false);
    const multiline = /[\r\n]/.test(d.edittext);
    const input = el(multiline ? 'textarea' : 'input', {
      class: 'fieldeditor', spellcheck: 'false', 'aria-label': `New value of ${title}`,
      title: `${multiline ? 'Ctrl+Enter' : 'Enter'} to save, Esc to cancel${d.editkind === 'string' ? '. The text is saved as typed, without quotes.' : ''}`,
    });
    input.value = d.edittext;
    const start = input.value;   // an <input> or <textarea> changes some line breaks
    const val = li.querySelector('.val');
    let state = 'open';
    const close = () => {
      if (state === 'closed') return;
      state = 'closed';
      this.editing = false;
      const focused = document.activeElement === input;
      input.replaceWith(val);
      if (focused) li.focus({ preventScroll: true });
      this.markStale();   // also what changed while the tab waited for the edit to end
    };
    const save = async (leaving = false) => {
      if (state !== 'open') return;
      if (input.value === start) { close(); return; }
      state = 'saving';
      try {
        await this.setField(path, d, input.value);
        toast(`Changed ${title}`);
        close();
      } catch (err) {
        toast(errorText(err.message), true);
        state = 'open';
        if (leaving || document.activeElement !== input || /changed since/.test(err.message)) close();
      }
    };
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') { e.preventDefault(); if (state === 'open') close(); }
      else if (e.key === 'Enter' && (!multiline || e.ctrlKey || e.metaKey)) { e.preventDefault(); save(); }
    });
    // Not if the window itself is left, as the focus is then still here.
    input.addEventListener('blur', () => { if (document.activeElement !== input) save(true); });
    for (const type of ['dblclick', 'contextmenu']) input.addEventListener(type, (e) => e.stopPropagation());
    val.replaceWith(input);
    input.focus();
    input.select();
  }

  // The path and title of the value in a grid cell, to open it in its own tab:
  // `v[3]` or `M[2, 3]` for arrays, `df[19, :name]` or `t.name[19]` for tables.
  cellPath(e, colIndex, rowfirst, isTable) {
    const d = this.desc;
    const j = colIndex.get(e.column.getColId());
    if (j == null || !e.data) return null;
    if (this.asTable && d.labeled) {
      // The element of the array: its rows are in memory order.
      if (j !== d.columns.length - 1) return null;
      let left = e.data._r - 1;
      const at = d.dims.map((n) => { const p = left % n; left = (left - p) / n; return p + 1; });
      return { path: [...this.arrayPath, { a: at }], title: `${this.title}[${at.map((p, k) => p + d.firsts[k] - 1).join(', ')}]` };
    }
    if (this.asTable) {
      // A stored value: its row has its index.
      if (j !== d.columns.length - 1) return null;
      const at = d.dims.map((n, k) => e.data['c' + k]);
      return { path: [...this.arrayPath, { a: at }], title: `${this.title}[${at.join(', ')}]` };
    }
    if (isTable) {
      const row = e.data._r;
      const name = d.columns[j].name;
      const ident = /^[A-Za-z_][A-Za-z0-9_!]*$/.test(name);
      const title = d.namedtuple
        ? (ident ? `${this.title}.${name}[${row}]` : `${this.title}[Symbol(${JSON.stringify(name)})][${row}]`)
        : `${this.title}[${row}, ${ident ? ':' + name : `Symbol(${JSON.stringify(name)})`}]`;
      return { path: [...this.path, { t: [row, j + 1] }], title };
    }
    const pos = e.data._r - rowfirst + 1;
    if (d.ndims === 1) return { path: [...this.path, { a: [pos] }], title: `${this.title}[${e.data._r}]` };
    const at = this.slice ? [...this.slice.pos] : [0, 0];
    const { r, c } = this.slice || { r: 0, c: 1 };
    at[r] = pos;
    at[c] = j + 1;
    return { path: [...this.path, { a: at }], title: `${this.title}[${at.map((p, k) => p + d.firsts[k] - 1).join(', ')}]` };
  }

  // The path and title of a tab with the row or column (`what` is 'row' or 'col') of a cell. Not
  // for a vector, nor for an array shown as a table, whose rows are elements.
  linePath(what, e, colIndex, rowfirst, isTable) {
    const d = this.desc;
    const row = e.data && e.data._r, j = colIndex.get(e.column.getColId());
    if (this.pivot || this.asTable || (!isTable && d.ndims === 1) || (what === 'row' ? row == null : j == null)) return null;
    if (isTable) {
      if (what === 'row') return { path: [...this.path, { row }], title: d.namedtuple ? `${this.title} row ${row}` : `${this.title}[${row}, :]` };
      const { name } = d.columns[j];
      const ident = /^[A-Za-z_][A-Za-z0-9_!]*$/.test(name);
      const symbol = ident ? ':' + name : `Symbol(${JSON.stringify(name)})`;
      return { path: [...this.path, { col: name }], title: !d.namedtuple ? `${this.title}[:, ${symbol}]` : ident ? `${this.title}.${name}` : `${this.title}[${symbol}]` };
    }
    const pos = what === 'row' ? row - rowfirst + 1 : j + 1;
    const { r, c } = this.slice || { r: 0, c: 1 };
    const at = (this.slice ? this.slice.pos : [0, 0]).map((p, k) => p + d.firsts[k] - 1);
    at[what === 'row' ? r : c] = pos + d.firsts[what === 'row' ? r : c] - 1;
    at[what === 'row' ? c : r] = ':';
    return { path: [...this.gridPath(), { [what]: pos }], title: `${this.title}[${at.join(', ')}]` };
  }

  // The path and title of a tab with the rows `r0` to `r1`, counted from 0 as they are shown, and the
  // columns `cols`, or all of them if that is `null`.
  blockPath(r0, r1, cols, rowfirst, isTable) {
    const d = this.desc;
    const path = [...this.gridPath(), { rows: [r0 + 1, r1 + 1] }];
    const step = path[path.length - 1];
    const span = (a, b) => `${a}:${b}`;
    if (cols && cols.length === d.ncols && cols.every((j, k) => j === k)) cols = null;
    const inRow = cols && cols.every((j, k) => j === cols[0] + k);
    if (!isTable) {
      if (d.ndims === 1) return { path, title: `${this.title}[${span(rowfirst + r0, rowfirst + r1)}]` };
      if (cols) step.cols = cols.map((j) => j + 1);
      const { r, c } = this.slice || { r: 0, c: 1 };
      const at = (this.slice ? this.slice.pos : [0, 0]).map((p, k) => p + d.firsts[k] - 1);
      at[r] = span(rowfirst + r0, rowfirst + r1);
      at[c] = !cols ? ':' : inRow ? span(d.colfirst + cols[0], d.colfirst + cols[cols.length - 1]) : `[${cols.map((j) => d.colfirst + j).join(', ')}]`;
      const title = `${this.title}[${at.join(', ')}]`;
      return { path, title: r > c ? `permutedims(${title})` : title };
    }
    // Names, so that it still has the same columns after the table gains one.
    const names = (cols || []).map((j) => d.columns[j].name);
    if (cols) step.cols = names;
    if (this.view) {
      step.sort = this.view.sort.map((s) => ({ ...s, col: d.columns[s.col].name }));
      step.filter = this.view.filter.map((f) => ({ ...f, col: d.columns[f.col].name }));
    }
    // Not all tables can be indexed, and rows that are sorted or filtered have other numbers.
    const how = this.view ? [this.view.sort.length && 'sorted', this.view.filter.length && 'filtered'].filter(Boolean).join(', ') : '';
    const rows = r0 === r1 ? `row ${r0 + 1}` : `rows ${r0 + 1}–${r1 + 1}`;
    return { path, title: `${this.title} ${rows}${how && ` (${how})`}${cols ? ` of ${names.join(', ')}` : ''}` };
  }

  // A grid cell was edited. Julia sets it in place and sends back the stored value.
  async editCell(e, colIndex, rowfirst, isTable) {
    const col = colIndex.get(e.column.getColId());
    const row = isTable ? e.data._r : e.data._r - rowfirst + 1;
    const tab = this.path;
    try {
      const res = await request('set_cell', {
        ...this.ref, path: this.editedPath, row, col,
        value: e.newValue == null ? '' : String(e.newValue), version: this.desc.version,
        old: this.editedValue, from: this.editId,
      });
      // Another section or view may be shown by now, which leaving the cell for it has saved.
      if (!this.desc || JSON.stringify(tab) !== JSON.stringify(this.path)) return;
      this.desc.version = res.version;
      if (JSON.stringify(this.editedPath) !== JSON.stringify(this.gridPath())) return;   // another slice is shown now
      if (this.view) this.gridApi.refreshInfiniteCache();   // the row may move or leave the view
      else {
        e.node.setData({ ...e.data, [e.colDef.field]: res.value });
        this.gridApi.flashCells({ rowNodes: [e.node], columns: [e.column] });
      }
      this.loadSummary();
    } catch (err) {
      toast(errorText(err.message), true);
      if (/changed since/.test(err.message)) this.markStale();
    }
  }

  // Change a block of cells: `range` as for a copy, and `change` with a `value` for all of them or the `values` of each, where
  // `null` clears a cell. `seen` is what `shownCells` gave. Julia checks all of them before it changes any. Returns whether it did.
  async setCells(range, change, seen, message) {
    this.setTemporary(false);
    const tab = JSON.stringify(this.path), path = this.gridPath();
    const done = working(`Changing ${this.title}…`);
    try {
      const body = { ...this.ref, path, range, ...change, ...seen, from: this.editId, ...(this.view || {}) };
      if (new Blob([JSON.stringify(body)]).size > MAX_REQUEST_BYTES) throw new Error('These are too many cells to change at once.');
      const res = await request('set_cells', body);
      toast(message);
      if (!this.desc || tab !== JSON.stringify(this.path)) return false;   // as in editCell
      this.desc.version = res.version;
      if (JSON.stringify(path) !== JSON.stringify(this.gridPath())) return false;
      this.gridApi.refreshInfiniteCache();
      this.loadSummary();
      return true;
    } catch (err) {
      toast(errorText(err.message), true);
      if (/changed since/.test(err.message)) this.markStale();
      return false;
    } finally {
      done();
    }
  }

  async renameColumn(old) {
    const { version } = this.desc, { path } = this;
    const value = await askValue(`Rename column ${old} to`, 'Rename', null, old);
    if (value === null || value === old) return;
    this.setTemporary(false);
    try {
      // The tabs are told to load the table again, this one too.
      const res = await request('rename_column', { ...this.ref, path, old, value, version });
      if (res.value !== old) toast(`Renamed ${old} to ${res.value}`);
    } catch (err) {
      toast(errorText(err.message), true);
      if (/changed since/.test(err.message)) this.markStale();
    }
  }

  // Know the column `old` as `now` from here on. The grid still has the old name until the table is loaded again.
  columnRenamed(old, now) {
    const from = `col:${old}`, to = `col:${now}`;
    const rename = (id) => (id === from ? to : id);
    if (this.gridState) {
      const { sort: { sortModel }, filter: { filterModel } } = this.gridState;
      this.gridState = {
        sort: { sortModel: sortModel.map((s) => ({ ...s, colId: rename(s.colId) })) },
        filter: { filterModel: Object.fromEntries(Object.entries(filterModel).map(([id, model]) => [rename(id), model])) },
      };
    }
    const format = this.formats.get(from);
    this.formats.delete(from);
    if (format) this.formats.set(to, format);
    else this.formats.delete(to);
    if (this.summary && this.summary.name === old) this.summary.name = now;
    if (!this.gridLayout && this.gridApi && !this.gridApi.isDestroyed()) {
      const { columnOrder, columnSizing, scroll } = this.gridApi.getState();
      this.gridLayout = { columnOrder, columnSizing, scroll };
    }
    if (this.gridLayout) {
      const { columnOrder, columnSizing } = this.gridLayout;
      if (columnOrder) this.gridLayout.columnOrder = { orderedColIds: columnOrder.orderedColIds.map(rename) };
      if (columnSizing) this.gridLayout.columnSizing = { columnSizingModel: columnSizing.columnSizingModel.map((c) => ({ ...c, colId: rename(c.colId) })) };
    }
    this.renamed = { old, now };
  }

  renderGrid(d) {
    const isTable = d.kind === 'table';
    const ncols = d.ncols;
    const pivot = this.pivot;
    // A pivot has at most 1000 columns, and its row labels must stay in view: no pages.
    const pageSize = pivot ? Math.max(ncols, 1) : COLUMN_PAGE;
    if (this.colStart >= ncols) this.colStart = Math.max(0, Math.floor((ncols - 1) / COLUMN_PAGE) * COLUMN_PAGE);
    const c0 = this.colStart;
    const c1 = Math.min(ncols, c0 + pageSize);

    if (this.slice) this.content.append(this.slicePicker(d));
    if (ncols > pageSize) this.content.append(this.columnPager(d, c0, c1));

    const rowfirst = isTable ? 1 : d.rowfirst;
    // Keys, if the array has them, take the place of row and column numbers.
    const colKeys = this.colKeys = {};
    const labeled = !isTable && !!d.labeled;
    const { r: rowDim, c: colDim } = this.slice || { r: 0, c: 1 };
    const corner = labeled ? [[rowDim, '↓'], [colDim, '→']].filter(([k]) => d.dimnames[k] != null).map(([k, arrow]) => `${d.dimnames[k]} ${arrow}`).join('  ') : '';
    const rowKeys = labeled && d.haskeys[rowDim];
    // The rows of a pivot table are known by their labels, not by a number.
    const columnDefs = pivot ? [] : [{
      headerName: corner || 'Row', headerTooltip: corner ? `${corner} (click to select all)` : 'Select all', headerClass: corner ? 'corner' : 'corner unnamed', cellAriaRole: 'rowheader', field: '_r', colId: '_r', pinned: 'left', minWidth: 40,
      width: labeled ? Math.min(260, Math.max(rowKeys ? 110 : 64, corner.length * 8 + 24)) : 64,
      valueFormatter: (p) => (p.data ? String(p.data._key ?? p.data._r) : ''),
      tooltipValueGetter: rowKeys ? (p) => (p.data ? `${p.data._key} (row ${p.data._r})` : '') : undefined,
      cellClass: 'rowhead', sortable: false, filter: false, resizable: true, suppressMovable: true,
    }];
    // Tables can be sorted and filtered; Julia does it, over every row. Columns are
    // known by name, so a sort or filter survives the table gaining a column.
    const colIndex = new Map();
    // The columns of a matrix hold the same type and share a format.
    // So do the columns of a pivot table that show the same value.
    const formatKey = (colId) => {
      if (pivot && d.columns[colIndex.get(colId)].value) return `value:${d.columns[colIndex.get(colId)].value}`;
      return isTable ? colId : '*';
    };
    const canFormat = (colId) => {
      const col = isTable ? d.columns[colIndex.get(colId)] : d;
      return !!col && col.numeric && !/\bBool\b/.test(col.eltype);
    };
    const formatMenu = (ev, colId, others = []) => {
      const key = formatKey(colId);
      const current = this.formats.get(key) || 'default';
      showMenu(ev, others.concat(NUMBER_FORMATS.map((f) => ({
        label: `${f.id === current ? '✓ ' : ''}${f.label}`,
        hint: f.example,
        action: () => {
          this.formats.set(key, f.id);
          this.gridApi.refreshCells({ force: true });
          this.drawSummary();
        },
      }))));
    };
    const floatCols = new Set();
    for (let j = c0; j < c1; j++) {
      const col = isTable ? d.columns[j] : null;
      const numeric = isTable ? col.numeric && !col.label : d.numeric;
      const isFloat = isTable ? col.float : d.float;
      const choices = (isTable ? col : d).choices;
      const colId = isTable ? 'col:' + col.name : 'c' + j;
      colIndex.set(colId, j);
      if (isFloat) floatCols.add(colId);
      const def = {
        editable: d.editable && !READONLY ? (p) => !!p.data && !(typeof p.value === 'string' && p.value.endsWith('…')) : false,
        cellEditor: choices ? 'agSelectCellEditor' : 'agTextCellEditor',
        cellEditorParams: choices ? { values: choices } : undefined,
        cellDataType: false,
        headerName: pivot ? col.heads[col.heads.length - 1] : isTable ? col.name + (col.unit ? ` (${col.unit})` : '') : String(d.colfirst + j),
        headerValueGetter: labeled ? () => colKeys[j] ?? String(d.colfirst + j) : undefined,
        headerTooltip: isTable ? `${col.name} :: ${col.eltype}` : `column ${d.colfirst + j} :: ${d.eltype}`,
        headerTooltipValueGetter: labeled ? () => `${colKeys[j] == null ? '' : `${colKeys[j]}, `}column ${d.colfirst + j} :: ${d.eltype}` : undefined,
        field: 'c' + j,
        colId,
        type: numeric ? 'rightAligned' : undefined,
        cellClass: numeric ? ['mono', 'ag-right-aligned-cell'] : undefined,
        width: isTable ? 140 : 110,
        valueFormatter: (p) => (col && col.share && typeof p.value === 'number' && (this.formats.get(formatKey(colId)) || 'default') === 'default' ? `${(100 * p.value).toFixed(1)}%`
          : numeric ? formatAs(this.formats.get(formatKey(colId)), p.value, isFloat) : formatNumber(p.value, isFloat)),
        tooltipValueGetter: (p) => fullValue(p.value, isFloat),
      };
      if (isTable) {
        def.sortable = true;
        if (pivot) {
          if (col.label) def.pinned = 'left';
          // An `initialState` would undo the pinning.
          const sorted = this.gridState ? this.gridState.sort.sortModel : [];
          const at = sorted.findIndex((s) => s.colId === colId);
          if (at >= 0) Object.assign(def, { sort: sorted[at].sort, sortIndex: at });
        }
        // The filters of a pivot table are part of its layout.
        def.filter = pivot ? false : numeric ? 'agNumberColumnFilter' : col.time ? 'agDateColumnFilter' : 'agTextColumnFilter';
        def.filterParams = numeric || col.time
          ? { inRangeInclusive: true, maxNumConditions: 2, buttons: ['reset'] }
          : { maxNumConditions: 2, buttons: ['reset'] };
      }
      columnDefs.push(def);
    }

    const datasource = {
      getRows: (params) => {
        const view = isTable ? this.setView(params.sortModel, params.filterModel, colIndex) : null;
        // The rows that come now are up to date, so the others must be too.
        if (this.outdated) this.load();
        const { heat } = this;
        const done = heat ? working('Calculating the heatmap…') : () => {};
        this.ask('slice', { ...this.ref, path: this.gridPath(), r0: params.startRow, r1: params.endRow, c0, c1, ...(view || {}), ...(heat ? { heat } : {}) })
          .finally(done)
          .then((res) => {
            if (res.heaterror) this.heatFailed(res.heaterror);
            const rows = res.rows.map((r, k) => {
              const o = { _r: res.index ? res.index[k] : rowfirst + params.startRow + k };
              if (res.ids) o._ids = res.ids[k];
              if (res.rowkeys) o._key = res.rowkeys[k];
              if (res.heat) o._heat = heatRow(res.heat, heat, k);
              for (let m = 0; m < r.length; m++) o['c' + (c0 + m)] = r[m];
              return o;
            });
            if (res.colkeys && !selection.api.isDestroyed() && res.colkeys.some((key, m) => colKeys[c0 + m] !== key)) {
              res.colkeys.forEach((key, m) => { colKeys[c0 + m] = key; });
              selection.api.refreshHeader();
              this.drawSummary();
            }
            if (res.at) for (const span of this.content.querySelectorAll('.slicer [data-dim]')) span.textContent = `= ${res.at[span.dataset.dim]}`;
            const total = res.total ?? (this.desc ? this.desc.nrows : d.nrows);
            setText(this.viewEl, res.total != null && res.total !== d.nrows ? `${res.total} of ${d.nrows} rows shown` : '');
            params.successCallback(rows, total);
            if (this.onRows) this.onRows();
            // A cell that has the same value can have another color.
            if (res.heat) this.drawHeat();
          })
          .catch((err) => {
            if (err.busy) { this.stale = true; toast('Julia is running a command. These rows load when it finishes.'); }
            else if (!err.gone && err.message !== 'not connected' && err.message !== 'disconnected') {
              // It may have taken too long, so the rows load without it.
              if (heat) { this.heatFailed(err.message); this.markStale(); }
              else toast(errorText(err.message), true);
            }
            params.failCallback();
          });
      },
    };

    const cellText = (p) => (p.value == null ? '' : fullValue(p.value, floatCols.has(p.column.getColId())));

    const showRows = (e) => {
      if (!e.data) return;
      const col = d.columns[colIndex.get(e.column.getColId())];
      const t = pivotCellRows(pivot, e.data._ids, (col && col.ids) || []);
      openTab(this.ref, t.path, t.title);
    };

    const host = el('div', { class: 'grid' });
    const selection = this.selection = new CellSelection(host, { copy: () => copySelection(), paste: (text) => pasteCells(text), clear: () => fillCells(null) });
    const heatColor = (p) => (this.heat && p.data && p.data._heat ? heatColorOf(p.data._heat, colIndex.get(p.column.getColId()) - c0) : null);
    for (const def of columnDefs) {
      def.cellClassRules = { selected: (p) => selection.isBlock() && selection.has(p.rowIndex, def.colId) };
      if (!colIndex.has(def.colId)) continue;
      def.cellClassRules.heat = (p) => heatColor(p) !== null;
      // Empty, as AG Grid leaves the styles that aren't mentioned.
      def.cellStyle = (p) => { const color = heatColor(p); return { backgroundColor: color ?? '', color: color ? inkOn(color) : '' }; };
    }
    // The columns of the selected block as they are ordered here, or `null` for all: whole rows of a
    // wide matrix have more columns than this page of them.
    const selectedColumns = () => (!selection.range.whole || ncols <= pageSize ? [...selection.box.cols].map((id) => colIndex.get(id)) : null);
    // The selected block, for Julia to copy: it may hold rows that aren't loaded here.
    const copySelection = () => {
      const { r0, r1 } = selection.box, cols = selectedColumns();
      copyValue({ ...this.target(), range: { r0, r1: r1 + 1, ...(cols && { cols }) } });
    };
    const selectionSize = () => {
      const { r0, r1, cols } = selection.box;
      return `${formatCount(r1 - r0 + 1)}×${formatCount(selection.range.whole ? ncols : cols.size)}`;
    };
    // What the grid shows of the cells in some rows and columns, and the version, so that Julia can tell whether they still
    // hold that. Taken before asking the user to confirm, as they can change meanwhile.
    const shownCells = (r0, r1, cols) => {
      const rows = [];
      selection.api.forEachNode(({ data, rowIndex }) => {
        if (data && rowIndex >= r0 && rowIndex <= r1) rows.push([rowIndex - r0, isTable ? data._r : data._r - rowfirst + 1, cols.map((j) => data['c' + j])]);
      });
      return { old: { cols, rows }, version: this.desc.version };
    };
    const canChange = d.editable && !READONLY;
    const cellCount = (rows, cols) => (rows * cols === 1 ? 'the cell' : `${formatCount(rows)}×${formatCount(cols)} cells`);
    // Changes of more than one cell are confirmed, as they can't be undone. The dialog to fill them does for that.
    const confirmChange = async (question, action) => {
      const yes = await confirmDialog(question, "This can't be undone.", action, false);
      refocus();
      return yes;
    };
    // After a dialog the cell has the focus again, also if its row was drawn again meanwhile.
    const refocus = () => {
      const cell = document.activeElement === document.body && !selection.api.isDestroyed() && selection.api.getFocusedCell();
      if (cell) selection.api.setFocusedCell(cell.rowIndex, cell.column);
    };
    // Set all cells of `box`, or those with the focus, to one text, or clear them if it is `null`. `verb` is what to ask to
    // confirm, if anything.
    const fillCells = async (value, box = selection.target(), verb = value === null ? 'Clear' : null) => {
      if (!canChange) { toast(`${this.title} can't be edited here`, true); return; }
      const whole = box === selection.box && selection.range.whole && ncols > pageSize;
      const shown = [...box.cols].map((id) => colIndex.get(id));
      const { r0, r1 } = box;
      const count = cellCount(r1 - r0 + 1, whole ? ncols : shown.length);
      const seen = shownCells(r0, r1, shown);
      const many = r1 > r0 || shown.length > 1;
      if (verb && many && !await confirmChange(`${verb} ${count}?`, verb.split(' ')[0])) return;
      const ok = await this.setCells({ r0, r1: r1 + 1, ...(whole ? {} : { cols: shown }) }, { value }, seen, `${value === null ? 'Cleared' : 'Filled'} ${count}`);
      if (ok && this.view && !selection.api.isDestroyed()) selection.clear();   // other rows can be in those places now
    };
    // Paste cells from the first one of `box` on. A single one fills all of them, as in a spreadsheet.
    const pasteCells = async (text, box = selection.target()) => {
      if (!canChange) { toast(`${this.title} can't be edited here`, true); return; }
      if (!text) { toast('There is no text on the clipboard', true); return; }
      const values = parseCells(text).map((row) => row.map((v) => (v === '' ? null : v)));   // as copied from a missing value
      const width = values[0].length;
      if (values.some((row) => row.length !== width)) { toast("The rows on the clipboard don't have the same number of cells", true); return; }
      if (values.length === 1 && width === 1 && (box.r1 > box.r0 || box.cols.size > 1)) { fillCells(values[0][0], box, 'Paste one value into'); return; }
      // In the order on screen, and then the next pages.
      const onPage = selection.columns();
      const from = onPage.slice(onPage.findIndex((id) => box.cols.has(id)));
      const cols = [...from.map((id) => colIndex.get(id)), ...Array.from({ length: ncols - c1 }, (_, k) => c1 + k)];
      const { r0 } = box, r1 = r0 + values.length - 1;
      const shown = from.slice(0, width);
      const seen = shownCells(r0, r1, shown.map((id) => colIndex.get(id)));
      const count = cellCount(values.length, width);
      if ((values.length > 1 || width > 1) && !await confirmChange(`Paste ${count} over what is there now?`, 'Paste')) return;
      const ok = await this.setCells({ r0, r1: r1 + 1, cols }, { values }, seen, `Pasted ${count}`);
      if (!ok || selection.api.isDestroyed()) return;
      if (this.view) selection.clear();
      else selection.set({ from: { row: r0, col: shown[0] }, to: { row: r1, col: shown[shown.length - 1] }, whole: false });
    };
    // Ctrl+V needs no permission to read the clipboard, but a menu does.
    const pasteFromMenu = async (box) => {
      let text;
      try { text = await navigator.clipboard.readText(); } catch { toast("The clipboard can't be read from the menu here. Press Ctrl+V instead.", true); return; }
      pasteCells(text, box);
    };
    const askToFill = async (box, count) => {
      const lists = [...box.cols].map((id) => (isTable ? d.columns[colIndex.get(id)] : d).choices);
      const choices = lists.every((l) => l && JSON.stringify(l) === JSON.stringify(lists[0])) ? lists[0] : null;
      const value = await askValue(`Fill ${count} with`, 'Fill', choices);
      refocus();
      if (value !== null) fillCells(value, box);
    };
    const changeItems = (e) => {
      if (!canChange) return [];
      const id = e.column.getColId();
      const box = selection.isBlock() ? selection.box : colIndex.has(id) ? { r0: e.rowIndex, r1: e.rowIndex, cols: new Set([id]) } : null;
      if (!box) return [];
      const count = selection.isBlock() ? `${selectionSize()} cells` : 'cell';
      return [
        { label: 'Paste', hint: 'Ctrl+V', action: () => pasteFromMenu(box) },
        ...(selection.isBlock() ? [{ label: `Fill ${count}…`, action: () => askToFill(box, count) }] : []),
        { label: `Clear ${count}`, hint: 'Delete', action: () => fillCells(null, box) },
      ];
    };
    // The parts that can become a variable of their own: what is selected, or else the cell, and its row and column, in `at`. The rows
    // are those shown, with this sorting and these filters, and the version tells Julia if they are others by then.
    const newVariableItem = (ev, at) => {
      // A debugger's locals can't be added to.
      if (READONLY || pivot || this.ref.scope) return [];
      const { sort = [], filter = [] } = this.view || {};
      const base = { ...this.ref, path: this.gridPath(), version: this.desc.version };
      const item = (label, what, name, part) => ({ label, action: () => extractVariable({ ...base, ...part }, what, partName(this.ref, name)) });
      const cells = (label, what, name, r0, r1, cols) => item(label, what, name, { part: 'cells', range: { r0, r1, ...(cols && { cols }) }, sort, filter });
      const columnName = (j) => (isTable ? d.columns[j].name : `col${d.colfirst + j}`);
      const j = at.colId == null ? undefined : colIndex.get(at.colId);
      const items = [];
      if (at.cells && selection.isBlock()) {
        const { r0, r1 } = selection.box, cols = selectedColumns();
        const size = selectionSize();
        items.push(cells(`Selected ${size} cells`, `${size} cells of ${this.title}`, hasLines && cols?.length === 1 ? columnName(cols[0]) : 'part', r0, r1 + 1, cols));
      } else if (at.cell) items.push(item('Cell', at.cell.title, 'cell', { path: at.cell.path, part: 'cell' }));
      const END = Number.MAX_SAFE_INTEGER;
      if (hasLines && at.row != null) items.push(cells('Row', `a row of ${this.title}`, 'row', at.row, at.row + 1));
      if (hasLines && j !== undefined) items.push(cells(this.view ? 'Column, of the rows shown' : 'Column', `column ${isTable ? columnName(j) : d.colfirst + j} of ${this.title}`, columnName(j), 0, END, [j]));
      if (this.view) items.push(cells('All rows shown', `the rows shown of ${this.title}`, filter.length ? 'filtered' : 'sorted', 0, END));
      if (filter.length) items.push(item('Mask of the filter', `the rows of ${this.title} that match the filter`, 'mask', { part: 'mask', filter }));
      return items.length ? [{ label: 'New variable from…', action: () => showMenu(ev, items) }] : [];
    };
    const openItem = (label, to) => (to ? [{ label, action: () => openTab(this.ref, to.path, to.title) }] : []);
    // A vector has no rows or columns to tell from its cells and the whole.
    const hasLines = isTable || d.ndims > 1;
    const copyColumn = (colId) => {
      // Up to the last row, whatever the filters leave.
      copyValue({ ...this.target(), range: { r0: 0, r1: Number.MAX_SAFE_INTEGER, cols: [colIndex.get(colId)] }, what: 'the column' });
    };
    host.addEventListener('contextmenu', (ev) => {
      const colId = headerColumn(ev.target);
      if (colId === '_r') showMenu(ev, [columnLayoutItem(ev, this.gridApi, colId, false)]);
      if (!colIndex.has(colId)) return;
      const items = pivot ? [] : [{ label: 'Summary and plots', action: () => this.openSummary(colIndex.get(colId)) }];
      items.unshift(...openItem('Open column in new tab', this.linePath('col', { column: { getColId: () => colId } }, colIndex, rowfirst, isTable)));
      if (hasLines) items.push({ label: 'Copy column', action: () => copyColumn(colId) });
      items.push(...newVariableItem(ev, { colId }));
      if (d.canrename) items.push({ label: 'Rename column…', action: () => this.renameColumn(d.columns[colIndex.get(colId)].name) });
      items.push(columnLayoutItem(ev, this.gridApi, colId, !pivot));
      if (canFormat(colId)) formatMenu(ev, colId, items);
      else showMenu(ev, items);
    });
    const { gridLayout } = this;
    this.gridLayout = null;
    this.gridRow = el('div', { class: 'gridrow' }, host);
    this.content.append(this.gridRow);
    if (this.summary) this.openSummary(this.summary.col);
    selection.api = this.gridApi = createGrid(host, this.title, {
      columnDefs: pivot ? nestHeaders(columnDefs, (def) => (colIndex.has(def.colId) ? d.columns[colIndex.get(def.colId)].heads : [''])) : columnDefs,
      defaultColDef: { resizable: true, sortable: false, minWidth: 50, floatingFilter: isTable && !pivot, suppressMovable: !!pivot },
      rowClassRules: pivot ? { 'pivot-total': (p) => !!p.data && !!p.data._ids && p.data._ids.length < pivot.layout.rows.length } : undefined,
      onCellDoubleClicked: pivot ? showRows : undefined,
      rowModelType: 'infinite',
      cacheBlockSize: BLOCK_SIZE,
      maxBlocksInCache: 200,
      infiniteInitialRowCount: Math.min(d.nrows, BLOCK_SIZE),
      datasource,
      suppressFieldDotNotation: true,
      tooltipShowDelay: 400,
      overlayNoRowsTemplate: '<span class="muted">Empty</span>',
      // Without the pinning, the row numbers would scroll away with the columns.
      initialState: isTable && !pivot && (this.gridState || gridLayout) ? { ...this.gridState, ...gridLayout, columnPinning: { leftColIds: ['_r'], rightColIds: [] } } : undefined,
      // Edits go to Julia, which changes the value; the grid's rows only mirror it.
      readOnlyEdit: true,
      // What the user saw when they started typing. Julia refuses the edit if the cell
      // holds something else by now.
      onCellEditingStarted: (e) => { this.setTemporary(false); this.editedValue = e.value; this.editedPath = this.gridPath(); },
      onCellEditRequest: (e) => this.editCell(e, colIndex, rowfirst, isTable),
      stopEditingWhenCellsLoseFocus: true,
      onCellKeyDown: (e) => {
        if (e.api.getEditingCells().length) return;
        // Ctrl+C copies the focused cell. The selection takes it first if it has more.
        if (isCopyKey(e.event)) {
          e.event.preventDefault();
          copyText(cellText(e), 'Copied the cell');
        }
      },
      // The open summary follows the focused column.
      onCellFocused: (e) => {
        const col = e.column && colIndex.get(typeof e.column === 'string' ? e.column : e.column.getColId());
        if (this.summary && col != null && col !== this.summary.col) this.openSummary(col);
      },
      onCellContextMenu: (e) => {
        const t = this.target();
        const inColumn = !pivot && !!e.data && colIndex.has(e.column.getColId());
        const open = inColumn ? this.cellPath(e, colIndex, rowfirst, isTable) : null;
        showMenu(e.event, [
          ...(pivot ? [{ label: 'Show the rows behind it', hint: 'Double-click', action: () => showRows(e) }] : []),
          ...(selection.isBlock() && !pivot ? openItem(`Open ${selectionSize()} selection in new tab`, this.blockPath(selection.box.r0, selection.box.r1, selectedColumns(), rowfirst, isTable)) : []),
          ...openItem('Open cell in new tab', open),
          ...openItem('Open row in new tab', this.linePath('row', e, colIndex, rowfirst, isTable)),
          ...openItem('Open column in new tab', this.linePath('col', e, colIndex, rowfirst, isTable)),
          ...(inColumn ? [{ label: 'Summary and plots of the column', action: () => this.openSummary(colIndex.get(e.column.getColId())) }] : []),
          ...(canFormat(e.column.getColId()) ? [{ label: 'Number format…', action: () => formatMenu(e.event, e.column.getColId()) }] : []),
          selection.isBlock()
            ? { label: `Copy ${selectionSize()} cells`, hint: 'Ctrl+C', action: copySelection }
            : { label: 'Copy cell', hint: 'Ctrl+C', action: () => copyText(cellText(e), 'Copied the cell') },
          ...changeItems(e),
          ...newVariableItem(e.event, { cells: true, cell: open, row: e.data ? e.rowIndex : null, colId: e.column.getColId() }),
          ...(hasLines && e.data ? [{ label: 'Copy row', action: () => copyValue({ ...t, range: { r0: e.rowIndex, r1: e.rowIndex + 1 }, what: 'the row' }) }] : []),
          ...(hasLines && colIndex.has(e.column.getColId()) ? [{ label: 'Copy column', action: () => copyColumn(e.column.getColId()) }] : []),
          { label: t.view ? 'Copy all rows shown' : 'Copy all', action: () => copyValue(t) },
          { label: t.view ? 'Copy rows shown as Julia code' : 'Copy all as Julia code', action: () => copyValue(t, 'julia') },
          { label: t.view ? 'Export rows shown…' : exportLabel(true), action: () => exportValue(t) },
        ]);
      },
      preventDefaultOnContextMenu: true,
    });
  }

  // Turn AG Grid's sort and filter models into what Julia expects, and remember them so
  // that a grid rebuilt after a change starts with the same sort and filters.
  setView(sortModel, filterModel, colIndex) {
    const sort = (sortModel || []).filter((s) => colIndex.has(s.colId))
      .map((s) => ({ col: colIndex.get(s.colId), desc: s.sort === 'desc' }));
    const filter = Object.entries(filterModel || {}).filter(([id]) => colIndex.has(id))
      .map(([id, model]) => ({ col: colIndex.get(id), model }));
    // Not from a grid that is about to be replaced, as it has the old name of a column.
    if (!this.renamed) this.gridState = { sort: { sortModel: sortModel || [] }, filter: { filterModel: filterModel || {} } };
    const before = JSON.stringify(this.view);
    this.view = sort.length || filter.length ? { sort, filter } : null;
    if (JSON.stringify(this.view) !== before) {
      this.selection.clear();   // other rows are in those places now
      this.loadSummary();
    }
    return this.view;
  }

  // -- Heatmap: numbers colored by their value (see heatmap.js for the colors)

  // What the colors can compare, each with its label.
  heatScales(d) {
    // Different values of a pivot table, such as a sum and a count, aren't compared.
    if (this.pivot) return [['all', new Set(d.columns.map((c) => c.value).filter(Boolean)).size > 1 ? 'Each value' : 'Whole table'], ['row', 'Each row'], ['col', 'Each column']];
    if (d.kind === 'table') return [['col', 'Each column'], ['row', 'Each row'], ['all', 'Whole table']];
    if (d.ndims === 1) return [['all', 'Whole vector']];
    if (!this.slice) return [['all', 'Whole matrix'], ['row', 'Each row'], ['col', 'Each column']];
    return [['all', 'Whole slice'], ['array', 'Whole array, all slices'], ['row', 'Each row'], ['col', 'Each column']];
  }

  heatMenu(e) {
    const mark = (on) => (on ? '✓ ' : '');
    showMenu(below(e.currentTarget), [
      { label: `${mark(!this.heat)}Off`, action: () => this.setHeat(null) },
      ...this.heatScales(this.desc).map(([scale, label]) => ({ label: `${mark(scale === this.heat)}${label}`, focus: scale === this.heat, action: () => this.setHeat(scale) })),
      { label: 'Colors…', action: pickHeatColors },
    ]);
  }

  async setHeat(scale) {
    if (scale === this.heat) return;
    const d = this.desc;
    const cells = scale === 'array' ? d.dims.reduce((a, b) => a * b, 1) : d.nrows * d.ncols;
    // Of a sparse matrix, Julia reads only the values that are stored.
    if (scale && cells > HEAT_WARNING && d.tableview !== 'Stored values') {
      const yes = await confirmDialog(`Color ${formatCount(cells)} cells by their value?`,
        'Julia has to read all of them to find the lowest and highest, which may take a long time. The REPL has to wait for it, and it can\'t be stopped.', 'Show heatmap', false);
      // The tab may show something else by now.
      if (!yes || this.desc !== d || this.closed) return;
    }
    this.heat = scale;
    this.drawHeatButton();
    if (!this.gridApi || this.gridApi.isDestroyed()) return;
    if (scale) this.gridApi.refreshInfiniteCache();
    else this.drawHeat();
  }

  drawHeatButton() {
    this.heatBtn.setAttribute('aria-pressed', String(!!this.heat));
    const scale = this.heat && this.desc && this.heatScales(this.desc).find(([s]) => s === this.heat);
    this.heatBtn.title = scale ? `Numbers are colored by their value. Scale: ${scale[1].toLowerCase()}` : 'Color the numbers by their value';
  }

  drawHeat() {
    if (this.gridApi && !this.gridApi.isDestroyed()) this.gridApi.refreshCells({ force: true, suppressFlash: true });
  }

  heatFailed(message) {
    if (!this.heat) return;   // said already, for other rows
    this.heat = null;
    this.drawHeatButton();
    this.drawHeat();
    toast(`The heatmap can't be shown: ${message}`, true);
  }

  // -- Going to a row and column

  // Ask for a row and column. Julia finds them, as only it has all the keys and knows where the rows of a sorted table are.
  askGoTo() {
    const d = this.desc;
    if (this.goBtn.hidden || !this.gridApi || document.querySelector('dialog[open]')) return;
    const isTable = d.kind === 'table';
    const { r, c } = this.slice || { r: 0, c: 1 };
    const ids = { title: newId(), error: newId(), list: newId() };
    const field = (text, k, first, n, more = {}) => {
      const name = !isTable && d.dimnames && d.dimnames[k];
      const range = `${first}–${first + n - 1}`;
      const hint = isTable && k === c ? `name or ${range}` : !isTable && d.haskeys && d.haskeys[k] ? 'key' : range;
      const input = el('input', { class: 'mono', spellcheck: 'false', autocomplete: 'off', 'aria-describedby': ids.error, ...more });
      input.addEventListener('input', () => { error.textContent = ''; });
      return [input, el('label', {}, name ? `${text} (${name}) ` : `${text} `, el('span', { class: 'muted' }, hint), input)];
    };
    const error = el('p', { id: ids.error, class: 'problem', role: 'alert' });
    // Names to pick from, unless there are too many of them.
    const names = isTable && d.ncols <= 1000 ? el('datalist', { id: ids.list }, ...d.columns.map((col) => el('option', { value: col.name }))) : null;
    const [row, rowLabel] = field('Row', r, isTable ? 1 : d.rowfirst, d.nrows);
    // A vector has only one.
    const [col, colLabel] = isTable || d.ndims > 1 ? field('Column', c, isTable ? 1 : d.colfirst, d.ncols, names ? { list: ids.list } : {}) : [null, null];
    const button = el('button', { class: 'primary' }, 'Go');
    const close = () => { box.close(); box.remove(); };
    const submit = async (e) => {
      e.preventDefault();
      if (button.disabled) return;
      const typed = { row: row.value.trim(), col: col ? col.value.trim() : '' };
      if (!typed.row && !typed.col) { error.textContent = col ? 'Type a row, a column or both.' : 'Type a row.'; row.focus(); return; }
      button.disabled = true;
      error.textContent = '';
      try {
        const at = await this.findCell(typed);
        if (!box.isConnected) return;   // cancelled meanwhile
        close();
        await this.goTo(at, typed);
      } catch (err) {
        if (box.isConnected) { error.textContent = errorText(err.message); (typed.row && !(col && /\bcolumn\b/.test(err.message)) ? row : col).focus(); } else toast(errorText(err.message), true);
      } finally {
        button.disabled = false;
      }
    };
    const box = el('dialog', { class: 'confirm', 'aria-labelledby': ids.title, oncancel: close },
      el('form', { onsubmit: submit }, el('p', { id: ids.title }, `Go to a cell of ${this.title}`), rowLabel, colLabel, names, error,
        el('div', {}, el('button', { type: 'button', onclick: close }, 'Cancel'), button)));
    document.body.append(box);
    box.showModal();
    row.focus();
  }

  findCell(typed) { return request('find_cell', { ...this.ref, path: this.gridPath(), ...typed, ...(this.view || {}) }); }

  // Show the cell at `at`, as Julia found it, and give it the focus. If only its row or column is given, the other stays as it is.
  async goTo(at, typed) {
    const isOpen = () => !this.closed && this.gridApi && !this.gridApi.isDestroyed();
    if (!isOpen()) return;
    const cell = this.gridApi.getFocusedCell();
    let row = at.row ?? (cell ? cell.rowIndex : Math.max(0, this.gridApi.getFirstDisplayedRowIndex()));
    const turned = at.col !== null && (at.col < this.colStart || at.col >= this.colStart + COLUMN_PAGE);
    if (turned) {
      const view = JSON.stringify(this.view);
      this.colStart = Math.floor(at.col / COLUMN_PAGE) * COLUMN_PAGE;
      this.clear();
      this.renderGrid(this.desc);
      await this.rowsLoaded();
      // Another page doesn't keep the sorting and filters by columns that aren't on it, so the row is elsewhere.
      if (at.row !== null && JSON.stringify(this.view) !== view) row = (await this.findCell(typed)).row;
    } else if (this.gridApi.getDisplayedRowCount() <= row) await this.rowsLoaded();   // the grid doesn't know yet how many there are
    if (!isOpen()) return;
    const api = this.gridApi;
    row = Math.min(row, api.getDisplayedRowCount() - 1);
    if (row < 0) return;
    const ids = this.selection.columns();
    const field = `c${at.col}`;
    const id = at.col !== null ? ids.find((i) => api.getColumnDef(i).field === field)
      : cell && ids.includes(cell.column.getColId()) ? cell.column.getColId() : ids[0];
    if (!id) return;   // the variable is something else by now
    this.selection.clear();
    api.ensureIndexVisible(row, at.row === null ? null : 'middle');
    if (at.col !== null) api.ensureColumnVisible(id);
    api.setFocusedCell(row, id);
  }

  // Wait until the grid has loaded some rows.
  rowsLoaded() {
    return new Promise((resolve) => { this.onRows = () => { this.onRows = null; resolve(); }; });
  }

  // -- Column summary: statistics and quick plots beside the grid

  // The summarized column may have moved, if the table gained columns, or gone.
  findSummaryColumn(d) {
    const s = this.summary;
    if (d.kind === 'table') s.col = d.columns.findIndex((c) => c.name === s.name);
    return isGridKind(d.kind) && s.col >= 0 && s.col < d.ncols;
  }

  toggleSummary() {
    if (this.summary) { this.closeSummary(); return; }
    const cell = this.gridApi.getFocusedCell();
    const field = cell && cell.column.getColDef().field;   // 'c' and the column index
    this.openSummary(field && field !== '_r' ? Number(field.slice(1)) : this.colStart);
  }

  openSummary(col) {
    const d = this.desc;
    const name = d.kind === 'table' ? d.columns[col].name : null;
    const old = this.summary;
    // Keep showing the same column's last summary until the new one arrives.
    this.summary = { col, name, data: old && old.name === name && (name !== null || old.col === col) ? old.data : null };
    this.summaryBtn.setAttribute('aria-expanded', 'true');
    if (!this.panel || !this.panel.isConnected) {
      this.panel = el('aside', { class: 'summary', 'aria-label': 'Column summary' });
      this.gridRow.append(this.panel);
      this.panel.append(el('p', { class: 'muted' }, 'Calculating…'));
      this.drawSummary();
    }
    this.loadSummary();
  }

  closeSummary() {
    const focused = this.panel && this.panel.contains(document.activeElement);
    this.summary = null;
    this.summaryBtn.setAttribute('aria-expanded', 'false');
    if (focused) this.summaryBtn.focus();
    if (this.panel) this.panel.remove();
    this.panel = null;
    hideChartTip();
  }

  async loadSummary() {
    const s = this.summary;
    if (!s || !this.panel) return;
    const turn = this.summaryTurn = (this.summaryTurn || 0) + 1;
    let data;
    try {
      data = await this.ask('summary', { ...this.ref, path: this.gridPath(), col: s.col, ...(this.view || {}) });
    } catch (err) {
      if (err.busy) this.stale = true;
      data = { error: err.busy ? 'Julia is running a command. The summary updates when it finishes.' : errorText(err.message) };
    }
    if (turn !== this.summaryTurn || !this.summary) return;   // a newer request is on its way
    s.data = data;
    this.drawSummary();
  }

  drawSummary() {
    const s = this.summary;
    if (!s || !s.data || !this.panel) return;
    const d = this.desc, r = s.data;
    const isTable = d.kind === 'table';
    const col = isTable ? d.columns[s.col] : d;
    const title = isTable ? col.name : d.ndims === 1 ? this.title : `Column ${this.colKeys[s.col] ?? d.colfirst + s.col}`;
    hideChartTip();
    const scroll = this.panel.scrollTop, focused = this.panel.contains(document.activeElement);
    // The tables that are open stay open.
    const open = [...this.panel.querySelectorAll('details[open]')].map((n) => n.dataset.table);
    this.panel.replaceChildren(el('header', {}, el('h2', {}, title), el('span', { class: 'muted' }, col.eltype),
      el('button', { title: 'Close the summary', 'aria-label': 'Close the summary', onclick: () => this.closeSummary() }, '×')));
    if (focused) this.panel.querySelector('header button').focus();
    if (r.error) { this.panel.append(el('p', { class: 'muted' }, r.error)); return; }
    if (r.rows !== d.nrows) this.panel.append(el('p', { class: 'muted' }, `Of the ${formatCount(r.rows)} rows that pass the filters.`));
    if (r.sampled) this.panel.append(el('p', { class: 'muted' }, `Estimated from ${formatCount(r.sampled)} evenly spaced rows.`));

    const fmt = this.formats.get(isTable ? 'col:' + col.name : '*');
    const num = (v, isFloat = true) => (r.kind === 'number' ? formatAs(fmt, v, isFloat) : String(v));
    const table = el('table');
    const row = (label, text, full) => table.append(el('tr', {}, el('th', { scope: 'row' }, label), el('td', full ? { title: full } : {}, text)));
    const stat = (label, key, isFloat) => { if (r[key] != null) row(label, num(r[key], isFloat), fullValue(r[key], isFloat)); };
    row('Rows', formatCount(r.rows));
    row('Missing', formatCount(r.missing));
    if (r.nonfinite) row('NaN or infinite', formatCount(r.nonfinite));
    if (r.distinct != null) row('Distinct', formatCount(r.distinct));
    stat('Mean', 'mean');
    stat('Std. deviation', 'std');
    stat('Minimum', 'min', col.float);
    stat('25%', 'q1');
    stat('Median', 'median');
    stat('75%', 'q3');
    stat('Maximum', 'max', col.float);
    this.panel.append(table);
    if (r.pattern) this.panel.append(el('h3', {}, r.pattern.shares ? 'Where the whole matrix is true' : 'Stored values of the whole matrix'), patternChart(r.pattern), patternTable(r.pattern));
    if (r.levels) this.panel.append(el('p', {}, `${formatCount(r.nlevels)} levels, in order: ${r.levels.join(', ')}${r.nlevels > r.levels.length ? ', …' : ''}`));

    if (r.histogram) {
      const label = (e) => (r.kind === 'number' ? num(e, col.float) : e.replace('T00:00:00', ''));
      this.panel.append(el('h3', {}, 'Distribution'), histogramChart(r.histogram, label), histogramTable(r.histogram, label));
    }
    if (r.line && r.line.filter((p) => p[1] != null).length > 1) {
      this.panel.append(el('h3', {}, 'Values in row order'), lineChart(r.line, r.rows, num, this.view ? 'position' : 'row'), lineTable(r.line, num, this.view ? 'Position' : 'Row'));
      if (r.linegroup > 1) this.panel.append(el('p', { class: 'muted' }, `The smallest and largest of every ${formatCount(r.linegroup)} rows.`));
    }
    if (r.top) this.panel.append(el('h3', {}, r.distinct > r.top.length ? 'Most common values' : 'Values'), barChart(r));
    else if (r.kind === 'category') this.panel.append(el('p', { class: 'muted' }, 'Every value is different.'));
    for (const n of this.panel.querySelectorAll('details')) n.open = open.includes(n.dataset.table);
    this.panel.scrollTop = scroll;
  }

  toggleDocs() {
    if (this.docs) { this.closeDocs(); return; }
    this.docsShown = null;
    this.docs = el('aside', { class: 'docs', 'aria-label': 'Documentation' },
      el('header', {}, el('h2', {}, 'Documentation'),
        el('button', { title: 'Close the documentation', 'aria-label': 'Close the documentation', onclick: () => this.closeDocs() }, '×')),
      el('div', { class: 'docstrings' }, el('p', { class: 'muted' }, 'Loading…')));
    this.row.append(this.docs);
    this.docsBtn.setAttribute('aria-expanded', 'true');
    this.loadDocs();
  }

  closeDocs() {
    const focused = this.docs.contains(document.activeElement);
    this.docs.remove();
    this.docs = null;
    this.docsBtn.setAttribute('aria-expanded', 'false');
    if (focused) this.docsBtn.focus();
  }

  // Also each time the tab loads, as the variable may have another type by then.
  async loadDocs() {
    const pane = this.docs;
    if (!pane) return;
    const turn = this.docsTurn = (this.docsTurn || 0) + 1;
    let docs, error;
    try {
      docs = await request('docs', { ...this.ref, path: this.rootPath });
    } catch (err) {
      if (this.docsShown) return;   // keep what is there
      error = err.busy ? 'Julia is running a command. The documentation loads when it finishes.' : errorText(err.message);
      if (err.busy) this.stale = true;
    }
    if (turn !== this.docsTurn || pane !== this.docs) return;
    const box = pane.querySelector('.docstrings');
    if (error) { box.replaceChildren(el('p', { class: 'muted' }, error)); return; }
    const shown = JSON.stringify(docs);
    if (shown === this.docsShown) return;   // so that it stays scrolled where it is
    this.docsShown = shown;
    box.replaceChildren(...docs.map((d) => el('section', {}, el('h3', {}, d.title),
      ...(d.html == null ? [el('pre', {}, d.text)] : docNodes(new DOMParser().parseFromString(d.html, 'text/html').body)))));
    pane.scrollTop = 0;
  }

  columnPager(d, c0, c1) {
    const ncols = d.ncols;
    const label = (j) => (d.kind === 'table' ? j + 1 : d.colfirst + j);
    const go = (start) => {
      this.colStart = Math.max(0, Math.min(start, Math.floor((ncols - 1) / COLUMN_PAGE) * COLUMN_PAGE));
      keepFocus(this.content, () => { this.clear(); this.renderGrid(this.desc); });
    };
    const input = el('input', { 'data-focus': 'column', type: 'number', min: String(label(0)), max: String(label(ncols - 1)), 'aria-label': 'Go to column', placeholder: 'column' });
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        const j = parseInt(input.value, 10);
        if (!Number.isNaN(j)) go(Math.floor((j - (d.kind === 'table' ? 1 : d.colfirst)) / COLUMN_PAGE) * COLUMN_PAGE);
      }
    });
    const prev = el('button', { title: 'Previous columns', 'aria-label': 'Previous columns', 'data-focus': 'prev', onclick: () => go(c0 - COLUMN_PAGE) }, '◀');
    const next = el('button', { title: 'Next columns', 'aria-label': 'Next columns', 'data-focus': 'next', onclick: () => go(c0 + COLUMN_PAGE) }, '▶');
    if (c0 === 0) prev.disabled = true;
    if (c1 >= ncols) next.disabled = true;
    return el('div', { class: 'colpager' }, prev, next,
      el('span', { role: 'status' }, `Columns ${label(c0)}–${label(c1 - 1)} of ${ncols}`), input);
  }

  // Reading the rows of a database cursor uses them up, and going through an iterator can also run any code,
  // so that is left to the user.
  renderReadRows(d) {
    if (!d.readsonce && !d.iterator) return;
    const what = d.iterator ? 'elements' : 'rows';
    const button = el('button', { onclick: async () => {
      button.disabled = true;
      try {
        const path = this.path, title = this.title;
        await request('read_rows', { ...this.ref, path });
        openTab(this.ref, [...path, { read: true }], `${title} ${what}`);
      } catch (err) {
        toast(errorText(err.message), true);
      } finally {
        button.disabled = false;
      }
    } }, `Read ${what}`);
    this.content.append(el('div', { class: 'readrows' }, button,
      el('span', { class: 'muted' }, d.iterator
        ? 'Reading the elements runs the code that makes them. Some iterators can be read only once, which would leave none for your code.'
        : 'This table may allow its rows to be read only once. Reading them here can leave none for your code.')));
  }

  renderTree(d) {
    this.renderReadRows(d);
    if (d.text) {
      const details = el('details', { class: 'repr' }, el('summary', {}, 'Printed value'));
      const pre = el('pre');
      pre.textContent = d.text;
      details.append(pre);
      this.content.append(details);
    }
    // After a refresh the focus goes back to the entry that had it.
    const refocus = this.treeFocused;
    const tree = this.tree = el('div', { class: 'tree' });
    tree.append(this.treeList(d, this.path, this.title, true));
    tree.addEventListener('focusin', (e) => {
      const item = e.target.closest('[role="treeitem"]');
      if (!item) return;
      this.treeEntry = item.dataset.entry;
      this.updateTree();
    });
    tree.addEventListener('keydown', (e) => this.treeKeydown(e));
    this.content.append(tree);
    this.treeFocused = refocus;
    this.openEntries.clear();   // what is opened from here on is read then
    this.updateTree();
  }

  // The Tab key gets to one entry of the tree, the last that had the focus, and the arrow keys to
  // the others.
  updateTree() {
    const items = [...this.tree.querySelectorAll('[role="treeitem"]')];
    const known = items.find((n) => n.dataset.entry === this.treeEntry);
    for (const n of items) n.tabIndex = n === (known || items[0]) ? 0 : -1;
    if (known && this.treeFocused && document.activeElement === document.body) known.focus({ preventScroll: true });
    if (known) this.treeFocused = false;
  }

  treeKeydown(e) {
    const item = e.target;
    if (item.getAttribute('role') !== 'treeitem' || e.ctrlKey || e.metaKey || e.altKey || e.shiftKey) return;
    const items = [...this.tree.querySelectorAll('[role="treeitem"]')];
    const i = items.indexOf(item), open = item.getAttribute('aria-expanded');
    const parent = item.parentElement.closest('[role="treeitem"]');
    const go = (to) => {
      if (!to) return;
      to.focus({ preventScroll: true });
      to.querySelector('.node').scrollIntoView({ block: 'nearest' });   // not all that is inside it
    };
    const twisty = item.querySelector('.twisty');
    const keys = {
      ArrowDown: () => go(items[i + 1]),
      ArrowUp: () => go(items[i - 1]),
      Home: () => go(items[0]),
      End: () => go(items[items.length - 1]),
      ArrowRight: () => { if (open === 'false') twisty.click(); else if (open === 'true') go(item.querySelector('[role="treeitem"]')); },
      ArrowLeft: () => { if (open === 'true') twisty.click(); else go(parent); },
      ' ': () => { if (open) twisty.click(); },
      Enter: () => item.querySelector('.node').dispatchEvent(new MouseEvent('dblclick')),
      F2: () => item.editField?.(),
    };
    if (!Object.hasOwn(keys, e.key)) return;
    e.preventDefault();
    keys[e.key]();
  }

  pageStart(path) { return this.pages.get(JSON.stringify(path)) || 0; }

  // The entries of one value: a page of them, with a pager above and below if there are
  // more.
  treeList(d, path, title, top = false) {
    const list = el('div', { class: 'treelist' });
    let latest = 0;
    const show = (data) => {
      this.pages.set(JSON.stringify(path), data.from);
      // The pagers of the top entries are outside of the tree, which may hold only entries.
      const ul = el('ul', top ? { role: 'tree', 'aria-label': `Contents of ${title}` } : { role: 'group' });
      data.children.forEach((child, k) => ul.append(this.treeNode(child, path, title, data.from + k, data.total)));
      const paged = data.total > data.pagesize;
      list.replaceChildren(...(paged ? [this.treePager(data, go), ul, this.treePager(data, go)] : [ul]));
    };
    const go = async (from) => {
      const turn = ++latest;
      try {
        const data = await request('children', { ...this.ref, path, from });
        if (turn !== latest || !list.isConnected) return;
        const focused = list.contains(document.activeElement);
        show(data);
        this.updateTree();
        list.scrollIntoView({ block: 'start' });
        if (focused) list.querySelector('[role="treeitem"]')?.focus({ preventScroll: true });
      } catch (err) {
        toast(errorText(err.message), true);
      }
    };
    show(d);
    return list;
  }

  treePager(d, go) {
    const last = d.from + d.children.length;
    const input = el('input', { type: 'number', min: '1', max: String(d.total), 'aria-label': 'Go to entry', placeholder: 'entry' });
    input.addEventListener('keydown', (e) => {
      const n = parseInt(input.value, 10);
      if (e.key === 'Enter' && !Number.isNaN(n)) go(Math.max(0, n - 1));
    });
    const prev = el('button', { title: 'Previous entries', 'aria-label': 'Previous entries', onclick: () => go(d.from - d.pagesize) }, '◀');
    const next = el('button', { title: 'Next entries', 'aria-label': 'Next entries', onclick: () => go(last) }, '▶');
    prev.disabled = d.from === 0;
    next.disabled = last >= d.total;
    return el('div', { class: 'colpager' }, prev, next, el('span', {}, `Entries ${d.from + 1}–${last} of ${d.total}`), input);
  }

  // `at` is its place among the `total` entries of its parent, from 0.
  treeNode(child, parentPath, parentTitle, at, total) {
    const type = child.type + (child.size ? ` (${child.size})` : '');
    const id = newId();
    const li = el('li', {
      role: 'treeitem', tabindex: '-1', 'data-entry': JSON.stringify([parentPath, at]),
      'aria-labelledby': id,   // not what is inside it
      'aria-posinset': String(at + 1), 'aria-setsize': String(total),   // there may be more than on this page
    });
    const path = child.step ? [...parentPath, child.step] : null;
    const title = child.step ? childTitle(parentTitle, child) : parentTitle;
    const editable = path && child.editable && !READONLY;
    const twisty = el('span', { class: 'twisty', 'aria-hidden': 'true' }, child.expandable ? '▸' : '');
    const row = el('div', { id, class: 'node', title: path ? `Double-click to open in a tab${editable ? ', F2 to edit' : ''}` : '' },
      twisty,
      el('span', { class: 'key' }, child.label), ' ',
      el('span', { class: 'val' }, el('span', { class: 't' }, type), ' ', child.preview));
    li.append(row);
    if (child.expandable && path) li.setAttribute('aria-expanded', 'false');
    if (editable) li.editField = () => this.editField(li, path, title);
    let expanded = false, sub = null;
    const pathKey = path ? JSON.stringify(path) : null;
    const toggle = async () => {
      if (!child.expandable || !path) return;
      expanded = !expanded;
      twisty.textContent = expanded ? '▾' : '▸';
      li.setAttribute('aria-expanded', String(expanded));
      if (expanded) this.expanded.add(pathKey);
      else this.expanded.delete(pathKey);
      if (!expanded) { if (sub) sub.remove(); sub = null; return; }
      const ready = this.openEntries.get(pathKey);
      if (ready && ready.from === this.pageStart(path)) {
        sub = this.treeList(ready.data, path, title);
        li.append(sub);
        return;
      }
      try {
        const data = await this.ask('children', { ...this.ref, path, from: this.pageStart(path) });
        if (!expanded || !this.tree || !this.tree.contains(li)) return;
        sub = this.treeList(data, path, title);
        li.append(sub);
        this.updateTree();
      } catch (err) {
        if (err.busy) this.stale = true;
        sub = el('div', { class: 'error' }, errorText(err.message));
        li.append(sub);
      }
    };
    twisty.addEventListener('click', toggle);
    row.addEventListener('dblclick', () => { if (path) openTab(this.ref, path, title); });
    row.addEventListener('contextmenu', (e) => {
      if (!path) return;
      const t = { ref: this.ref, path, title };
      showMenu(e, [
        { label: 'Open', action: () => openTab(this.ref, path, title) },
        ...(editable ? [{ label: 'Edit value', hint: 'F2', action: li.editField }] : []),
        { label: 'Copy', action: () => copyValue(t) },
        { label: 'Copy as Julia code', action: () => copyValue(t, 'julia') },
        { label: exportLabel(child.tabular), action: () => exportValue(t) },
      ]);
    });
    if (pathKey && child.expandable && this.expanded.has(pathKey)) {
      this.expanded.delete(pathKey);   // toggle() adds it back
      toggle();
    }
    return li;
  }

  destroy() {
    this.closed = true;
    this.clear();
    this.button.remove();
    this.body.remove();
  }
}

// ---------------------------------------------------------------------------
// Quick plots, drawn as SVG. Each shows one series, so none needs a legend.

const CHART = { width: 290, height: 130, top: 8, bottom: 20 };

function svgEl(tag, attrs = {}, text) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  if (text != null) node.textContent = text;
  return node;
}

function formatCount(n) { return n.toLocaleString('en-US'); }

// Two to five round numbers from at most `lo` to at least `hi`.
function niceTicks(lo, hi, whole = false) {
  if (lo === hi) { const pad = Math.abs(lo) / 10 || 1; lo -= pad; hi += pad; }
  const raw = (hi - lo) / 3;
  const p = 10 ** Math.floor(Math.log10(raw));
  let step = p * [1, 2, 5, 10].find((m) => m * p >= raw * 0.999);
  if (whole) step = Math.max(1, step);
  const ticks = [];
  for (let k = Math.floor(lo / step); ; k++) {
    ticks.push(Number((k * step).toPrecision(12)));
    if (k * step >= hi || ticks.length > 8) return ticks;
  }
}

// An empty chart with horizontal gridlines at `ticks`, and its scales.
function chartFrame(ticks, format, label) {
  const { width, height, top, bottom } = CHART;
  const texts = ticks.map(format);
  const left = Math.min(110, Math.max(...texts.map((t) => t.length)) * 6.4 + 8);
  const lo = ticks[0], hi = ticks[ticks.length - 1];
  const y = (v) => top + (height - top - bottom) * (1 - (v - lo) / (hi - lo));
  const svg = svgEl('svg', { viewBox: `0 0 ${width} ${height}`, role: 'img', 'aria-label': label });
  ticks.forEach((t, k) => {
    svg.append(svgEl('line', { class: 'gridline', x1: left, x2: width, y1: y(t), y2: y(t) }));
    svg.append(svgEl('text', { x: left - 6, y: y(t) + 4, 'text-anchor': 'end' }, texts[k]));
  });
  return { svg, left, right: width, y, base: height - bottom };
}

function axisEnds(f, first, last) {
  f.svg.append(svgEl('text', { x: f.left, y: CHART.height - 4 }, first));
  f.svg.append(svgEl('text', { x: f.right, y: CHART.height - 4, 'text-anchor': 'end' }, last));
}

function binLabel(h, k, label) {
  const a = label(h.edges[k]), b = label(h.last ? h.last[k] : h.edges[k + 1]);
  return a === b ? a : `${a} to ${b}`;
}

function histogramChart(h, label) {
  const n = h.counts.length;
  const ticks = niceTicks(0, Math.max(...h.counts), true);
  const f = chartFrame(ticks, (t) => (t >= 10000 ? formatAs('metric', t, false) : formatCount(t)), `Histogram with ${n} bins`);
  const band = (f.right - f.left) / n;
  const w = Math.min(band - 2, n === 1 ? 24 : Infinity);
  h.counts.forEach((c, k) => {
    const x = f.left + k * band + (band - w) / 2, y = f.y(c), r = Math.min(4, w / 2, f.base - y);
    const hit = svgEl('rect', { class: 'hit', x: f.left + k * band, y: CHART.top, width: band, height: f.base - CHART.top });
    hit.addEventListener('pointermove', (e) => showChartTip(e, `${formatCount(c)} ${c === 1 ? 'value' : 'values'}`, binLabel(h, k, label)));
    hit.addEventListener('pointerleave', hideChartTip);
    f.svg.append(hit);
    if (c) f.svg.append(svgEl('path', { class: 'mark', 'pointer-events': 'none', d: `M${x},${f.base}V${y + r}q0,${-r} ${r},${-r}h${w - 2 * r}q${r},0 ${r},${r}V${f.base}z` }));
  });
  const first = label(h.edges[0]), last = label(h.last ? h.last[n - 1] : h.edges[n]);
  axisEnds(f, first, first === last ? '' : last);
  return f.svg;
}

function histogramTable(h, label) {
  const table = el('table');
  h.counts.forEach((c, k) => table.append(el('tr', {}, el('th', { scope: 'row' }, binLabel(h, k, label)), el('td', {}, formatCount(c)))));
  return chartTable('Counts as a table', table);
}

// The data of a chart as a table, for those who can't see it or point at it.
function chartTable(title, table) { return el('details', { 'data-table': title }, el('summary', {}, title), table); }

function headerRow(...names) { return el('tr', {}, ...names.map((name) => el('th', { scope: 'col' }, name))); }

function lineTable(points, num, unit) {
  const table = el('table', {}, headerRow(unit, 'Value'));
  for (const [row, value] of points) table.append(el('tr', {}, el('th', { scope: 'row' }, formatCount(row)), el('td', {}, value == null ? 'none' : num(value))));
  return chartTable('Line as a table', table);
}

function lineChart(points, rows, num, unit) {
  const drawn = points.filter((p) => p[1] != null);
  const values = drawn.map((p) => p[1]);
  const lo = Math.min(...values), hi = Math.max(...values);
  const f = chartFrame(niceTicks(lo, hi), (t) => num(t), `Line of ${drawn.length} values in row order, from ${num(lo)} to ${num(hi)}`);
  const left = f.left + 4, right = f.right - 5;
  const x = (i) => left + (right - left) * (i - 1) / (rows - 1);
  let path = '';
  points.forEach((p, k) => {
    if (p[1] == null) return;
    const start = k === 0 || points[k - 1][1] == null;
    path += `${start ? 'M' : 'L'}${x(p[0]).toFixed(2)},${f.y(p[1]).toFixed(2)}`;
    // A value between two missing ones is a line of no length, which its round ends show.
    if (start && (k === points.length - 1 || points[k + 1][1] == null)) path += 'h0';
  });
  f.svg.append(svgEl('path', { class: 'line', d: path }));
  axisEnds(f, '1', formatCount(rows));
  const cross = svgEl('line', { class: 'crosshair', y1: CHART.top, y2: f.base, visibility: 'hidden' });
  const dot = svgEl('circle', { class: 'dot', r: 4, visibility: 'hidden' });
  const hit = svgEl('rect', { class: 'hit', x: f.left, y: 0, width: f.right - f.left, height: f.base });
  hit.addEventListener('pointermove', (e) => {
    const box = f.svg.getBoundingClientRect();
    const at = (e.clientX - box.left) * CHART.width / box.width;
    const p = drawn.reduce((a, b) => (Math.abs(x(b[0]) - at) < Math.abs(x(a[0]) - at) ? b : a));
    cross.setAttribute('x1', x(p[0]));
    cross.setAttribute('x2', x(p[0]));
    dot.setAttribute('cx', x(p[0]));
    dot.setAttribute('cy', f.y(p[1]));
    for (const m of [cross, dot]) m.setAttribute('visibility', 'visible');
    showChartTip(e, num(p[1]), `${unit} ${formatCount(p[0])}`);
  });
  hit.addEventListener('pointerleave', () => {
    for (const m of [cross, dot]) m.setAttribute('visibility', 'hidden');
    hideChartTip();
  });
  f.svg.append(cross, dot, hit);
  return f.svg;
}

// Where a sparse matrix has values, or one of `Bool` is true: a cell for each block of rows and
// columns, darker for more. A sparse one has `counts`, and the other `shares` of its blocks.
function patternChart({ counts, shares, nrows, ncols }) {
  const cells = shares || counts, h = cells.length, w = cells[0].length;
  const most = shares ? 1 : Math.max(1, ...counts.map((r) => Math.max(...r)));
  const opacity = (c) => (shares ? 0.1 + 0.9 * c : 0.35 + 0.65 * Math.sqrt(c / most));
  const width = CHART.width, height = Math.max(40, Math.min(width * 1.2, width * nrows / ncols));
  const svg = svgEl('svg', { class: 'pattern', viewBox: `0 0 ${width} ${height}`, role: 'img', 'aria-label': `Where ${shares ? 'the true values' : 'the values'} of a ${nrows} by ${ncols} matrix are` });
  const frame = svgEl('rect', { class: 'hit frame', x: 0.5, y: 0.5, width: width - 1, height: height - 1 });
  svg.append(frame);
  cells.forEach((r, i) => r.forEach((c, j) => {
    if (c) svg.append(svgEl('rect', { class: 'mark', 'pointer-events': 'none', x: j * width / w, y: i * height / h, width: Math.max(1.5, width / w), height: Math.max(1.5, height / h), opacity: opacity(c) }));
  }));
  const span = (k, m, n) => { const [a, b] = blockOf(k, m, n); return a === b ? formatCount(a) : `${formatCount(a)}–${formatCount(b)}`; };
  frame.addEventListener('pointermove', (e) => {
    const box = svg.getBoundingClientRect();
    const i = Math.max(0, Math.min(h - 1, Math.floor((e.clientY - box.top) / box.height * h)));
    const j = Math.max(0, Math.min(w - 1, Math.floor((e.clientX - box.left) / box.width * w)));
    const c = cells[i][j];
    showChartTip(e, !shares ? `${formatCount(c)} stored` : nrows === h && ncols === w ? String(c === 1) : `${(100 * c).toFixed(c > 0 && c < 0.1 ? 1 : 0)}% true`, `${nrows === h ? 'row' : 'rows'} ${span(i, h, nrows)}, ${ncols === w ? 'column' : 'columns'} ${span(j, w, ncols)}`);
  });
  frame.addEventListener('pointerleave', hideChartTip);
  return svg;
}

// The first and last row or column of block `k` of `m`, as Julia divided `n` of them.
function blockOf(k, m, n) { return [Math.ceil(k * n / m) + 1, Math.ceil((k + 1) * n / m)]; }

// What a pattern has in each block of rows. All of its cells would be thousands of numbers.
function patternTable({ counts, shares, nrows, ncols }) {
  const table = el('table', {}, headerRow('Rows', shares ? 'True' : 'Stored'));
  (shares || counts).forEach((cells, i) => {
    const [a, b] = blockOf(i, (shares || counts).length, nrows);
    // The blocks of columns may differ in width by one.
    const total = cells.reduce((sum, c, j) => { const [p, q] = blockOf(j, cells.length, ncols); return sum + (shares ? c * (q - p + 1) / ncols : c); }, 0);
    table.append(el('tr', {}, el('th', { scope: 'row' }, a === b ? formatCount(a) : `${formatCount(a)}–${formatCount(b)}`),
      el('td', {}, shares ? `${(100 * total).toFixed(1)}%` : formatCount(total))));
  });
  return chartTable('Rows as a table', table);
}

function barChart(r) {
  const most = r.top[0].count;
  const bars = el('div', { class: 'bars' });
  let rest = (r.sampled || r.rows) - r.missing;
  const total = rest;
  for (const { value, count } of r.top) {
    rest -= count;
    const bar = el('div', { class: 'bar' });
    bar.style.width = `${100 * count / most}%`;
    const label = value === '' ? '(empty text)' : value;
    const cells = [el('span', { class: 'label', title: label }, label), el('div', {}, bar), el('span', { class: 'count' }, formatCount(count), el('span', { class: 'offscreen' }, ` (${(100 * count / total).toFixed(1)}%)`))];
    for (const c of cells) {
      c.addEventListener('pointermove', (e) => showChartTip(e, `${formatCount(count)} (${(100 * count / total).toFixed(1)}%)`, label));
      c.addEventListener('pointerleave', hideChartTip);
    }
    bars.append(...cells);
  }
  if (!rest) return bars;
  const others = r.distinct - r.top.length;
  return el('div', {}, bars, el('p', { class: 'muted' }, `${formatCount(others)} other ${others === 1 ? 'value' : 'values'}: ${formatCount(rest)} rows`));
}

let chartTip = null;

function showChartTip(e, value, label) {
  if (!chartTip) document.body.append(chartTip = el('div', { class: 'charttip', 'aria-hidden': 'true' }));
  chartTip.replaceChildren(el('b', {}, value), el('span', {}, label));
  chartTip.hidden = false;
  const box = chartTip.getBoundingClientRect();
  chartTip.style.left = `${Math.max(4, Math.min(e.clientX + 12, innerWidth - box.width - 4))}px`;
  chartTip.style.top = `${Math.max(4, e.clientY - box.height - 10)}px`;
}

function hideChartTip() { if (chartTip) chartTip.hidden = true; }

// The name of a dimension of an array, or its number if it has none.
function dimName(d, k, word = 'dim') { return (d.dimnames && d.dimnames[k]) ?? `${word} ${k + 1}`; }

function sameDescription(a, b) {
  const strip = (d) => JSON.stringify({ ...d, version: 0 });
  return strip(a) === strip(b);
}

function childTitle(parentTitle, child) {
  if (child.step.f !== undefined) return `${parentTitle}.${child.label}`;
  if (child.step.e !== undefined) return `${parentTitle} ∋ ${child.preview}`;
  if (child.step.k !== undefined) return `${parentTitle}[${child.label}]`;
  return /^\d+$/.test(child.label) ? `${parentTitle}[${child.label}]` : `${parentTitle}.${child.label}`;
}

// ---------------------------------------------------------------------------
// Copying and exporting
//
// Julia writes the text: tab-separated for vectors, matrices and tables, which pastes
// into spreadsheet cells, and the printed value for everything else. An export is a
// download of a CSV or text file; in the window, Electron asks where to save it.

function isCopyKey(ev, shift = false) {
  return (ev.ctrlKey || ev.metaKey) && !ev.altKey && ev.shiftKey === shift && ev.key.toLowerCase() === 'c';
}

function varTarget(name) { return { ref: varRef(name), path: [], title: name, view: null }; }

function isGridKind(kind) { return kind === 'grid' || kind === 'table'; }

function exportLabel(tabular) { return tabular ? 'Export as CSV…' : 'Export as text…'; }

function dataUrl(t, mode, extra = {}) {
  const q = new URLSearchParams({ token: TOKEN, ...t.ref, path: JSON.stringify(t.path), title: t.title, mode, ...extra });
  if (t.view) {
    q.set('sort', JSON.stringify(t.view.sort));
    q.set('filter', JSON.stringify(t.view.filter));
  }
  if (t.range) q.set('range', JSON.stringify(t.range));
  return `/data?${q}`;
}

// `mode` is 'copy' for values and text, or 'julia' for code that rebuilds the value.
async function copyValue(t, mode = 'copy') {
  const done = working(`Copying ${t.title}…`);
  try {
    const res = await fetch(dataUrl(t, mode));
    if (res.ok && res.headers.get('Content-Type') === 'image/png') {
      if (!navigator.clipboard) throw new Error('The browser only copies images on the computer that Julia runs on. Export it instead.');
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': await res.blob() })]);
      toast(`Copied ${t.title} as an image`);
      return;
    }
    const text = await res.text();
    if (!res.ok) throw new Error(text);
    const what = t.range ? t.what || 'the selected cells' : mode === 'julia' ? `${t.title} as Julia code` : t.title;
    await copyText(text, `Copied ${what}${t.view && !t.range ? ', as sorted and filtered' : ''}`);
  } catch (err) {
    toast(errorText(err.message), true);
  } finally {
    done();
  }
}

async function copyText(text, message) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    // The async clipboard needs the page to have focus; the old way doesn't.
    const focused = document.activeElement;
    const area = el('textarea', { class: 'offscreen', 'aria-hidden': 'true' });
    area.value = text;
    document.body.append(area);
    area.select();
    const ok = document.execCommand('copy');
    area.remove();
    if (focused) focused.focus();
    if (!ok) { toast("Couldn't write to the clipboard", true); return; }
  }
  if (message) toast(message);
}

async function exportValue(t) {
  try {
    const info = await request('export_info', { ...t.ref, path: t.path, title: t.title });
    const a = el('a', { href: dataUrl(t, 'export', { dir: info.dir }), download: info.filename });
    document.body.append(a);
    a.click();
    a.remove();
  } catch (err) {
    toast(err.gone ? `${t.title} no longer exists` : errorText(err.message), true);
  }
}

// ---------------------------------------------------------------------------
// Saving to and loading from JLD2 files
//
// Julia writes the file to a temporary folder, and the page downloads it, as for an export.
// A file to load is uploaded.

async function postFile(address, params, body) {
  const res = await fetch(`${address}?${new URLSearchParams({ token: TOKEN, ...params })}`, { method: 'POST', body });
  const data = await res.json();
  if (!res.ok && !data.existing) throw new Error(data.error);
  return data;
}

function countVariables(n) { return `${formatCount(n)} variable${n === 1 ? '' : 's'}`; }

function listNames(names) {
  return names.slice(0, 8).join(', ') + (names.length > 8 ? ` and ${formatCount(names.length - 8)} more` : '');
}

function skippedText(skipped) {
  const lines = skipped.slice(0, 5).map((s) => `${s.name}: ${s.reason}`);
  if (skipped.length > 5) lines.push(`and ${formatCount(skipped.length - 5)} more`);
  return lines.join('\n');
}

let saving = false;

// Save the variables called `names`, or all that are listed.
async function saveVariables(names = null, scope = shownScope) {
  if (saving) return;   // Julia keeps only the last file, so a second save would drop the first
  saving = true;
  const button = document.getElementById('save');
  button.disabled = true;
  // The first save of a type is slow, as Julia compiles the code that writes it.
  const done = working(!names ? 'Saving the variables…' : `Saving ${names.length === 1 ? names[0] : countVariables(names.length)}…`);
  try {
    const info = await postFile('/save', { scope }, names ? JSON.stringify(names) : '');
    const q = new URLSearchParams({ token: TOKEN, id: info.id, filename: info.filename, dir: info.dir });
    const a = el('a', { href: `/saved?${q}`, download: info.filename });
    document.body.append(a);
    a.click();
    a.remove();
    const lines = [];
    if (info.skipped.length) lines.push(`The file has ${countVariables(info.saved.length)}, but not:\n${skippedText(info.skipped)}`);
    if (info.warnings.length) lines.push(`Saved, but this won't work once loaded:\n${skippedText(info.warnings)}`);
    if (lines.length) toast(lines.join('\n'), true);
  } catch (err) {
    toast(errorText(err.message), true);
  } finally {
    done();
    saving = false;
    button.disabled = false;
  }
}

async function loadVariables(file) {
  const button = document.getElementById('load');
  let done = working(`Loading ${file.name}…`);
  button.disabled = true;
  try {
    let res = await postFile('/load', {}, file);
    if (res.existing) {
      done();
      if (!await confirmDialog(`${file.name} has variables that exist already. Replace them?`, listNames(res.existing), 'Replace')) return;
      done = working(`Loading ${file.name}…`);
      res = await postFile('/load', { replace: '1' }, file);
    }
    const lines = [`Loaded ${countVariables(res.loaded.length)} from ${file.name}`];
    if (res.skipped.length) lines.push(`Not loaded:\n${skippedText(res.skipped)}`);
    if (res.packages.length) lines.push(`Also loaded the packages of their types: ${listNames(res.packages)}`);
    if (res.missing_packages.length) lines.push(`Types are missing from packages that can't be loaded: ${listNames(res.missing_packages)}. Add them to this environment, then click Fix types.`);
    else if (res.rebuilt.length) lines.push(`Types not defined in Julia: ${listNames(res.rebuilt)}. Define them, then click Fix types.`);
    lines.push(...res.hints);
    toast(lines.join('\n'), lines.length > 1);
  } catch (err) {
    toast(errorText(err.message), true);
  } finally {
    done();
    button.disabled = !!shownScope;
  }
}

// Variables from a file whose types weren't defined, so that JLD2 made some up.
let standins = [];

function setStandins(names) {
  standins = names;
  const button = document.getElementById('fix');
  button.hidden = READONLY || !names.length;
  button.title = `Read these variables from their file again, now that their types are defined: ${listNames(names)}`;
}

async function fixTypes() {
  if (!await confirmDialog('Read these variables from their file again? Changes made inside them since are lost.', listNames(standins), 'Fix types')) return;
  const button = document.getElementById('fix');
  const done = working('Fixing types…');
  button.disabled = true;
  try {
    const res = await postFile('/fix', {});
    const lines = [];
    if (res.fixed.length) lines.push(`Fixed ${listNames(res.fixed)}`);
    if (res.left.length) lines.push(`Types still not defined: ${listNames(res.left)}`);
    if (res.missing_packages.length) lines.push(`Packages that can't be loaded: ${listNames(res.missing_packages)}`);
    if (res.skipped.length) lines.push(skippedText(res.skipped));
    lines.push(...res.hints);
    toast(lines.join('\n') || 'Nothing to fix', !!(res.left.length || res.skipped.length || res.hints.length));
  } catch (err) {
    toast(errorText(err.message), true);
  } finally {
    done();
    button.disabled = false;
  }
}

// Escape closes the dialog, and not a tooltip of the grid behind it, which would keep the key from the dialog.
window.addEventListener('keydown', (e) => { if (e.key === 'Escape' && document.querySelector('dialog[open]')) e.stopPropagation(); }, true);

function confirmDialog(question, detail, action, mono = true) {
  return new Promise((resolve) => {
    const id = newId();
    // Closing it first gives the focus back to what had it.
    const done = (yes) => { box.close(); box.remove(); resolve(yes); };
    const box = el('dialog', { class: 'confirm', 'aria-labelledby': id, oncancel: () => done(false) }, el('p', { id }, question), el('p', mono ? { class: 'mono' } : {}, detail),
      el('div', {}, el('button', { onclick: () => done(false) }, 'Cancel'),
        el('button', { class: 'primary', onclick: () => done(true) }, action)));
    document.body.append(box);
    box.showModal();
  });
}

// Ask for a value to type, which starts as `start`, or to pick from `choices`. `null` if the user cancels.
function askValue(question, action, choices, start = '') {
  return new Promise((resolve) => {
    const id = newId();
    const done = (value) => { box.close(); box.remove(); resolve(value); };
    const input = choices
      ? el('select', { 'aria-labelledby': id }, ...choices.map((c) => el('option', { value: c }, c)))
      : el('input', { class: 'mono', spellcheck: 'false', autocomplete: 'off', 'aria-labelledby': id });
    if (!choices) input.value = start;
    const box = el('dialog', { class: 'confirm', 'aria-labelledby': id, oncancel: () => done(null) },
      el('form', { onsubmit: (e) => { e.preventDefault(); done(input.value); } }, el('p', { id }, question), input,
        el('div', {}, el('button', { type: 'button', onclick: () => done(null) }, 'Cancel'), el('button', { class: 'primary' }, action))));
    document.body.append(box);
    box.showModal();
    input.focus();
    if (!choices) input.select();
  });
}

(function initFiles() {
  const input = document.getElementById('loadfile');
  document.getElementById('save').addEventListener('click', () => saveVariables());
  document.getElementById('load').addEventListener('click', () => input.click());
  document.getElementById('fix').addEventListener('click', fixTypes);
  input.addEventListener('change', () => {
    const file = input.files[0];
    input.value = '';   // so that the same file can be picked again
    if (file) loadVariables(file);
  });
})();

let toastTimer = null;

// Show a message for a moment, or a `bad` one for a minute, unless it is closed before.
function toast(text, bad = false) {
  if (bad) logError(`Showed the message: ${text}`);
  const box = document.getElementById('toast');
  announce(text);
  box.replaceChildren(text);
  if (bad) box.append(el('button', { class: 'close', title: 'Close', 'aria-label': 'Close this message', onclick: showWork }, '×'));
  box.classList.toggle('bad', bad);
  box.classList.remove('working');
  box.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(showWork, bad ? 60000 : 2500);
}

// What Julia is working on that takes a while, latest last.
const work = [];

// Show `text` with a spinner until the function returned is called. Nothing is shown for work
// that is done at once.
function working(text) {
  const job = { text };
  const timer = setTimeout(() => { work.push(job); showWork(); announce(text); }, 300);
  return () => {
    clearTimeout(timer);
    const i = work.indexOf(job);
    if (i < 0) return;
    work.splice(i, 1);
    // Another message that is shown by now stays for its time.
    if (document.getElementById('toast').classList.contains('working')) showWork();
  };
}

function showWork() {
  const box = document.getElementById('toast');
  clearTimeout(toastTimer);
  box.hidden = !work.length;
  box.classList.toggle('working', !!work.length);
  if (!work.length) return;
  box.classList.remove('bad');
  box.replaceChildren(el('span', { class: 'spinner', 'aria-hidden': 'true' }), work[work.length - 1].text);
}

// A small right-click menu. AG Grid's own context menu is in its paid edition. An item with `stay`
// leaves it open, and one with `focus` has the focus at first instead of the first one.
let menuEl = null;

function closeMenu() {
  if (menuEl) menuEl.remove();
  menuEl = null;
}

function showMenu(ev, items) {
  ev.preventDefault();
  // A menu opened from another one gives the focus back to where it was before both.
  const returnFocus = document.activeElement;
  closeMenu();
  menuEl = el('div', { class: 'menu', role: 'menu' });
  for (const it of items) {
    const b = el('button', { role: 'menuitem' }, el('span', {}, it.label), it.hint ? el('span', { class: 'hint' }, it.hint) : null);
    b.addEventListener('click', () => {
      if (it.stay) { it.action(); return; }
      closeMenu();
      if (returnFocus) returnFocus.focus();
      it.action();
    });
    menuEl.append(b);
  }
  menuEl.addEventListener('keydown', (e) => {
    const buttons = [...menuEl.querySelectorAll('button')];
    const i = buttons.indexOf(document.activeElement);
    if (e.key === 'ArrowDown') { e.preventDefault(); buttons[(i + 1) % buttons.length].focus(); }
    if (e.key === 'ArrowUp') { e.preventDefault(); buttons[(i - 1 + buttons.length) % buttons.length].focus(); }
    if (e.key === 'Home' || e.key === 'End') { e.preventDefault(); buttons[e.key === 'Home' ? 0 : buttons.length - 1].focus(); }
    // A letter goes to the next item that starts with it.
    if (e.key.length === 1 && e.key !== ' ' && !e.ctrlKey && !e.metaKey && !e.altKey) {
      const starts = (b) => b.textContent.replace('✓ ', '').toLowerCase().startsWith(e.key.toLowerCase());
      [...buttons.slice(i + 1), ...buttons.slice(0, i + 1)].find(starts)?.focus();
    }
    if (e.key === 'Escape' || e.key === 'Tab') { e.preventDefault(); closeMenu(); if (returnFocus) returnFocus.focus(); }
  });
  // Where the key that opened the menu sends its own event too, once the menu has the focus.
  menuEl.addEventListener('contextmenu', (e) => e.preventDefault());
  document.body.append(menuEl);
  const r = menuEl.getBoundingClientRect();
  menuEl.style.left = `${Math.max(0, Math.min(ev.clientX, innerWidth - r.width - 4))}px`;
  menuEl.style.top = `${Math.max(0, Math.min(ev.clientY, innerHeight - r.height - 4))}px`;
  menuEl.querySelectorAll('button')[Math.max(0, items.findIndex((it) => it.focus))].focus();
}

// The menu of a link. A browser has its own, but Electron has none.
document.addEventListener('contextmenu', (e) => {
  const link = e.target.closest?.('a[target="_blank"]');
  if (!link || !window.electronZoom || e.defaultPrevented) return;
  showMenu(e, [
    { label: 'Open link in browser', action: () => link.click() },
    { label: 'Copy link', action: () => copyText(link.href, 'Copied the link') },
  ]);
});

// Shift+F10 and the menu key open the menu of what has the focus. Not all systems do this themselves,
// and those that do may put the menu elsewhere.
document.addEventListener('keydown', (e) => {
  if (!(e.key === 'ContextMenu' || (e.key === 'F10' && e.shiftKey)) || e.ctrlKey || e.metaKey || e.altKey) return;
  const at = e.target;
  // A text field has the browser's menu.
  if (at === document.body || at.closest('.menu, textarea, input:not([type="checkbox"])')) return;
  const node = at.getAttribute('role') === 'treeitem' ? at.querySelector('.node') : at;
  const r = node.getBoundingClientRect();
  const opened = !node.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: r.left + Math.min(20, r.width / 2), clientY: r.bottom }));
  if (opened) { e.preventDefault(); e.stopPropagation(); }
}, true);

document.addEventListener('pointerdown', (e) => { if (menuEl && !menuEl.contains(e.target)) closeMenu(); }, true);
window.addEventListener('blur', closeMenu);
window.addEventListener('resize', closeMenu);

// ---------------------------------------------------------------------------
// Resizing the workspace and the panes

// `start` is called when a drag of `splitter` starts, and returns what to do as the pointer moves.
// `end` is called after it.
function onSplitterDrag(splitter, start, end = () => {}) {
  splitter.addEventListener('pointerdown', (down) => {
    if (down.button !== 0) return;
    const move = start(down);
    const up = () => {
      splitter.classList.remove('dragging');
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
      end();
    };
    splitter.classList.add('dragging');
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  });
}

// The variable list is on one side of the tabs, and takes a share of the window, which is kept apart
// for beside and above or below them. The choice is kept in a cookie: unlike `localStorage`, it is
// still there when the explorer runs on another port, as it does each time it starts.
const SIDES = { left: 'List on the left', right: 'List on the right', top: 'List on top', bottom: 'List at the bottom' };
const LIST_SHARE = 0.4;

(function initLayout() {
  const layout = document.getElementById('layout');
  const splitter = document.getElementById('splitter');
  const button = document.getElementById('layoutbtn');
  let side = 'left';
  const shares = { across: LIST_SHARE, down: LIST_SHARE };
  // In a narrow window, as one that is zoomed in, there is no room for the list beside the tabs.
  const narrow = window.matchMedia('(max-width: 640px)');
  const shownSide = () => (narrow.matches ? { left: 'top', right: 'bottom' }[side] || side : side);
  const stacked = () => ['top', 'bottom'].includes(shownSide());
  const axis = () => (stacked() ? 'down' : 'across');

  const show = () => {
    layout.dataset.side = shownSide();
    splitter.setAttribute('aria-valuenow', String(Math.round(100 * shares[axis()])));
    layout.style.setProperty('--list', String(shares[axis()]));
    splitter.setAttribute('aria-orientation', stacked() ? 'horizontal' : 'vertical');
  };
  const save = () => { document.cookie = `variable_explorer_layout=${side}_${shares.across.toFixed(3)}_${shares.down.toFixed(3)}; max-age=31536000; path=/; samesite=strict`; };
  const setShare = (share) => {
    shares[axis()] = Math.max(0.1, Math.min(0.8, share));
    show();
  };

  const saved = /(?:^|; )variable_explorer_layout=([a-z]+)_([\d.]+)_([\d.]+)/.exec(document.cookie);
  if (saved && Object.hasOwn(SIDES, saved[1])) {
    side = saved[1];
    ['across', 'down'].forEach((k, i) => { shares[k] = Math.max(0.1, Math.min(0.8, Number(saved[i + 2]) || LIST_SHARE)); });
  }
  show();
  narrow.addEventListener('change', show);

  const resize = (by) => () => { setShare(shares[axis()] + by); save(); };
  const menu = (ev) => showMenu(ev, [
    ...Object.entries(SIDES).map(([to, label]) => ({
      label: `${to === side ? '✓ ' : ''}${label}`,
      action: () => { side = to; show(); save(); },
    })),
    { label: 'Larger list', action: resize(0.1) },
    { label: 'Smaller list', action: resize(-0.1) },
  ]);
  button.addEventListener('click', (e) => {
    const r = button.getBoundingClientRect();   // the keyboard clicks without a position
    menu({ clientX: r.left, clientY: r.bottom + 2, preventDefault: () => e.preventDefault() });
  });
  splitter.addEventListener('contextmenu', menu);

  // How much of the window the list gains if the splitter moves by some pixels.
  const gain = (dx, dy) => {
    const box = layout.getBoundingClientRect();
    return (stacked() ? dy / box.height : dx / box.width) * (['left', 'top'].includes(shownSide()) ? 1 : -1);
  };
  onSplitterDrag(splitter, (down) => {
    const list = document.getElementById('workspace').getBoundingClientRect(), box = layout.getBoundingClientRect();
    // Its real size, which is more than its share if that is under the minimum.
    const start = stacked() ? list.height / box.height : list.width / box.width;
    return (e) => setShare(start + gain(e.clientX - down.clientX, e.clientY - down.clientY));
  }, save);
  splitter.addEventListener('dblclick', () => { setShare(LIST_SHARE); save(); });
  splitter.addEventListener('keydown', (e) => {
    const by = (stacked() ? { ArrowUp: [0, -20], ArrowDown: [0, 20] } : { ArrowLeft: [-20, 0], ArrowRight: [20, 0] })[e.key];
    if (!by) return;
    e.preventDefault();
    setShare(shares[axis()] + gain(...by));
    save();
  });
})();

(function initDivider() {
  onSplitterDrag(divider, (down) => {
    const startRatio = splitRatio, box = detail.getBoundingClientRect();
    const isDown = detail.classList.contains('down');
    return (e) => setSplitRatio(startRatio + (isDown ? (e.clientY - down.clientY) / box.height : (e.clientX - down.clientX) / box.width));
  });
  divider.addEventListener('dblclick', () => setSplitRatio(0.5));
  divider.addEventListener('keydown', (e) => {
    const [less, more] = detail.classList.contains('down') ? ['ArrowUp', 'ArrowDown'] : ['ArrowLeft', 'ArrowRight'];
    if (e.key === less) setSplitRatio(splitRatio - 0.05);
    if (e.key === more) setSplitRatio(splitRatio + 0.05);
    if (e.key === less || e.key === more) e.preventDefault();
  });
  divider.addEventListener('contextmenu', (ev) => showMenu(ev, [
    { label: 'Equal sizes', action: () => setSplitRatio(0.5) },
    { label: 'Larger first pane', action: () => setSplitRatio(splitRatio + 0.1) },
    { label: 'Smaller first pane', action: () => setSplitRatio(splitRatio - 0.1) },
  ]));
})();

initVariableList();
connect();
