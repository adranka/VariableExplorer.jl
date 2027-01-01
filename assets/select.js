'use strict';

// Selecting a block of cells in a grid, as in a spreadsheet: drag, Shift+click, or
// Shift+arrow keys. (AG Grid has this only in its paid edition.) Dragging over row numbers
// selects whole rows, and a click on the corner above them selects everything. Rows are known by their position in the grid, columns by their id.

// `RowSelection`, at the end, selects whole rows that needn't be next to each other, as in the list of variables.

const MOVE_KEYS = ['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'PageUp', 'PageDown', 'Home', 'End', 'Tab'];

// The rows of cells in `text`, as copied from a spreadsheet: with tabs between the cells, and quotes around those
// that hold tabs or line breaks.
function parseCells(text) {
  const rows = [[]];
  const cell = /"([^"]*(?:""[^"]*)*)"(?=[\t\r\n]|$)|[^\t\r\n]*/y;
  for (let at = 0; ;) {
    cell.lastIndex = at;
    const [all, quoted] = cell.exec(text);
    rows[rows.length - 1].push(quoted === undefined ? all : quoted.replaceAll('""', '"'));
    at += all.length;
    if (text[at] === '\t') { at++; continue; }
    at += text.startsWith('\r\n', at) ? 2 : 1;
    if (at >= text.length) return rows;   // a line break at the end starts no row
    rows.push([]);
  }
}

class CellSelection {
  // `copy` copies the selected block, `paste` gets the text to paste, and `clear` clears the cells of `target()`.
  constructor(host, { copy, paste, clear }) {
    this.host = host;
    this.copy = copy;
    this.paste = paste;
    this.clearCells = clear;
    this.api = null;         // set once the grid exists
    this.range = null;       // { from: {row, col}, to: {row, col}, whole }, or null: just the focused cell
    this.box = null;         // the same as { r0, r1, cols: Set of ids }
    // Not the grid's own mouse events, which it doesn't send for a click that first has to
    // move the focus into the grid. These come before the focus moves.
    host.addEventListener('mousedown', (e) => this.mousedown(e), true);
    host.addEventListener('mouseover', (e) => {
      const cell = this.dragging && e.buttons & 1 && this.cellAt(e);
      if (cell) this.extendTo(cell.row, cell.col);
    });
    host.addEventListener('keydown', (e) => this.keydown(e), true);
    host.addEventListener('paste', (e) => this.pasted(e));
  }

  focused() {
    const c = this.api && this.api.getFocusedCell();
    return c && c.rowPinned == null ? { row: c.rowIndex, col: c.column.getColId() } : null;
  }

  // The cell under the pointer.
  cellAt(e) {
    const cell = e.target.closest('.ag-cell'), row = cell && cell.closest('.ag-row');
    return row ? { row: Number(row.getAttribute('row-index')), col: cell.getAttribute('col-id') } : null;
  }

  // The ids of the columns that hold cells, as they are ordered on screen.
  columns() { return this.api.getAllDisplayedColumns().map((c) => c.getColId()).filter((id) => id !== '_r'); }

  has(row, col) { return !!this.box && row >= this.box.r0 && row <= this.box.r1 && (col === '_r' ? this.range.whole : this.box.cols.has(col)); }

  // More than one cell, so not what the focus outline shows already.
  isBlock() { return !!this.box && (this.box.r1 > this.box.r0 || this.box.cols.size > 1); }

  // The cells that a paste, fill or clear is for, like `box`: the block, or else the focused cell. `null` if there is none.
  target() {
    const at = this.focused();
    if (this.isBlock() || !at || at.col === '_r') return this.box;
    return { r0: at.row, r1: at.row, cols: new Set([at.col]) };
  }

  set(range) {
    const key = JSON.stringify(range);
    if (key === JSON.stringify(this.range)) return;
    const was = this.isBlock();
    this.range = range;
    this.box = null;
    if (range) {
      const ids = this.columns();
      const at = [ids.indexOf(range.from.col), ids.indexOf(range.to.col)].sort((a, b) => a - b);
      this.box = {
        r0: Math.min(range.from.row, range.to.row),
        r1: Math.max(range.from.row, range.to.row),
        cols: new Set(range.whole ? ids : ids.slice(Math.max(0, at[0]), at[1] + 1)),
      };
    }
    if ((was || this.isBlock()) && this.api && !this.api.isDestroyed()) this.api.refreshCells({ force: true, suppressFlash: true });
  }

  clear() { this.set(null); }

  extendTo(row, col) {
    if (!this.range) return;
    // Row numbers count as the first column, unless the drag started there.
    this.set({ ...this.range, to: { row, col: col === '_r' ? this.columns()[0] : col } });
  }

  // The top left corner of the grid, above the row numbers.
  inCorner(target) { return !!target.closest('.ag-header-cell[col-id="_r"]') && !target.closest('.ag-header-cell-resize'); }

  selectAll() {
    const ids = this.columns(), last = this.api.getDisplayedRowCount() - 1;
    if (ids.length && last >= 0) this.set({ from: { row: 0, col: ids[0] }, to: { row: last, col: ids[ids.length - 1] }, whole: true });
  }

  mousedown(ev) {
    if (this.api && ev.button === 0 && this.inCorner(ev.target)) { this.selectAll(); return; }
    const at = this.cellAt(ev);
    if (!at || !this.api || ev.target.closest('input, textarea')) return;   // or in a cell editor
    const { row, col: id } = at;
    if (ev.button !== 0) {
      // A right-click on the selection acts on all of it.
      if (!this.has(row, id)) this.clear();
      return;
    }
    const whole = id === '_r';
    const cell = { row, col: whole ? this.columns()[0] : id };
    const before = this.range ? this.range.from : this.focused();
    if (ev.shiftKey && before) {
      const from = before.col === '_r' ? { ...before, col: this.columns()[0] } : before;
      this.set({ from, to: cell, whole });
    } else this.set({ from: cell, to: cell, whole });
    this.startDrag();
  }

  // While the pointer is dragged past an edge, scroll and keep extending.
  startDrag() {
    if (this.dragging) return;
    this.dragging = true;
    let at = null;
    const move = (e) => {
      if (!(e.buttons & 1)) stop();   // released outside the window
      else at = e;
    };
    const timer = setInterval(() => {
      if (this.api.isDestroyed()) { stop(); return; }
      if (!at || !this.range) return;
      const box = this.host.getBoundingClientRect(), head = this.host.querySelector('.ag-header').getBoundingClientRect();
      const view = { left: box.left, right: box.right, top: head.bottom, bottom: box.bottom };
      const past = (x, lo, hi) => (x < lo ? Math.floor((x - lo) / 25) : x > hi ? Math.ceil((x - hi) / 25) : 0);
      const down = past(at.clientY, view.top, view.bottom), right = Math.sign(past(at.clientX, view.left, view.right));
      if (down || right) this.step(down, right);
    }, 60);
    const stop = () => {
      this.dragging = false;
      clearInterval(timer);
      window.removeEventListener('mousemove', move, true);
      window.removeEventListener('mouseup', stop, true);
    };
    window.addEventListener('mousemove', move, true);
    window.addEventListener('mouseup', stop, true);
  }

  // Move the end of the selection by some rows and columns, and show it.
  step(down, right) {
    const { to } = this.range, ids = this.columns();
    const row = Math.max(0, Math.min(to.row + down, this.api.getDisplayedRowCount() - 1));
    const col = ids[Math.max(0, Math.min(ids.indexOf(to.col) + right, ids.length - 1))];
    this.extendTo(row, col);
    this.api.ensureIndexVisible(row);
    if (right) this.api.ensureColumnVisible(col);
  }

  // Ctrl+V. The browser sends this event to what has the focus, with no need to ask for the clipboard.
  pasted(e) {
    if (!this.api || this.api.isDestroyed() || e.target.closest('input, textarea') || !this.target()) return;
    e.preventDefault();
    this.paste(e.clipboardData.getData('text/plain'));
  }

  keydown(e) {
    if (!this.api || this.api.isDestroyed() || this.api.getEditingCells().length) return;
    // The page has the focus once the focused cell is scrolled out of view, and the corner
    // once it is clicked.
    const corner = this.inCorner(e.target);
    if (!e.target.closest('.ag-cell') && !corner && !(e.target === document.body && this.range)) return;
    const handled = () => { e.preventDefault(); e.stopPropagation(); };
    if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'a') {
      this.selectAll();
      handled();
    } else if (isCopyKey(e) && (this.isBlock() || (corner && this.box))) {
      this.copy();
      handled();
    } else if (e.key === 'Delete' && !e.shiftKey && !e.ctrlKey && !e.metaKey && !e.altKey) {
      if (this.target()) this.clearCells();
      handled();
    } else if (e.shiftKey && e.key.startsWith('Arrow')) {
      const cell = this.focused();
      if (!this.range && cell && cell.col !== '_r') this.set({ from: cell, to: cell, whole: false });
      if (this.range) {
        // Ctrl goes all the way to the edge.
        const n = e.ctrlKey || e.metaKey ? Infinity : 1;
        const by = { ArrowUp: [-n, 0], ArrowDown: [n, 0], ArrowLeft: [0, -n], ArrowRight: [0, n] }[e.key];
        this.step(...by);
      }
      handled();
    } else if (e.key === 'Escape' || MOVE_KEYS.includes(e.key)) this.clear();
  }
}

// Rows are known by their id, so they stay selected when the grid is sorted or its data is updated. The grid's own
// selection by clicks is off, as in its free edition it can't be extended with the arrow keys.
class RowSelection {
  constructor(host, api) {
    this.api = api;
    this.anchor = null;   // the id of the row that Shift extends the selection from
    host.addEventListener('keydown', (e) => this.keydown(e), true);
  }

  // The selected rows that are shown, in the order of the grid. Those that a filter hides don't count.
  rows() {
    const rows = [];
    this.api.forEachNodeAfterFilterAndSort((node) => { if (node.isSelected()) rows.push(node); });
    return rows;
  }

  clear() {
    this.anchor = null;
    this.api.deselectAll();
  }

  // Select `nodes` and nothing else.
  set(nodes) {
    const want = new Set(nodes);
    const extra = this.api.getSelectedNodes().filter((node) => !want.has(node));
    if (extra.length) this.api.setNodesSelected({ nodes: extra, newValue: false });
    if (nodes.length) this.api.setNodesSelected({ nodes, newValue: true });
  }

  only(node) {
    this.anchor = node.id;
    this.set([node]);
  }

  toggle(node) {
    this.anchor = node.id;
    // Those hidden by a filter would come back with it.
    const rows = this.rows();
    this.set(node.isSelected() ? rows.filter((other) => other !== node) : [...rows, node]);
  }

  // Select from the anchor to `node`, and with `add` also keep the others.
  extend(node, add = false) {
    let from = this.anchor === null ? null : this.api.getRowNode(this.anchor);
    if (!from?.displayed) from = node;   // gone, or hidden by a filter
    this.anchor = from.id;
    const [a, b] = [from.rowIndex, node.rowIndex].sort((x, y) => x - y);
    const range = [];
    for (let i = a; i <= b; i++) range.push(this.api.getDisplayedRowAtIndex(i));
    this.set(add ? [...new Set([...this.rows(), ...range])] : range);
  }

  // A click or the space key on `node`, with the keys held down in `ev`. Returns whether it was a plain one.
  pick(node, ev) {
    const ctrl = ev.ctrlKey || ev.metaKey;
    if (ev.shiftKey) this.extend(node, ctrl);
    else if (ctrl) this.toggle(node);
    else this.only(node);
    return !ev.shiftKey && !ctrl;
  }

  keydown(e) {
    if (e.altKey || !e.target.closest('.ag-cell')) return;
    const at = this.api.getFocusedCell(), node = at && this.api.getDisplayedRowAtIndex(at.rowIndex);
    if (!node) return;
    const ctrl = e.ctrlKey || e.metaKey;
    if (ctrl && !e.shiftKey && e.key.toLowerCase() === 'a') {
      this.set(Array.from({ length: this.api.getDisplayedRowCount() }, (_, i) => this.api.getDisplayedRowAtIndex(i)));
    } else if (e.shiftKey && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) {
      // The arrow keys alone move only the focus, so the anchor may be far from it.
      if (!node.isSelected()) this.anchor = node.id;
      const last = this.api.getDisplayedRowCount() - 1, down = e.key === 'ArrowDown';
      // Ctrl goes all the way to the edge.
      const to = ctrl ? (down ? last : 0) : Math.max(0, Math.min(at.rowIndex + (down ? 1 : -1), last));
      this.extend(this.api.getDisplayedRowAtIndex(to));
      this.api.ensureIndexVisible(to);
      this.api.setFocusedCell(to, at.column);
    } else if (e.key === ' ' && (ctrl || e.shiftKey)) {
      this.pick(node, e);
    } else {
      if (e.key === 'Escape') this.clear();
      return;
    }
    e.preventDefault();
    e.stopPropagation();
  }
}
