// Checks the page in a real browser: axe-core on each kind of view in both themes, and that the
// keyboard reaches what the mouse does. Run it with `npm ci && npx playwright install chromium`, and
// then `npm run check`, or `npm run check -- tree` for those with that in their name. Automatic checks find only some of the problems: see docs/src/accessibility.md.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { chromium } from 'playwright';

const axeSource = readFileSync(createRequire(import.meta.url).resolve('axe-core/axe.min.js'), 'utf8');
const root = new URL('../../', import.meta.url).pathname;
const TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];

const julia = spawn('julia', [`--project=${root}`, new URL('server.jl', import.meta.url).pathname], { stdio: ['pipe', 'pipe', 'inherit'] });
const url = await new Promise((resolve, reject) => {
  createInterface({ input: julia.stdout }).once('line', resolve);
  julia.once('exit', (code) => reject(new Error(`Julia exited with ${code}`)));
});

// -- What the checks use

const row = (page, name) => page.locator(`#vargrid .ag-row[row-id="${name}"] .ag-cell`).first();
const body = (page) => page.locator('.tabbody.active');
const button = (page, name) => body(page).getByRole('button', { name, exact: true });
const focus = (page) => page.evaluate(() => {
  const a = document.activeElement;
  return { tag: a.tagName, role: a.getAttribute('role'), label: a.getAttribute('aria-label') || (document.getElementById(a.getAttribute('aria-labelledby'))?.querySelector('.key') || a).textContent.trim(), row: a.closest('.ag-row')?.getAttribute('row-index') };
});
const ready = { old_tree: '.tree', z_first: '.text', a_struct: '.tree', a_model: '.tree', a_pen: '.tree', a_dict: '.tree', a_string: '.text', fancy: '.text', two_parts: '.text', restyled: '.text', small_dict: '.tree', a_generator: '.readrows', a_drawing: 'img', declared: '.text', slow_drawing: 'img', slow_too: 'img' };

async function open(page, name) {
  await row(page, name).dblclick();
  await body(page).locator(ready[name] || '.ag-row .ag-cell').first().waitFor();
}

// What Julia sends after a command.
const command = (page, changed = []) => page.evaluate((names) => handleMessage({ type: 'update', command: true, added: [], removed: [], refreshed: Date.now(), scope: '', changed: names.map((n) => scopes[''].vars.get(n)) }), changed);
const outdated = (page) => body(page).locator('.outdated');
// Open a variable that is slow to draw. While Julia compiles for other checks, its time may seem short, so load it twice.
async function openSlow(page, name) {
  await open(page, name);
  await command(page);
  await page.waitForTimeout(3000);
}

// The mutable struct inside `a_model`, with the focus on its first field.
async function openSettings(page) {
  await open(page, 'a_model');
  await body(page).locator('.twisty').first().click();
  await body(page).locator('[role="treeitem"] [role="treeitem"]').first().focus();
}

async function axe(page, label) {
  // The text of a tooltip that is fading has too little contrast.
  await page.waitForFunction(() => [...document.querySelectorAll('.ag-tooltip')].every((n) => getComputedStyle(n).opacity === '1'));
  if (!await page.evaluate(() => !!window.axe)) await page.evaluate(axeSource);
  const found = await page.evaluate((tags) => window.axe.run(document, { runOnly: tags }), TAGS);
  // An open entry of a tree has the name of its own row, but axe takes all that is inside it as its text.
  const known = (v, n) => v.id === 'label-content-name-mismatch' && n.html.startsWith('<li role="treeitem"') && n.html.includes('aria-expanded="true"');
  const violations = found.violations.map((v) => ({ ...v, nodes: v.nodes.filter((n) => !known(v, n)) })).filter((v) => v.nodes.length);
  assert.equal(violations.length, 0, `${label}:\n${violations.map((v) => `  ${v.id}: ${v.help}\n${v.nodes.slice(0, 5).map((n) => `    ${n.target.join(' ')}: ${(n.any[0] || n.all[0] || n.none[0])?.message}`).join('\n')}`).join('\n')}`);
}

// Until `check` passes, as the page has to wait for Julia.
async function until(check) {
  for (let i = 0; ; i++) {
    try { return await check(); } catch (err) { if (i > 40) throw err; }
    await new Promise((r) => setTimeout(r, 50));
  }
}
const focused = (page, want) => until(async () => { const f = await focus(page); assert.partialDeepStrictEqual(f, want); });

// -- The checks

// As Ctrl+V does. The checks that run at the same time share the real clipboard.
const paste = (page, text) => page.evaluate((t) => {
  const clipboardData = new DataTransfer();
  clipboardData.setData('text/plain', t);
  document.activeElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }));
}, text);
const cellAt = (page, r, col) => body(page).locator(`.ag-row[row-index="${r}"] .ag-cell[col-id="${col}"]`);
// The texts of some cells, each as [row, column id].
const shows = (page, want) => until(async () => { for (const [r, col, text] of want) assert.deepEqual(await cellAt(page, r, col).allTextContents(), [text]); });
const confirm = (page, name) => page.locator('dialog').getByRole('button', { name, exact: true }).click();
const message = (page, want) => until(async () => assert.match(await page.locator('#toast').textContent(), want));

// Turn a heatmap on, or to another scale, and wait for its colors.
async function heat(page, scale) {
  await button(page, 'Heatmap').click();
  await page.getByRole('menuitem', { name: scale }).click();
  await body(page).locator('.ag-cell.heat').first().waitFor();
}
// A pivot table of the revenue by region, with a total.
async function pivotOfSums(page) {
  await open(page, 'a_table');
  await button(page, 'Pivot').click();
  await until(() => page.evaluate(() => { if (!activeTab().pivot.fields.length) throw new Error('no fields yet'); }));
  assert.ok(await button(page, 'Heatmap').isHidden());       // nothing to color yet
  await page.evaluate(() => { activeTab().pivot.place({ col: 'region' }, 'rows'); activeTab().pivot.place({ col: 'revenue' }, 'values'); });
  await until(async () => assert.equal(await body(page).locator('.ag-row.pivot-total').count() > 0, true));
}
// Fill in and send the dialog to go to a cell. `null` leaves a field as it is.
async function goTo(page, r, col = null) {
  await page.keyboard.press('Control+g');
  if (r !== null) await page.getByRole('textbox', { name: /^Row/ }).fill(r);
  if (col !== null) await page.locator('dialog').getByLabel(/^Column/).fill(col);
  await page.keyboard.press('Enter');
}
// The cell with the focus, as [row, column id], which must be in view.
const at = (page, r, col) => until(async () => {
  const found = await page.evaluate(() => {
    const cell = document.activeElement.closest('.tabbody.active .ag-cell');
    if (!cell) return null;
    const a = cell.getBoundingClientRect(), b = cell.closest('.grid').getBoundingClientRect();
    return [Number(cell.closest('.ag-row').getAttribute('row-index')), cell.getAttribute('col-id'), a.top >= b.top && a.bottom <= b.bottom && a.left >= b.left && a.right <= b.right + 1];
  });
  assert.deepEqual(found, [r, col, true]);
});
// The background and text color of a cell.
const colors = (page, r, col) => until(async () => {
  const found = await cellAt(page, r, col).evaluate((n) => { const s = getComputedStyle(n); return [s.backgroundColor, s.color]; });
  assert.ok(found[0], 'the grid has just drawn this cell again');
  return found;
});

const views = {
  start: async () => {},
  tree: async (page) => {
    await open(page, 'a_struct');
    await body(page).locator('.twisty').nth(1).click();
    await body(page).locator('.node').nth(2).hover();
    await body(page).locator('.node').nth(3).waitFor();
  },
  iterator: async (page) => { await open(page, 'a_generator'); },
  'tree editor': async (page) => {
    await openSettings(page);
    await page.keyboard.press('F2');
    await body(page).locator('.fieldeditor').waitFor();
  },
  'selected view under the mouse': async (page) => {
    await open(page, 'a_drawing');
    await body(page).locator('.info button[aria-pressed="true"]:visible').first().hover();
  },
  'tree with pages': (page) => open(page, 'a_dict'),
  slices: (page) => open(page, 'slices'),
  'wide matrix': (page) => open(page, 'wide'),
  'go to a cell': async (page) => {
    await open(page, 'a_table');
    await goTo(page, '99', 'n');
    await until(async () => assert.match(await page.locator('dialog .problem').textContent(), /^There is no row 99/));
  },
  summary: async (page) => {
    await open(page, 'a_table');
    await body(page).locator('.ag-cell[col-id="col:revenue"]').first().click();
    await button(page, 'Summary').click();
    await body(page).locator('.summary svg').first().waitFor();
    for (const s of await body(page).locator('.summary summary').all()) await s.click();
  },
  'summary of true values': async (page) => {
    await open(page, 'bits');
    await button(page, 'Summary').click();
    await body(page).locator('.summary svg').first().waitFor();
    for (const s of await body(page).locator('.summary summary').all()) await s.click();
  },
  heatmap: async (page) => { await open(page, 'a_matrix'); await heat(page, 'Whole matrix'); },
  'heatmap of a table': async (page) => { await open(page, 'a_table'); await heat(page, 'Each column'); await cellAt(page, 2, 'col:n').click(); await cellAt(page, 4, 'col:revenue').click({ modifiers: ['Shift'] }); },
  'colors of a heatmap': async (page) => {
    await open(page, 'a_matrix');
    await button(page, 'Heatmap').click();
    await page.getByRole('menuitem', { name: 'Colors…' }).click();
    await page.getByRole('radio', { name: 'Your own' }).check();
    await page.getByRole('combobox', { name: 'Number of colors' }).selectOption('3');
  },
  menu: async (page) => { await open(page, 'a_table'); await body(page).locator('.ag-cell').nth(2).click({ button: 'right' }); await page.locator('.menu').waitFor(); },
  pivot: async (page) => {
    await open(page, 'a_table');
    await button(page, 'Pivot').click();
    await page.locator('.pivothint').waitFor();
    await page.locator('.pivotpane .fields input').first().check();
    await body(page).locator('.ag-row').first().waitFor();
    await page.getByRole('button', { name: 'Add a field to Filters' }).click();
    await page.locator('.menu button').first().click();
    await page.locator('.pivotpane .items li').first().waitFor();
  },
  'heatmap of a pivot table': async (page) => { await pivotOfSums(page); await heat(page, 'Whole table'); },
  docs: async (page) => {
    await open(page, 'a_struct');
    await button(page, 'Docs').click();
    await body(page).locator('.docs .admonition').waitFor();
  },
  'outdated tab': async (page) => { await openSlow(page, 'slow_too'); await command(page); await outdated(page).waitFor(); },
  'styled text': (page) => open(page, 'fancy'),
  text: (page) => open(page, 'a_string'),
  editor: async (page) => { await open(page, 'a_string'); await button(page, 'Edit').click(); },
  'font face': async (page) => {
    await open(page, 'fancy');
    await button(page, 'Edit').click();
    await button(page, 'Font face').click();
    await body(page).locator('.where', { hasText: 'whole text' }).waitFor();
  },
  error: async (page) => { await page.evaluate(() => toast('It failed', true)); },
  'split view': async (page) => {
    await open(page, 'a_string');
    await open(page, 'a_matrix');
    await page.locator('.tab.active').click({ button: 'right' });
    await page.getByRole('menuitem', { name: 'Split right' }).click();
    await page.locator('#divider').waitFor();
  },
  'refresh tooltip': async (page) => {
    await page.locator('#refresh').hover();
    await page.locator('#refreshtip').waitFor();
  },
  'narrow window': async (page) => {
    await page.setViewportSize({ width: 320, height: 256 });
    await open(page, 'a_matrix');
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'the page scrolls sideways');
  },
};

const keyboard = {
  'a tab that is slow to load is not loaded after each command': async (page) => {
    await openSlow(page, 'slow_drawing');
    const picture = () => body(page).locator('img').getAttribute('src');
    const settled = async () => { await page.waitForTimeout(1800); return picture(); };
    const first = await settled();
    await command(page);
    await outdated(page).waitFor();
    await command(page);
    assert.equal(await settled(), first);
    // Its button loads it, and gives the focus to the tab.
    await outdated(page).getByRole('button', { name: 'Refresh' }).press('Enter');
    await until(async () => assert.notEqual(await picture(), first));
    assert.ok(await outdated(page).isHidden());
    await focused(page, { role: 'tab' });
    const second = await settled();
    await command(page);
    await outdated(page).waitFor();
    // So does the refresh of all variables, and another value.
    await page.locator('#refresh').click();
    await until(async () => assert.notEqual(await picture(), second));
    assert.ok(await outdated(page).isHidden());
    const third = await settled();
    await command(page, ['slow_drawing']);
    await until(async () => assert.notEqual(await picture(), third));
    assert.ok(await outdated(page).isHidden());
  },
  'a tab that loads quickly does so after each command': async (page) => {
    await open(page, 'a_vector');
    const asked = [];
    await page.exposeFunction('asked', (type) => asked.push(type));
    await page.evaluate(() => { const send = ws.send.bind(ws); ws.send = (m) => { window.asked(JSON.parse(m).type); send(m); }; });
    await command(page);
    await until(async () => assert.ok(asked.includes('describe')));
    assert.ok(await outdated(page).isHidden());
  },
  'styled text looks styled, and is still the same text': async (page) => {
    await open(page, 'fancy');
    const pre = body(page).locator('.text');
    assert.match(await pre.textContent(), /^🏖 bold both badge marked inverse red link bad c/u);
    const css = (text, name) => pre.locator('span, a, s').getByText(text, { exact: true }).last().evaluate((n, p) => getComputedStyle(n)[p], name);
    assert.equal(await css('bold', 'fontWeight'), '700');
    assert.equal(await css('both', 'textDecorationLine'), 'line-through');
    const outer = await pre.locator('span', { has: page.locator('s') }).evaluate((n) => { const c = getComputedStyle(n); return [c.textDecorationLine, c.textDecorationStyle]; });
    assert.deepEqual(outer, ['underline', 'wavy']);
    assert.equal(await css('badge', 'backgroundColor'), 'rgb(25, 94, 179)');
    assert.equal(await css('marked', 'color'), 'rgb(0, 0, 0)');
    assert.deepEqual(await pre.locator('a').evaluateAll((all) => all.map((a) => a.href)), ['https://julialang.org/']);
    await button(page, 'Raw text').click();
    await until(async () => { assert.match(await pre.textContent(), /^🏖 bold both/u); assert.equal(await pre.locator('*').count(), 0); });
    await button(page, 'Styles').click();
    await body(page).locator('.ag-row .ag-cell', { hasText: /^badge$/ }).first().waitFor();
    await button(page, 'Styled').click();
    await pre.locator('span').first().waitFor();
    assert.equal(await button(page, 'Styled').getAttribute('aria-pressed'), 'true');
    await button(page, 'Edit').click();
    await body(page).getByText('Its styling moves along with it.').waitFor();
  },
  'the face of the selected text is changed': async (page) => {
    await open(page, 'restyled');
    await button(page, 'Edit').click();
    const field = body(page).locator('textarea'), preview = body(page).getByLabel('Preview');
    const select = (from, to) => field.evaluate((n, r) => { n.focus(); n.setSelectionRange(...r); }, [from, to]);
    const control = (name) => body(page).getByLabel(name, { exact: true });
    const css = (text, name) => preview.locator('span').getByText(text, { exact: true }).evaluate((n, p) => getComputedStyle(n)[p], name);
    await button(page, 'Font face').press('Enter');
    await select(4, 7);
    await body(page).getByText('For “two”').waitFor();
    await control('slant').selectOption('italic');
    await until(async () => assert.equal(await css('two', 'fontStyle'), 'italic'));
    await control('add a face to inherit from').focus();
    await control('add a face to inherit from').selectOption('bold');
    await until(async () => assert.equal(await css('two', 'fontWeight'), '700'));
    assert.equal(await control('weight').locator('option').first().textContent(), 'inherited: bold');
    await focused(page, { label: 'add a face to inherit from' });
    await control('add a face to inherit from').selectOption('red');
    await button(page, 'Move red up').press('Enter');
    await until(async () => assert.deepEqual(await body(page).locator('.facepanel li span').allTextContents(), ['red', 'bold']));
    await focused(page, { label: 'Remove red' });
    // What is refused isn't kept.
    await control('height').fill('-1');
    await control('height').press('Enter');
    await until(async () => assert.match(await page.locator('.toast').textContent(), /height must be/));
    await until(async () => assert.equal(await control('height').inputValue(), ''));
    await control('height').fill('1.5');
    await control('height').press('Enter');
    await until(async () => assert.equal(await css('two', 'fontSize'), '18.75px'));
    // Text that is typed later moves it along.
    await select(0, 0);
    await page.keyboard.type('so ');
    await until(async () => assert.equal(await preview.textContent(), 'so one two three'));
    assert.equal(await css('two', 'fontStyle'), 'italic');
    await button(page, 'Save').click();
    const shown = body(page).getByLabel('Value of restyled');
    await until(async () => assert.equal(await shown.locator('span').textContent(), 'two'));
    assert.equal(await page.locator('.toast.bad:visible').count(), 0);   // as by a preview that was asked for too late
    assert.equal(await shown.textContent(), 'so one two three');
    await button(page, 'Edit').click();
    await button(page, 'Font face').click();
    await button(page, 'Clear styles').click();
    await until(async () => assert.equal(await preview.locator('span').count(), 0));
    await page.locator('.tabbody.active textarea').press('Escape');
    await shown.locator('span').waitFor();
  },
  'an edit stays open while another section is shown': async (page) => {
    await open(page, 'two_parts');
    await button(page, 'Edit').click();
    const field = body(page).locator('textarea'), note = body(page).getByText('your edit in Styled isn\'t saved yet');
    await button(page, 'Raw text').click();
    await body(page).getByLabel('Value of two_parts Raw text').waitFor();
    assert.equal(await note.count(), 0);         // nothing was typed
    await button(page, 'Styled').click();
    await field.fill('red and new');
    await button(page, 'Font face').click();
    await body(page).getByLabel('slant', { exact: true }).selectOption('italic');
    for (const [name, shown] of [['Raw text', '.text'], ['Styles', '.ag-row .ag-cell']]) {
      await button(page, name).click();
      await body(page).locator(shown).first().waitFor();
      await note.waitFor();
      assert.equal(await field.count(), 0);
      await button(page, 'Styled').click();
      assert.equal(await field.inputValue(), 'red and new');
      assert.ok(await button(page, 'Edit').isHidden() && await button(page, 'Summary').isHidden());
      await body(page).getByLabel('Preview').locator('span[style*="italic"]').first().waitFor();
    }
    // The panel still follows the selection.
    await field.evaluate((n) => { n.focus(); n.setSelectionRange(0, 3); });
    await body(page).getByText('For “red”').waitFor();
    await button(page, 'Save').click();
    await body(page).getByLabel('Value of two_parts').locator('span[style*="italic"]').first().waitFor();
    assert.equal(await body(page).getByLabel('Value of two_parts').textContent(), 'red and new');
    await button(page, 'Raw text').click();
    await until(async () => assert.equal(await body(page).locator('.text').textContent(), 'red and new'));
    assert.equal(await note.count(), 0);
    // Cancelled after coming back.
    await button(page, 'Styled').click();
    await button(page, 'Edit').click();
    await field.fill('gone');
    await button(page, 'Styles').click();
    await button(page, 'Styled').click();
    await button(page, 'Cancel').click();
    await until(async () => assert.equal(await body(page).getByLabel('Value of two_parts').textContent(), 'red and new'));
  },
  'an edit stays open while the picture is shown': async (page) => {
    await row(page, 'typed_shape').dblclick();
    await body(page).locator('img').waitFor();
    await button(page, 'Text').click();
    await button(page, 'Edit').click();
    const field = body(page).locator('input.editor');
    await field.fill('30');
    await button(page, 'Image').click();
    await body(page).locator('img').waitFor();
    await body(page).getByText('your edit in Text isn\'t saved yet').waitFor();
    await button(page, 'Text').click();
    assert.equal(await field.inputValue(), '30');
    await button(page, 'Save').click();
    await until(async () => assert.match(await body(page).locator('.text').textContent(), /30/));
    await button(page, 'Image').click();
    await body(page).locator('img').waitFor();
  },
  'an edit survives a variable that became something else, or fails to load': async (page) => {
    await open(page, 'a_string');
    await button(page, 'Edit').click();
    const field = body(page).locator('textarea');
    await field.fill('typed');
    for (const reply of ['Promise.resolve({ ...d, sections: ["A"], sectionplain: "Fields", plainfirst: false })',
      'Promise.resolve({ ...d, tableview: "Picture", plainview: "Text", opentable: true })', 'Promise.reject(new Error("no value"))']) {
      await page.evaluate(async (code) => {
        const tab = activeTab(), d = tab.desc, original = request;
        request = (type, ...args) => type === 'describe' ? new Function('d', `return ${code}`)(d) : original(type, ...args);
        try { await tab.load(); } finally { request = original; }
      }, reply);
      assert.equal(await field.inputValue(), 'typed');
    }
    await field.press('Escape');
    await body(page).getByLabel('Value of a_string').waitFor();
  },
  'a cell is saved by switching to another section': async (page) => {
    await open(page, 'with_parts');
    const cell = body(page).locator('.ag-cell[col-id="c0"]').first();
    await button(page, 'Array').click();
    await until(async () => assert.match(await cell.textContent(), /^1/));
    await cell.dblclick();
    await cell.locator('input').fill('7.5');
    await button(page, 'Doubled').click({ delay: 50 });   // as by hand: the grid saves shortly after the button is pressed
    await until(async () => assert.match(await cell.textContent(), /^15/));
    await button(page, 'Array').click();
    await until(async () => assert.match(await cell.textContent(), /^7\.5/));
    assert.equal(await page.locator('.toast.bad:visible').count(), 0);
  },
  'typing in a cell that holds an array says to open it': async (page) => {
    await open(page, 'vectors');
    const cell = body(page).locator('.ag-cell[col-id="c0"]').first();
    await until(async () => assert.match(await cell.textContent(), /1, 2, 3/));
    await cell.dblclick();
    await cell.locator('input').fill('[1, 2]');
    await page.keyboard.press('Enter');
    await until(async () => assert.match(await page.locator('.toast.bad').textContent(), /^This cell holds a Vector\{Int64\}.*Open cell in new tab/));
    await until(async () => assert.match(await cell.textContent(), /1, 2, 3/));
    // Code at the start of a message stays as it is.
    await open(page, 'declared');
    await button(page, 'Edit').click();
    await body(page).locator('textarea, input').first().fill('x + 1');
    await button(page, 'Save').click();
    await until(async () => assert.match(await page.locator('.toast.bad').last().textContent(), /^`x \+ 1` isn't a valid/));
  },
  'saving warns of what will not work once loaded': async (page) => {
    const download = page.waitForEvent('download', { timeout: 60000 });    // the first save compiles much
    await page.locator('#save').click();
    await download;
    await until(async () => assert.match(await page.locator('.toast.bad').textContent(), /this won't work once loaded:\nwith_timer: it has a timer or event inside/));
  },
  'several variables are selected and saved': async (page) => {
    const selected = (want) => until(async () => assert.deepEqual(await page.evaluate(() => varSelection.rows().map((n) => n.data.name)), want));
    const count = (want) => until(async () => assert.match(await page.locator('#count').textContent(), want));
    const label = (n) => page.evaluate((i) => varApi.getDisplayedRowAtIndex(i).data.name, n);
    const names = await Promise.all([0, 1, 2, 3, 4].map(label));
    const last = await page.evaluate(() => varApi.getDisplayedRowCount() - 1);
    // A plain click opens the variable, the others only select.
    await row(page, names[0]).click();
    await page.getByRole('tab', { name: names[0] }).waitFor();
    await row(page, names[2]).click({ modifiers: ['ControlOrMeta'] });
    await selected([names[0], names[2]]);
    await count(/, 2 selected$/);
    await row(page, names[4]).click({ modifiers: ['Shift'] });
    await selected(names.slice(2));
    await row(page, names[3]).dblclick({ modifiers: ['ControlOrMeta'] });   // takes it out, and adds it again
    await selected(names.slice(2));
    await row(page, names[0]).click({ modifiers: ['ControlOrMeta', 'Shift'] });
    await selected(names);
    assert.equal(await page.getByRole('tab').count(), 1);
    // An update keeps them, and a plain click leaves one.
    await command(page, [names[1]]);
    await selected(names);
    await axe(page, 'selected variables');
    await row(page, names[1]).click();
    await selected([names[1]]);
    await count(/variables$/);
    // The same with the keyboard.
    await page.keyboard.press('Shift+ArrowDown');
    await page.keyboard.press('Shift+ArrowDown');
    await selected(names.slice(1, 4));
    await focused(page, { row: '3' });
    await page.keyboard.press('Shift+ArrowUp');
    await selected(names.slice(1, 3));
    await page.keyboard.press('ArrowUp');
    await page.keyboard.press('ArrowUp');
    await selected(names.slice(1, 3));
    await page.keyboard.press('Control+ ');
    await selected(names.slice(0, 3));
    await page.keyboard.press('Control+Shift+ArrowDown');
    await until(async () => assert.equal(await page.evaluate(() => varSelection.rows().length), last + 1));
    await focused(page, { row: String(last) });
    await page.keyboard.press('Escape');
    await selected([]);
    // Enter opens only the focused one, and leaves just that selected.
    await page.keyboard.press('Shift+ArrowUp');
    await until(async () => assert.equal(await page.evaluate(() => varSelection.rows().length), 2));
    const tabs = await page.getByRole('tab').count();
    await page.keyboard.press('Enter');
    await selected([await label(last - 1)]);
    await page.getByRole('tab', { name: await label(last - 1), exact: true }).waitFor();
    assert.ok(await page.getByRole('tab').count() <= tabs + 1);
    await focused(page, { row: String(last - 1) });
    // Only what the filter shows is saved.
    await page.keyboard.press('Control+a');
    await page.locator('#filter').fill('a_matrix');
    await selected(['a_matrix']);
    // Shift starts anew if the row that it would extend from is hidden.
    await row(page, 'a_matrix').click({ modifiers: ['ControlOrMeta'] });
    await page.locator('#filter').fill('a_struct');
    await row(page, 'a_matrix').waitFor({ state: 'hidden' });
    await row(page, 'a_struct').click({ modifiers: ['Shift'] });
    await selected(['a_struct']);
    await page.locator('#filter').fill('');
    await row(page, 'a_const').click();
    await row(page, 'a_dict').click({ modifiers: ['ControlOrMeta'] });
    await row(page, 'a_const').focus();
    await page.keyboard.press('Shift+F10');
    const request = page.waitForRequest((r) => r.url().includes('/save?'));
    const download = page.waitForEvent('download', { timeout: 60000 });
    await page.getByRole('menuitem', { name: 'Save 2 variables as JLD2…' }).press('Enter');
    assert.deepEqual((await request).postDataJSON(), ['a_const', 'a_dict']);
    assert.equal((await download).suggestedFilename(), 'variables.jld2');
    // A right click on another variable is for that one.
    await row(page, 'a_matrix').click({ button: 'right' });
    await page.getByRole('menuitem', { name: 'Save as JLD2…' }).waitFor();
    await selected(['a_matrix']);
  },
  'a variable is duplicated': async (page) => {
    const dialog = page.locator('dialog');
    const start = async (name) => {
      await row(page, name).focus();
      await page.keyboard.press('Shift+F10');
      await page.getByRole('menuitem', { name: 'Duplicate…' }).press('Enter');
      await focused(page, { tag: 'INPUT', label: 'Name of the new variable' });
    };
    await start('vectors');
    assert.equal(await dialog.getByLabel('Name of the new variable').inputValue(), 'vectors_copy');
    assert.ok(await dialog.getByRole('radio', { name: /^Shallow copy/ }).isChecked());
    await axe(page, 'duplicate dialog');
    // A name that is used is refused, and can be changed.
    await page.keyboard.type('a_dict');
    await page.keyboard.press('Enter');
    await until(async () => assert.equal(await dialog.getByRole('alert').textContent(), 'The name `a_dict` is already used'));
    await axe(page, 'refused name');
    await focused(page, { tag: 'INPUT' });
    await page.keyboard.press('ControlOrMeta+a');
    await page.keyboard.type('vectors2');
    await dialog.getByText('vectors2 = deepcopy(vectors)').click();
    await page.keyboard.press('Enter');
    await message(page, /Duplicated vectors as vectors2/);
    await dialog.waitFor({ state: 'detached' });
    await until(async () => assert.deepEqual(await page.evaluate(() => varSelection.rows().map((n) => n.id)), ['vectors2']));
    await until(async () => assert.equal(await page.evaluate(() => document.activeElement.closest('.ag-row')?.getAttribute('row-id')), 'vectors2'));
    // No method for `copy`, and a value that needs none.
    await start('a_struct');
    assert.ok(await dialog.getByRole('radio', { name: /^Shallow copy/ }).isDisabled());
    assert.ok(await dialog.getByRole('radio', { name: /^Deep copy/ }).isChecked());
    await axe(page, 'duplicate dialog without copy');
    await page.keyboard.press('Escape');
    await dialog.waitFor({ state: 'detached' });
    await start('a_string');
    assert.equal(await dialog.getByRole('radio').count(), 0);
    await page.keyboard.press('Escape');
  },
  'a variable is renamed': async (page) => {
    const dialog = page.locator('dialog');
    const input = dialog.getByLabel('New name');
    const rename = async (from, to) => {
      await page.evaluate((n) => varApi.ensureNodeVisible(varApi.getRowNode(n)), from);
      await row(page, from).focus();
      await page.keyboard.press('Shift+F10');
      await page.getByRole('menuitem', { name: 'Rename…' }).press('Enter');
      await focused(page, { tag: 'INPUT', label: 'New name' });
      assert.equal(await input.inputValue(), from);
      await page.keyboard.type(to);
    };
    const done = async (from, to) => {
      await page.keyboard.press('Enter');
      await message(page, new RegExp(`Renamed ${from} to ${to}$`));
      await dialog.waitFor({ state: 'detached' });
      await until(async () => assert.equal(await page.evaluate(() => document.activeElement.closest('.ag-row')?.getAttribute('row-id')), to));
      assert.ok(!await page.evaluate((n) => scopes[''].vars.has(n), from));
    };
    const all = () => page.evaluate(() => [...document.querySelectorAll('[role="tab"]')].map((t) => t.title));
    const settled = () => until(async () => assert.deepEqual(await page.evaluate(() => [...tabs.entries()].filter(([key, t]) => t.key !== key || t.gone || t.loading).map(([key, t]) => [key, t.key, t.gone, t.loading])), []));
    const show = (title) => page.evaluate((s) => activateTab([...tabs.values()].find((t) => t.rootTitle === s).key), title);
    // Variables of its own, as more of them in the list would hide others.
    await page.evaluate(async () => { for (const [name, value] of [['a_table', 'old_table'], ['a_struct', 'old_tree']]) await request('duplicate', { name, scope: '', value, kind: 'alias' }); });
    const scrollTo = (name) => page.evaluate((n) => varApi.ensureNodeVisible(varApi.getRowNode(n)), name);
    await until(async () => assert.ok(await page.evaluate(() => !!varApi.getRowNode('old_tree'))));
    await scrollTo('old_table');
    await open(page, 'old_table');
    await page.evaluate(() => activeTab().gridApi.applyColumnState({ state: [{ colId: 'col:revenue', sort: 'desc' }] }));
    await until(async () => assert.equal(await page.evaluate(() => activeTab().view?.sort.length), 1));
    await page.evaluate(() => {
      const ref = { name: 'old_table', scope: '' };
      openTab(ref, [{ col: 'region' }], 'old_table.region');
      openPivot(ref, [], 'old_table');
      activeTab().pivot.place({ col: 'region' }, 'rows');
    });
    await show('old_table');
    // A name that is used is refused.
    await rename('old_table', 'a_dict');
    await axe(page, 'rename dialog');
    await page.keyboard.press('Enter');
    await until(async () => assert.equal(await dialog.getByRole('alert').textContent(), 'The name `a_dict` is already used'));
    await page.keyboard.press('ControlOrMeta+a');
    await page.keyboard.type('new_table');
    await done('old_table', 'new_table');
    // The tabs follow, with their sorting and the layout of the pivot table.
    assert.deepEqual(await all(), ['new_table', 'new_table.region', 'new_table pivot']);
    await settled();
    await until(async () => assert.equal(await body(page).locator('.ag-row[row-index="0"] .ag-cell[col-id="col:revenue"]').textContent(), '30.0'));
    assert.equal(await body(page).getByRole('grid').getAttribute('aria-label'), 'new_table');
    assert.equal(await body(page).locator('.info .name').textContent(), 'new_table');
    await axe(page, 'renamed table');
    await show('new_table pivot');
    await until(async () => assert.match(await body(page).locator('.ag-row[row-index="0"]').first().textContent(), /e/));
    await settled();
    await page.evaluate(() => { closeTab(activeTab().key); openPivot({ name: 'new_table', scope: '' }, [], 'new_table'); });
    assert.equal(await page.evaluate(() => activeTab().pivot.layout.rows.length), 1);
    await show('new_table.region');
    await settled();
    // A tab that was asked for under the old name when it changed isn't taken for gone.
    await page.evaluate(async () => {
      const tab = activeTab(), { ask } = tab;
      tab.ask = () => { tab.ask = ask; variableRenamed({ old: 'new_table', new: 'newer' }); variableRenamed({ old: 'newer', new: 'new_table' }); return Promise.reject(Object.assign(new Error('gone'), { gone: true })); };
      await tab.load();
    });
    await settled();
    await page.evaluate(() => [...tabs.keys()].forEach(closeTab));
    // What a tree opens has the new name too. A tab left from a deleted variable of that name goes away.
    await page.evaluate(() => request('duplicate', { name: 'old_tree', scope: '', value: 'new_tree', kind: 'alias' }));
    await page.evaluate(() => openTab({ name: 'new_tree', scope: '' }, [], 'new_tree'));
    await settled();
    await page.evaluate(() => request('delete', { names: ['new_tree'], scope: '' }));
    await until(async () => assert.ok(await page.evaluate(() => activeTab().gone)));
    await scrollTo('old_tree');
    await open(page, 'old_tree');
    await rename('old_tree', 'new_tree');
    await done('old_tree', 'new_tree');
    assert.deepEqual(await all(), ['new_tree']);
    await settled();
    await body(page).getByRole('treeitem').filter({ hasText: 'inner' }).first().locator('.key').dblclick();
    await until(async () => assert.deepEqual(await all(), ['new_tree', 'new_tree.inner']));
    await page.getByRole('tab', { name: 'new_tree', exact: true }).locator('xpath=..').locator('.close').click();
    assert.deepEqual(await all(), ['new_tree.inner']);
  },
  'variables are deleted': async (page) => {
    const dialog = page.locator('dialog');
    // The grid only has the rows in view.
    const scroll = () => page.evaluate(() => varApi.ensureIndexVisible(varApi.getDisplayedRowCount() - 1));
    const start = async (name, item) => {
      await row(page, name).focus();
      await page.keyboard.press('Shift+F10');
      await page.getByRole('menuitem', { name: item, exact: true }).press('Enter');
      await dialog.waitFor();
    };
    const listed = () => page.evaluate(() => [...scopes[''].vars.keys()].filter((n) => n.startsWith('z_')).sort());
    const focusedRow = (want) => until(async () => assert.equal(await page.evaluate(() => document.activeElement.closest('.ag-row')?.getAttribute('row-id')), want));
    await scroll();
    await open(page, 'z_first');
    await start('z_first', 'Delete…');
    assert.match(await dialog.textContent(), /^Delete z_first\?This can't be undone\.Cancel/);
    await axe(page, 'delete dialog');
    await confirm(page, 'Cancel');
    assert.deepEqual(await listed(), ['z_first', 'z_second', 'z_third']);
    await start('z_first', 'Delete…');
    await confirm(page, 'Delete');
    await message(page, /Deleted z_first/);
    await focusedRow('z_second');
    assert.deepEqual(await listed(), ['z_second', 'z_third']);
    assert.ok(await page.evaluate(() => [...tabs.values()].find((t) => t.ref.name === 'z_first').gone));
    // Several, of which one is a constant.
    await row(page, 'z_third').click({ modifiers: ['ControlOrMeta'] });
    await row(page, 'z_second').click({ modifiers: ['ControlOrMeta'] });
    await until(async () => assert.deepEqual(await page.evaluate(() => varSelection.rows().map((n) => n.id)), ['z_second', 'z_third']));
    await start('z_second', 'Delete 2 variables…');
    assert.match(await dialog.textContent(), /^Delete 2 variables\? This can't be undone\. The memory of constants is only freed when Julia restarts\.z_second, z_third/);
    await confirm(page, 'Delete');
    await message(page, /Deleted 2 variables/);
    assert.deepEqual(await listed(), []);
    await focusedRow('x_wide');
  },
  'a new variable is made from a part of a tab': async (page) => {
    const dialog = page.locator('dialog');
    const input = dialog.getByLabel('Name of the new variable');
    const item = (name) => page.getByRole('menuitem', { name });
    const create = async (name) => {
      await input.fill(name);
      await page.keyboard.press('Enter');
      await message(page, new RegExp(`Created ${name}`));
      await dialog.waitFor({ state: 'detached' });
      await until(async () => assert.deepEqual(await page.evaluate(() => varSelection.rows().map((n) => n.id)), [name]));
    };
    // The new variable may have scrolled the list, and the tab that was open before is shown until the new one is.
    const go = async (name) => { await page.evaluate((n) => varApi.ensureNodeVisible(varApi.getRowNode(n)), name); await open(page, name); await until(async () => assert.equal(await page.evaluate(() => activeTab().ref.name), name)); await body(page).locator('.ag-row .ag-cell').first().waitFor(); };
    const type = (name) => page.evaluate((n) => scopes[''].vars.get(n).type, name);
    // A whole column, from its header.
    await go('a_table');
    const header = body(page).locator('.ag-header-cell[role="columnheader"][col-id="col:revenue"]');
    await header.focus();
    await page.keyboard.press('Shift+F10');
    await item('New variable from…').press('Enter');
    await item('Column').press('Enter');
    await focused(page, { tag: 'INPUT', label: 'Name of the new variable' });
    assert.equal(await input.inputValue(), 'a_table_revenue');
    assert.ok(await dialog.getByRole('radio', { name: /^Alias: Vector\{Float64\}/ }).isChecked());
    assert.equal(await dialog.getByRole('radio').count(), 2);      // a deep copy of numbers is no different
    await axe(page, 'new variable dialog');
    await create('x_column');
    assert.equal(await type('x_column'), 'Vector{Float64}');
    // What a filter leaves, and its mask.
    await go('a_table');
    await page.evaluate(() => activeTab().gridApi.setFilterModel({ 'col:region': { filterType: 'text', type: 'equals', filter: 'n' } }));
    await until(async () => assert.match(await body(page).textContent(), /10 of 30 rows shown/));
    for (const [label, name] of [['All rows shown', 'x_filtered'], ['Mask of the filter', 'x_mask']]) {
      await header.focus();
      await page.keyboard.press('Shift+F10');
      await item('New variable from…').press('Enter');
      await item(label).press('Enter');
      await input.waitFor();
      if (name === 'x_mask') {
        assert.equal(await dialog.getByRole('radio').count(), 0);
        assert.match(await dialog.textContent(), /Type: BitVector/);
        await axe(page, 'dialog without choices');
      }
      await create(name);
    }
    await until(async () => assert.match(await page.evaluate(() => scopes[''].vars.get('x_filtered').size), /^10×4/));
    // A part of a column of a matrix, as a vector or a matrix.
    await go('a_matrix');
    await body(page).locator('.ag-row[row-index="1"] .ag-cell').nth(1).click();
    await page.keyboard.press('Shift+ArrowDown');
    await page.keyboard.press('Shift+F10');
    await item('New variable from…').press('Enter');
    await item('Selected 2×1 cells').press('Enter');
    assert.ok(await dialog.getByRole('radio', { name: 'Vector', exact: true }).isChecked());
    assert.ok(await dialog.getByRole('radio', { name: /^View: SubArray/ }).isChecked());
    await dialog.getByRole('radio', { name: /^Shallow copy: Vector/ }).check();
    await dialog.getByRole('radio', { name: 'Vector', exact: true }).focus();
    await page.keyboard.press('ArrowDown');
    await until(async () => assert.equal(await page.evaluate(() => document.activeElement.value), 'matrix'));
    assert.ok(await dialog.getByRole('radio', { name: /^Shallow copy: Matrix/ }).isChecked());
    const [shape, kind] = await dialog.locator('fieldset').evaluateAll((l) => l.map((n) => n.getBoundingClientRect()));
    assert.ok(kind.top >= shape.bottom);      // below each other
    await axe(page, 'dialog with shapes');
    await create('x_part');
    assert.equal(await type('x_part'), 'Matrix{Float64}');
    // A cell. Closing the dialog gives the focus back.
    await go('a_matrix');
    await body(page).locator('.ag-row[row-index="1"] .ag-cell').nth(1).click();
    await page.keyboard.press('Shift+F10');
    await item('New variable from…').press('Enter');
    await item('Cell').press('Enter');
    await input.waitFor();
    assert.match(await dialog.textContent(), /a_matrix\[2, 1\].*Type: Float64/);
    await page.keyboard.press('Escape');
    await dialog.waitFor({ state: 'detached' });
    await until(async () => assert.ok((await focus(page)).row));
  },
  'a new variable takes the place of a tab': async (page) => {
    const dialog = page.locator('dialog');
    const input = dialog.getByLabel('Name of the new variable');
    const titles = () => page.evaluate(() => [...document.querySelectorAll('[role="tab"]')].map((t) => t.title));
    const shows = (name) => until(async () => assert.equal(await page.evaluate(() => activeTab().desc && activeTab().ref.name + JSON.stringify(activeTab().path)), `${name}[]`));
    const convert = async (name) => {
      await page.locator('[role="tab"][aria-selected="true"]').focus();
      await page.keyboard.press('Shift+F10');
      await page.getByRole('menuitem', { name: 'New variable from this tab…' }).press('Enter');
      await input.waitFor();
      const start = await input.inputValue();
      await input.fill(name);
      await page.keyboard.press('Enter');
      await dialog.waitFor({ state: 'detached' });
      await shows(name);
      return start;
    };
    // A block of a table, between two other tabs, keeps its place and its sorting.
    await open(page, 'a_table');
    await body(page).locator('.ag-row[row-index="0"] .ag-cell[col-id="col:region"]').click();
    for (const key of ['Shift+ArrowDown', 'Shift+ArrowDown', 'Shift+ArrowRight', 'Shift+F10']) await page.keyboard.press(key);
    await page.getByRole('menuitem', { name: 'Open 3×2 selection in new tab' }).press('Enter');
    await until(async () => assert.equal(await page.evaluate(() => activeTab().path.length && activeTab().desc?.nrows), 3));
    await page.evaluate(() => { const t = activeTab().key; openTab({ name: 'a_matrix', scope: '' }, [], 'a_matrix'); activateTab(t); });
    await page.evaluate(() => activeTab().gridApi.applyColumnState({ state: [{ colId: 'col:revenue', sort: 'desc' }] }));
    await until(async () => assert.equal(await page.evaluate(() => activeTab().view?.sort.length), 1));
    assert.equal(await convert('y_block'), 'a_table_part');
    assert.deepEqual(await titles(), ['a_table', 'y_block', 'a_matrix']);
    await focused(page, { role: 'tab', label: 'y_block' });
    await until(async () => assert.equal(await body(page).locator('.ag-row[row-index="0"] .ag-cell[col-id="col:revenue"]').textContent(), '3.0'));
    assert.deepEqual(await page.evaluate(() => varSelection.rows().map((n) => n.id)), ['y_block']);
    await axe(page, 'tab of a new variable');
    // A tab of a whole variable has no such item.
    await page.keyboard.press('Shift+F10');
    await page.getByRole('menuitem', { name: /Ctrl\+W/ }).waitFor();
    assert.equal(await page.getByRole('menuitem', { name: 'New variable from this tab…' }).count(), 0);
    await page.keyboard.press('Escape');
    // A column, a row and a cell.
    for (const [path, name, start] of [[[{ col: 'n' }], 'y_column', 'a_table_n'], [[{ row: 2 }], 'y_row', 'a_table_row'], [[{ t: [2, 1] }], 'y_cell', 'a_table_cell']]) {
      await page.evaluate((p) => openTab({ name: 'a_table', scope: '' }, p, 'a part'), path);
      await until(async () => assert.ok(await page.evaluate(() => activeTab().title === 'a part' && !!activeTab().desc)));
      assert.equal(await convert(name), start);
    }
    await until(async () => assert.deepEqual(await page.evaluate(() => ['y_column', 'y_row'].map((n) => scopes[''].vars.get(n).size)), ['30', '1×4']));
  },
  'a value of a dictionary is edited in a tree': async (page) => {
    await open(page, 'small_dict');
    const shows = (text) => until(async () => assert.ok((await body(page).locator('[role="treeitem"] .val').first().textContent()).endsWith(text)));
    await body(page).locator('[role="treeitem"]').first().focus();
    await page.keyboard.press('F2');
    await body(page).locator('.fieldeditor').fill('0.25');
    await page.keyboard.press('Enter');
    await shows(' 0.25');
  },
  'a cell is edited in its own tab': async (page) => {
    await open(page, 'styled_cells');
    await body(page).locator('.ag-cell[col-id="c0"]', { hasText: 'lia' }).click({ button: 'right' });
    await page.getByRole('menuitem', { name: 'Open cell in new tab' }).click();
    const shown = body(page).getByLabel('Value of styled_cells[2]');
    await shown.waitFor();
    await button(page, 'Edit').click();
    await button(page, 'Font face').click();
    await body(page).getByLabel('slant', { exact: true }).selectOption('italic');
    await body(page).getByLabel('Preview').locator('span[style*="italic"]').waitFor();
    await button(page, 'Save').click();
    await shown.locator('span[style*="italic"]').waitFor();
  },
  'the elements of an iterator are read when asked for': async (page) => {
    await open(page, 'a_generator');
    await button(page, 'Read elements').press('Enter');
    await body(page).locator('.ag-row .ag-cell', { hasText: /^9$/ }).waitFor();
    assert.equal(await page.getByRole('tab', { name: 'a_generator elements' }).count(), 1);
  },
  'the arrow keys work in a tree': async (page) => {
    await open(page, 'a_struct');
    await body(page).locator('[role="treeitem"]').first().focus();
    await page.keyboard.press('ArrowDown');
    await focused(page, { role: 'treeitem', label: 'inner' });
    const item = body(page).locator('[role="treeitem"]').nth(1);
    assert.equal(await item.getAttribute('aria-expanded'), 'false');
    await page.keyboard.press('ArrowRight');
    await until(async () => assert.equal(await item.locator('[role="treeitem"]').count(), 2));
    await page.keyboard.press('ArrowRight');
    assert.equal((await focus(page)).label, 'a');
    await page.keyboard.press('ArrowLeft');
    assert.equal((await focus(page)).label, 'inner');
    await page.keyboard.press('ArrowLeft');
    assert.equal(await item.getAttribute('aria-expanded'), 'false');
    await page.keyboard.press('End');
    assert.equal((await focus(page)).label, 'opts');
    await page.keyboard.press('Enter');
    await focused(page, { role: 'tab', label: 'a_struct.opts' });
  },
  'constants and declared types are marked': async (page) => {
    const type = (name) => page.locator(`#vargrid .ag-row[row-id="${name}"] .ag-cell[col-id="type"]`).textContent();
    assert.equal(await type('a_const'), 'const Int64');
    assert.equal(await type('declared'), '::Int64');
    assert.equal(await type('a_string'), 'String');
    await row(page, 'declared').dblclick();
    await body(page).locator('.info .type').filter({ hasText: '::Int64' }).waitFor();
    await button(page, 'Edit').click();
    await page.keyboard.type('2.5');
    await page.keyboard.press('Enter');
    await until(async () => assert.match(await page.locator('.toast').textContent(), /is declared as/));
    await page.locator('#filter').fill('::');            // found by how it is declared
    await row(page, 'a_const').waitFor({ state: 'hidden' });
    assert.ok(await row(page, 'declared').isVisible());
  },
  'cells are pasted, filled and cleared': async (page) => {
    await open(page, 'pasted_matrix');
    await cellAt(page, 1, 'c1').click();
    await paste(page, '1\t2\r\n3\t4\r\n');
    await confirm(page, 'Paste');
    await message(page, /Pasted 2×2 cells/);
    await shows(page, [[1, 'c1', '1'], [1, 'c2', '2'], [2, 'c1', '3'], [2, 'c2', '4'], [0, 'c0', '0'], [3, 'c3', '0']]);
    // What was pasted is selected, and a single value fills the selection.
    await until(async () => assert.equal(await body(page).locator('.ag-cell.selected').count(), 4));
    await paste(page, '7');
    await confirm(page, 'Paste');
    await message(page, /Filled 2×2 cells/);
    await shows(page, [[1, 'c1', '7'], [2, 'c2', '7'], [1, 'c3', '0']]);
    // Nothing is changed if one of them doesn't fit, or the block doesn't.
    await paste(page, '1\t2\nx\t4');
    await confirm(page, 'Paste');
    await message(page, /Row 3, column 2: `x` isn't a valid Int64. No cell was changed/);
    await paste(page, Array(300).fill('5').join('\n'));
    await confirm(page, 'Paste');
    await message(page, /goes past the edge/);
    await paste(page, '1\t2\n3');
    await message(page, /same number of cells/);
    await page.keyboard.press('Delete');
    await axe(page, 'confirm dialog');
    await confirm(page, 'Clear');
    await message(page, /can't be empty/);
    // Nothing is sent if the user cancels.
    await paste(page, '0\t0\n0\t0');
    await page.keyboard.press('Escape');
    await page.locator('dialog').waitFor({ state: 'detached' });
    await until(async () => assert.ok((await focus(page)).row));
    // Nor if the tooltip of the cell under the mouse is open, which Escape would close otherwise.
    await until(async () => {                    // an update of the grid may close it
      await cellAt(page, 3, 'c3').hover();
      await cellAt(page, 1, 'c1').hover();
      await page.locator('.ag-tooltip:not(.ag-tooltip-hiding)').first().waitFor({ timeout: 1000 });
    });
    await paste(page, '0\t0\n0\t0');
    await page.keyboard.press('Escape');
    await page.locator('dialog').waitFor({ state: 'detached' });
    await until(async () => assert.ok((await focus(page)).row));
    // The focus goes back to the cell also if the rows were drawn again meanwhile.
    await paste(page, '0\t0\n0\t0');
    await page.evaluate(() => activeTab().gridApi.redrawRows());
    await page.keyboard.press('Escape');
    await until(async () => assert.equal((await focus(page)).row, '1'));
    // What changed while the dialog was open is not overwritten.
    await paste(page, '0\t0\n0\t0');
    await page.evaluate(() => request('set_cells', { ...activeTab().ref, path: [], range: { r0: 1, r1: 2, cols: [1] }, value: '9', version: activeTab().desc.version }));
    await confirm(page, 'Paste');
    await message(page, /changed since/);
    await shows(page, [[1, 'c1', '9'], [2, 'c2', '7']]);
    await page.evaluate(() => request('set_cells', { ...activeTab().ref, path: [], range: { r0: 1, r1: 2, cols: [1] }, value: '7', version: activeTab().desc.version }));
    await shows(page, [[1, 'c1', '7'], [2, 'c2', '7']]);
    // From the menu, with the keyboard.
    await page.keyboard.press('Shift+F10');
    await page.getByRole('menuitem', { name: 'Fill 2×2 cells…' }).press('Enter');
    await focused(page, { tag: 'INPUT' });
    await axe(page, 'fill dialog');
    await page.keyboard.type('8');
    await page.keyboard.press('Enter');
    await shows(page, [[1, 'c1', '8'], [2, 'c2', '8']]);
    await until(async () => assert.ok((await focus(page)).row));
    // Past the last column of this page of them, and into rows that aren't loaded.
    await page.evaluate(() => activeTab().gridApi.ensureColumnVisible('c99'));
    await cellAt(page, 0, 'c99').click();
    await paste(page, Array(250).fill('5\t6').join('\n'));
    await confirm(page, 'Paste');
    await message(page, /Pasted 250×2 cells/);
    const sum = () => page.evaluate(async () => (await request('slice', { ...activeTab().ref, path: [], r0: 240, r1: 260, c0: 99, c1: 102 })).rows.flat().reduce((a, b) => a + b));
    await until(async () => assert.equal(await sum(), 110));
  },
  'cells are pasted into the rows shown of a sorted table': async (page) => {
    await open(page, 'pasted_table');
    await body(page).locator('[role="columnheader"][col-id="col:k"]').click();
    await shows(page, [[0, 'col:k', '1'], [2, 'col:k', '3']]);
    await cellAt(page, 1, 'col:word').click();
    await paste(page, 'two\t\nthree\t33\n');
    await confirm(page, 'Paste');
    await message(page, /Pasted 2×2 cells/);
    await shows(page, [[0, 'col:word', 'a'], [1, 'col:word', 'two'], [1, 'col:gap', 'missing'], [2, 'col:word', 'three'], [2, 'col:gap', '33']]);
    // Delete clears the focused cell only, as rows may have moved.
    await cellAt(page, 2, 'col:gap').click();
    await page.keyboard.press('Delete');
    await message(page, /Cleared the cell/);
    await shows(page, [[2, 'col:gap', 'missing'], [0, 'col:gap', '10']]);
  },
  'a column is renamed and keeps how it is shown': async (page) => {
    await open(page, 'renamed');
    const header = (col) => body(page).locator(`.ag-header-cell[col-id="${col}"]`).first();
    const rename = async (col, name) => {
      await page.evaluate((id) => activeTab().gridApi.setFocusedHeader(id), col);
      await page.keyboard.press('Shift+F10');
      await page.locator('.menu').getByRole('menuitem', { name: 'Rename column…' }).press('Enter');
      await focused(page, { tag: 'INPUT' });
      await page.keyboard.type(name);   // in place of the old name, which is selected
    };
    // Sorted by one column, filtered by another, with a number format, an order, a width and a summary.
    await page.evaluate(() => {
      const tab = activeTab();
      tab.formats.set('col:x', 'commas');
      tab.gridApi.applyColumnState({ state: [{ colId: 'col:k', sort: 'asc' }] });
      tab.gridApi.setFilterModel({ 'col:x': { filterType: 'number', type: 'greaterThan', filter: 1 } });
      tab.gridApi.setColumnWidths([{ key: 'col:x', newWidth: 200 }]);
      tab.gridApi.moveColumns(['col:x'], 1);
      tab.openSummary(2);
      openPivot(tab.ref, [], tab.title);
    });
    const pivotShows = (name, sum) => until(async () => {
      assert.ok((await body(page).locator('.pivotpane').textContent()).includes(name));
      assert.ok((await body(page).locator('.ag-cell').allTextContents()).includes(sum));
    });
    await until(() => page.evaluate(() => { if (!activeTab().pivot.fields.length) throw new Error('no fields yet'); }));
    await page.evaluate(() => activeTab().pivot.place({ col: 'x' }, 'values'));
    await pivotShows('Sum of x', '4.5');
    await page.evaluate(() => activateTab(tabKey(activeTab().ref, [])));
    await shows(page, [[0, 'col:k', '1'], [1, 'col:k', '2']]);
    const state = () => page.evaluate(() => {
      const { gridApi, view, formats, summary } = activeTab();
      return { view, formats: [...formats], summary: summary.name, order: gridApi.getAllGridColumns().map((c) => c.getColId()), width: gridApi.getColumn('col:new x')?.getActualWidth() };
    });
    await rename('col:x', 'new x');
    await axe(page, 'rename dialog');
    await page.keyboard.press('Enter');
    await message(page, /Renamed x to new x/);
    await until(async () => assert.deepEqual(await state(), {
      view: { sort: [{ col: 0, desc: false }], filter: [{ col: 2, model: { filterType: 'number', type: 'greaterThan', filter: 1 } }] },
      formats: [['col:new x', 'commas']], summary: 'new x', order: ['_r', 'col:new x', 'col:k', 'col:word', 'col:y'], width: 200,
    }));
    await shows(page, [[0, 'col:k', '1'], [1, 'col:k', '2']]);
    await until(async () => assert.match((await focus(page)).label, /new x/));
    // The sorted one too.
    await rename('col:k', 'key');
    await page.keyboard.press('Enter');
    await shows(page, [[0, 'col:key', '1'], [1, 'col:key', '2']]);
    assert.deepEqual((await state()).view.sort, [{ col: 0, desc: false }]);
    await rename('col:key', 'word');
    await page.keyboard.press('Enter');
    await message(page, /There already is a column `word`/);
    await header('col:key').waitFor();
    // The pivot table sums the same column.
    await page.evaluate(() => openPivot(activeTab().ref, [], activeTab().title));
    await pivotShows('Sum of new x', '4.5');
    // A table that can't be renamed doesn't offer it.
    await open(page, 'a_table');
    await body(page).locator('.ag-header-cell[col-id="col:n"]').first().click({ button: 'right' });
    await page.locator('.menu').waitFor();
    assert.equal(await page.locator('.menu').getByRole('menuitem', { name: 'Rename column…' }).count(), 0);
  },
  'an enum to fill cells with is picked from a list': async (page) => {
    await open(page, 'filled');
    await cellAt(page, 0, 'c0').click();
    await page.keyboard.press('Shift+ArrowDown');
    await page.keyboard.press('Shift+F10');
    await page.getByRole('menuitem', { name: 'Fill 2×1 cells…' }).press('Enter');
    await page.locator('dialog select').selectOption('blue');
    await page.locator('dialog').getByRole('button', { name: 'Fill' }).click();
    await shows(page, [[0, 'c0', 'blue'], [1, 'c0', 'blue'], [2, 'c0', 'green']]);
  },
  'an enum is picked from a list': async (page) => {
    const item = (name) => page.locator('.menu').getByRole('menuitem', { name });
    const changed = (text) => until(async () => assert.match(await body(page).textContent(), text));
    // A field, with the keyboard.
    await open(page, 'a_pen');
    await body(page).locator('[role="treeitem"]').first().focus();
    await page.keyboard.press('F2');
    await until(async () => assert.match((await focus(page)).label, /✓ .*green/));   // the value it has
    await axe(page, 'list of values');
    await page.keyboard.press('Escape');
    await focused(page, { role: 'treeitem', label: 'color' });
    await page.keyboard.press('F2');
    await item(/blue/).waitFor();
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('Enter');
    await changed(/blue/);
    await focused(page, { role: 'treeitem', label: 'color' });
    // A variable.
    await row(page, 'an_enum').dblclick();
    await button(page, 'Edit').click();
    await item(/red/).click();
    await until(async () => assert.match(await body(page).locator('pre').first().textContent(), /red/));
    await focused(page, { label: 'Edit' });
    await button(page, 'Edit').click();
    await item(/green/).click();
    await until(async () => assert.match(await body(page).locator('pre').first().textContent(), /green/));
    // A cell.
    await open(page, 'enums');
    const cell = body(page).locator('.ag-cell[col-id="c0"]').first();
    await until(async () => assert.match(await cell.textContent(), /red/));   // it can't be edited before
    await cell.dblclick();
    await cell.locator('.ag-cell-editor').click();
    await page.locator('.ag-select-list .ag-list-item').filter({ hasText: 'blue' }).click();
    await until(async () => assert.match(await cell.textContent(), /blue/));
  },
  'a field is edited in a tree': async (page) => {
    await openSettings(page);
    const editor = body(page).locator('.fieldeditor');
    const shows = (text) => until(async () => assert.ok((await body(page).locator('[role="treeitem"] [role="treeitem"] .val').first().textContent()).endsWith(text)));
    const edit = async (text) => { await page.keyboard.press('F2'); await editor.waitFor(); await page.keyboard.type(text); };
    await edit('0.25');
    await page.keyboard.press('Escape');
    await focused(page, { role: 'treeitem', label: 'rate' });
    await shows(' 0.5');
    await edit('oops');
    await page.keyboard.press('Enter');
    await until(async () => assert.match(await page.locator('body').textContent(), /isn't a valid/));
    await page.keyboard.press('Control+A');
    await page.keyboard.type('0.25');
    await page.keyboard.press('Enter');
    await shows(' 0.25');
    await focused(page, { role: 'treeitem', label: 'rate' });
    // Leaving the editor saves, as in a grid.
    await edit('0.75');
    await page.locator('#filter').focus();
    await shows(' 0.75');
    // The `const` field has neither the key nor the menu item.
    await until(async () => {                    // the tree may still be drawn again after the edit
      await body(page).locator('[role="treeitem"] [role="treeitem"]').nth(2).focus();
      await page.keyboard.press('F2');
      await page.keyboard.press('Shift+F10');
      assert.ok(await page.locator('.menu').isVisible());
    });
    assert.equal(await page.getByRole('menuitem', { name: 'Edit value' }).count() + await editor.count(), 0);
    await page.keyboard.press('Escape');
    // In a tab of its own.
    await body(page).locator('[role="treeitem"] [role="treeitem"]').nth(1).focus();
    await page.keyboard.press('Enter');
    await button(page, 'Edit').click();
    await body(page).locator('textarea.editor').fill('second');
    await button(page, 'Save').click();
    await until(async () => assert.match(await body(page).locator('.text').textContent(), /second/));
  },
  'a tree keeps the focus while it is drawn again': async (page) => {
    await openSettings(page);
    const kept = await page.evaluate(async () => {
      const tab = activeTab(), { tree } = tab;
      let lost = 0;
      const watch = new MutationObserver(() => { if (!document.activeElement.matches('[role="treeitem"] [role="treeitem"]')) lost++; });
      watch.observe(tab.content, { childList: true, subtree: true });
      tab.markStale(true);
      while (tab.tree === tree) await new Promise((r) => setTimeout(r, 5));
      await new Promise((r) => setTimeout(r, 200));
      return { lost, label: document.activeElement.querySelector('.key').textContent };
    });
    assert.deepEqual(kept, { lost: 0, label: 'rate' });
  },
  'a tree has one tab stop, and a menu': async (page) => {
    await open(page, 'a_struct');
    assert.equal(await body(page).locator('[role="treeitem"][tabindex="0"]').count(), 1);
    await body(page).locator('[role="treeitem"]').first().focus();
    await page.keyboard.press('Shift+F10');
    await focused(page, { role: 'menuitem', label: 'Open' });
    await page.keyboard.press('Escape');
    await focused(page, { role: 'treeitem' });
  },
  'a tree keeps the focus when it changes': async (page) => {
    await open(page, 'a_struct');
    await body(page).locator('[role="treeitem"]').nth(2).focus();
    await page.evaluate(() => { const tab = activeTab(); tab.desc = { ...tab.desc, size: 'other' }; tab.markStale(); });
    await page.waitForTimeout(300);
    await focused(page, { role: 'treeitem' });
    assert.equal((await focus(page)).label, 'opts');
  },
  'a page of a tree gets the focus': async (page) => {
    await open(page, 'a_dict');
    await button(page, 'Next entries').first().focus();
    await page.keyboard.press('Enter');
    await until(async () => assert.equal(await page.evaluate(() => Number(document.activeElement.getAttribute('aria-posinset')) - activeTab().desc.pagesize), 1));
  },
  'headers have a menu': async (page) => {
    await open(page, 'a_table');
    await body(page).locator('.ag-header-cell[role="columnheader"][col-id="col:revenue"]').focus();
    await page.keyboard.press('Shift+F10');
    await focused(page, { role: 'menuitem', label: 'Open column in new tab' });
  },
  'cells and the list of variables have a menu': async (page) => {
    await row(page, 'a_matrix').click();
    await page.keyboard.press('ContextMenu');
    await focused(page, { role: 'menuitem', label: 'Open' });
    await page.keyboard.press('Enter');
    const cell = body(page).locator('.ag-cell').nth(2);
    await until(async () => assert.match(await cell.textContent(), /\d/));      // it has another menu before
    await cell.click();
    await page.keyboard.press('Shift+F10');
    await focused(page, { role: 'menuitem', label: 'Open cell in new tab' });
    // The menu for the format opens from this one, and gives the focus back to the cell.
    await page.getByRole('menuitem', { name: 'Number format…' }).press('Enter');
    await page.keyboard.press('Escape');
    await until(async () => assert.ok((await focus(page)).row));
  },
  'Tab leaves a grid, in both directions': async (page) => {
    await open(page, 'a_vector');
    const inCells = () => page.evaluate(() => !!document.activeElement.closest('.tabbody.active .ag-cell'));
    await body(page).locator('.ag-cell').nth(5).click();
    assert.ok(await inCells());
    await page.keyboard.press('Tab');
    assert.ok(!await inCells());
    await body(page).locator('.ag-cell').nth(5).click();
    await page.keyboard.press('Shift+Tab');
    assert.ok(!await inCells());
  },
  'headers are sorted, moved and resized with the keyboard': async (page) => {
    await open(page, 'a_table');
    const header = (id) => body(page).locator(`[role="columnheader"][col-id="col:${id}"]`);
    const at = async () => Number(await header('revenue').getAttribute('aria-colindex'));
    const width = async () => (await header('revenue').boundingBox()).width;
    await header('revenue').focus();
    await page.keyboard.press('Enter');
    await until(async () => assert.equal(await header('revenue').getAttribute('aria-sort'), 'ascending'));
    await header('region').focus();
    await page.keyboard.press('Shift+Enter');
    await until(async () => assert.equal(await page.evaluate(() => activeTab().view?.sort.length), 2));
    await header('revenue').focus();
    const before = await width();
    await page.keyboard.press('Alt+ArrowRight');
    await until(async () => assert.ok(await width() > before));
    const place = await at();
    await page.keyboard.press('Shift+ArrowRight');
    await until(async () => assert.equal(await at(), place + 1));
  },
  'columns are moved and resized without a drag': async (page) => {
    await open(page, 'a_table');
    const pick = (name) => page.getByRole('menuitem', { name, exact: true }).click();
    const check = async (header) => {
      const at = async () => Number(await header.getAttribute('aria-colindex'));
      const width = async () => Math.round((await header.boundingBox()).width);
      await header.click({ button: 'right' });
      await pick('Move or resize…');
      const place = await at();
      await pick('Move right');
      await until(async () => assert.equal(await at(), place + 1));
      await pick('Move left');
      await until(async () => assert.equal(await at(), place));
      for (let i = 0; i < 5; i++) await pick('Move left');   // stops at the first place
      const first = await at();
      await pick('Move left');
      assert.equal(await at(), first);
      const before = await width();
      await pick('Wider');
      await pick('Wider');
      await until(async () => assert.equal(await width(), before + 40));
      await pick('Narrower');
      await until(async () => assert.equal(await width(), before + 20));
      for (let i = 0; i < 30; i++) await pick('Narrower');
      assert.ok(await width() >= 50);
      await pick('Fit to contents');
      await page.keyboard.press('Escape');
      assert.equal(await page.locator('.menu').count(), 0);
      return first;
    };
    assert.equal(await check(body(page).locator('[role="columnheader"][col-id="col:revenue"]')), 2);   // after the row numbers
    assert.equal(await check(page.locator('#vargrid [role="columnheader"][col-id="preview"]')), 1);
    const corner = body(page).locator('[role="columnheader"][col-id="_r"]');
    const before = (await corner.boundingBox()).width;
    await corner.click({ button: 'right' });
    await pick('Resize…');
    await pick('Wider');
    await until(async () => assert.equal((await corner.boundingBox()).width, before + 20));
  },
  'the arrow keys and Enter get to a filter, and Escape out of it': async (page) => {
    await open(page, 'a_table');
    await body(page).locator('.ag-row[row-index="0"] .ag-cell[col-id="col:revenue"]').click();
    await page.keyboard.press('ArrowUp');
    await until(async () => assert.ok(await page.evaluate(() => document.activeElement.matches('.ag-floating-filter'))));
    await page.keyboard.press('Enter');
    await until(async () => assert.equal((await focus(page)).tag, 'INPUT'));
    await page.keyboard.press('Escape');
    await until(async () => assert.ok(await page.evaluate(() => document.activeElement.matches('.ag-floating-filter'))));
    await page.keyboard.press('ArrowUp');
    await until(async () => assert.equal((await focus(page)).role, 'columnheader'));
  },
  'Tab goes to the next cell while editing': async (page) => {
    await open(page, 'a_matrix');
    await body(page).locator('.ag-row[row-index="0"] .ag-cell[col-id="c0"]').click();
    await page.keyboard.press('Enter');
    await until(async () => assert.equal((await focus(page)).tag, 'INPUT'));
    await page.keyboard.press('Tab');
    await until(async () => assert.equal(await page.evaluate(() => document.activeElement.closest('.tabbody.active .ag-cell')?.getAttribute('col-id')), 'c1'));
  },
  'Tab goes from the headers to the cells': async (page) => {
    await open(page, 'wide');
    await body(page).locator('[role="columnheader"][col-id="c0"]').focus();
    await page.keyboard.press('Tab');
    await until(async () => assert.ok(await page.evaluate(() => !!document.activeElement.closest('.tabbody.active .ag-cell'))));
  },
  'Tab gets from one end of the page to the other': async (page) => {
    await open(page, 'a_vector');
    await page.locator('#filter').focus();
    const seen = [];
    for (let i = 0; i < 30 && seen.at(-1) !== 'Docs'; i++) {
      await page.keyboard.press('Tab');
      seen.push((await focus(page)).label);
    }
    assert.ok(seen.includes('a_vector') && seen.at(-1) === 'Docs', seen.join(' | '));
  },
  'the arrow keys go between tabs, and Delete closes one': async (page) => {
    await open(page, 'a_string');
    await open(page, 'a_struct');
    await page.getByRole('tab', { name: 'a_struct' }).focus();
    await page.keyboard.press('ArrowLeft');
    await focused(page, { role: 'tab', label: 'a_string' });
    assert.equal(await page.getByRole('tab', { selected: true }).textContent(), 'a_string');
    const panel = await page.getByRole('tab', { name: 'a_string' }).getAttribute('aria-controls');
    assert.ok(await page.locator(`#${panel}`).isVisible());
    await page.keyboard.press('Shift+F10');
    await focused(page, { role: 'menuitem', label: 'Move rightCtrl+Shift+PgDn' });
    await page.keyboard.press('Escape');
    await focused(page, { role: 'tab' });
    await page.keyboard.press('Delete');
    await focused(page, { role: 'tab', label: 'a_struct' });
    await page.keyboard.press('Delete');
    await focused(page, { tag: 'INPUT', label: 'Filter variables' });
  },
  'a click opens a temporary tab, which the next one replaces': async (page) => {
    const names = async (want) => until(async () => assert.deepEqual(await page.locator('.tab .label').allTextContents(), want));
    const temporary = async (want) => until(async () => assert.deepEqual(await page.locator('.tab.temporary .label').allTextContents(), want));
    const click = (name) => row(page, name).click();
    await click('a_string');
    await names(['a_string']);
    await temporary(['a_string']);
    assert.equal(await page.locator('.tab .label').evaluate((n) => getComputedStyle(n).fontStyle), 'italic');
    assert.equal(await page.getByRole('tab').getAttribute('aria-description'), 'Temporary tab.');
    await click('a_struct');
    await body(page).locator('.tree').waitFor();
    await names(['a_struct']);
    // A double click keeps it, on the variable or on the tab.
    await row(page, 'a_struct').dblclick();
    await temporary([]);
    await click('a_matrix');
    await names(['a_struct', 'a_matrix']);
    await page.getByRole('tab', { name: 'a_matrix' }).dblclick();
    await temporary([]);
    assert.equal(await page.getByRole('tab', { name: 'a_matrix' }).getAttribute('aria-description'), null);
    // One that is open is shown, and stays as it is.
    await click('a_struct');
    await names(['a_struct', 'a_matrix']);
    await until(async () => assert.equal(await page.getByRole('tab', { selected: true }).textContent(), 'a_struct'));
    await temporary([]);
    // With the keyboard: the focus stays in the list.
    await click('a_dict');
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press(' ');
    await until(async () => {
      const shown = await page.locator('.tab.temporary .label').allTextContents();
      assert.ok(shown.length === 1 && shown[0] !== 'a_dict');
    });
    assert.ok(await page.evaluate(() => !!document.activeElement.closest('#vargrid')));
    await page.keyboard.press('Enter');
    await temporary([]);
    await page.getByRole('tab', { selected: true }).press('Delete');
    // The menu, an edit and the other pane keep it.
    await click('a_dict');
    await page.getByRole('tab', { name: 'a_dict' }).click({ button: 'right' });
    await page.getByRole('menuitem', { name: 'Keep open' }).click();
    await temporary([]);
    await click('a_string');
    await button(page, 'Edit').click();
    await temporary([]);
    await page.keyboard.press('Escape');
    await click('a_vector');
    const cell = body(page).locator('.ag-cell[col-id="c0"]').first();
    await until(async () => assert.match(await cell.textContent(), /\d/));      // it can't be edited before
    await cell.dblclick();
    await temporary([]);
    await page.keyboard.press('Escape');
    await click('wide');
    await page.getByRole('tab', { name: 'wide' }).click({ button: 'right' });
    await page.getByRole('menuitem', { name: 'Split right' }).click();
    await page.locator('#divider').waitFor();
    await temporary([]);
    // Each pane has its own, and a pane with nothing else stays.
    await click('bits');
    await temporary(['bits']);
    await page.locator('.tab', { hasText: 'wide' }).locator('.close').click();
    await temporary(['bits']);
    await click('slices');
    await names(['a_struct', 'a_matrix', 'a_dict', 'a_string', 'a_vector', 'slices']);
    assert.equal(await page.locator('.pane').count(), 2);
  },
  'variables clicked quickly leave one tab': async (page) => {
    const count = await page.evaluate(async () => {
      for (const name of ['a_table', 'a_matrix', 'a_struct', 'wide', 'a_vector']) openTab(varRef(name), [], name, true);
      await new Promise((r) => setTimeout(r, 500));
      return document.querySelectorAll('.tabbody').length;
    });
    assert.equal(count, 1);
    await body(page).locator('.ag-row .ag-cell').first().waitFor();
  },
  'the × closes a tab': async (page) => {
    await open(page, 'a_string');
    await page.locator('.tab .close').click();
    assert.equal(await page.getByRole('tab').count(), 0);
  },
  'buttons keep the focus when they redraw what they are in': async (page) => {
    await open(page, 'wide');
    await button(page, 'Next columns').focus();
    await page.keyboard.press('Enter');
    await focused(page, { label: 'Next columns' });
    await page.keyboard.press('Enter');   // the last page, so there is no next one
    await focused(page, { label: 'Previous columns' });
  },
  'a row and column are gone to': async (page) => {
    // The tab before it is active until the new one is there.
    const shown = (name) => page.waitForFunction((n) => activeTab().title === n && activeTab().desc, name);
    await open(page, 'a_vector');
    await button(page, 'Go to…').click();
    assert.equal(await page.locator('dialog input').count(), 1);   // a vector has no columns
    await page.keyboard.press('Escape');
    await focused(page, { label: 'Go to…' });
    await goTo(page, '9000');
    await at(page, 8999, 'c0');
    await shows(page, [[8999, 'c0', '9000.0']]);
    // A column on another page, with and without a row.
    await open(page, 'wide');
    await shown('wide');
    await goTo(page, '4', '250');
    await at(page, 3, 'c249');
    await goTo(page, '', '120');
    await at(page, 3, 'c119');
    await goTo(page, '2');
    await at(page, 1, 'c119');
    // What isn't there leaves the dialog open, to type something else.
    await goTo(page, '6', '1');
    await until(async () => assert.match(await page.locator('dialog .problem').textContent(), /^There is no row 6/));
    await page.getByRole('textbox', { name: /^Row/ }).fill('5');
    await page.keyboard.press('Enter');
    await at(page, 4, 'c0');
    await open(page, 'a_struct');
    await shown('a_struct');
    assert.ok(await button(page, 'Go to…').isHidden());
  },
  'a row of a sorted table is gone to where it is shown': async (page) => {
    await page.evaluate(() => openTab(varRef('x_wide'), [], 'x_wide'));   // it is too far down the list to click
    await body(page).locator('.ag-row .ag-cell').first().waitFor();
    await goTo(page, '300', 'col90');
    await at(page, 299, 'col:col90');
    await body(page).locator('[role="columnheader"][col-id="col:col90"]').click();
    await shows(page, [[299, '_r', '257']]);   // 257 * 7 % 300 is 299, and it stays scrolled there
    await goTo(page, '43', 'COL89');   // 43 * 7 % 300 is 1
    await at(page, 1, 'col:col89');
    // The sorting stays with its page of columns.
    await goTo(page, '43', 'col150');
    await at(page, 42, 'col:col150');
    await shows(page, [[42, '_r', '43']]);
  },
  'the summary gives the focus back': async (page) => {
    await open(page, 'a_matrix');
    await button(page, 'Summary').press('Enter');
    await button(page, 'Close the summary').press('Enter');
    await focused(page, { tag: 'BUTTON', label: 'Summary' });
  },
  'the docs show the variable, then its type': async (page) => {
    const titles = (want) => until(async () => assert.deepEqual(await body(page).locator('.docs h3').allTextContents(), want));
    await open(page, 'a_struct');
    await button(page, 'Docs').press('Enter');
    await titles(['a_struct', 'Outer']);
    assert.equal(await button(page, 'Docs').getAttribute('aria-expanded'), 'true');
    assert.match(await body(page).locator('.docs section').first().textContent(), /The struct of this run/);
    const colors = await body(page).locator('.docs pre').first().evaluate((pre) => new Set([...pre.querySelectorAll('span')].map((n) => getComputedStyle(n).color)).size);
    assert.ok(colors >= 5, `${colors} colors`);
    // Only links to web pages are links.
    assert.deepEqual(await body(page).locator('.docs a').evaluateAll((as) => as.map((a) => a.href)), ['https://julialang.org/']);
    await button(page, 'Close the documentation').press('Enter');
    await focused(page, { tag: 'BUTTON', label: 'Docs' });
    assert.equal(await body(page).locator('.docs').count(), 0);
    // Beside a grid and its summary.
    await open(page, 'a_table');
    await button(page, 'Docs').click();
    await titles(['NamedTuple']);
    await body(page).locator('.ag-cell[col-id="col:revenue"]').first().click();
    await button(page, 'Summary').click();
    await body(page).locator('.summary svg').first().waitFor();
    assert.ok((await body(page).locator('.grid').boundingBox()).width > 100);
  },
  'docs can only have harmless HTML': async (page) => {
    const html = await page.evaluate(() => {
      const doc = '<p onclick="x()" style="color:red">a <b>b</b><script>x()</scr' + 'ipt><a href="javascript:x()">c</a><img src="http://x.test/y.png" alt="d"><iframe src="/"></iframe></p><h1 id="toast">e</h1><form action="/"><input>f</form>';
      return el('div', {}, ...docNodes(new DOMParser().parseFromString(doc, 'text/html').body)).innerHTML;
    });
    assert.equal(html, '<p>a bcd</p><h4>e</h4>f');
  },
  'a link has a menu in Electron': async (page) => {
    await page.evaluate(() => { window.copied = []; copyText = (...args) => copied.push(args[0]); });
    await open(page, 'a_struct');
    await button(page, 'Docs').click();
    const link = body(page).locator('.docs a', { hasText: 'a link' });
    await link.click({ button: 'right' });       // a browser has its own menu
    assert.equal(await page.locator('.menu').count(), 0);
    await page.evaluate(() => { window.electronZoom = {}; });
    await link.focus();
    await page.keyboard.press('Shift+F10');
    await page.getByRole('menuitem', { name: 'Open link in browser' }).waitFor();
    await axe(page, 'menu of a link');
    await page.getByRole('menuitem', { name: 'Copy link' }).press('Enter');
    assert.deepEqual(await page.evaluate(() => copied), ['https://julialang.org/']);
    await until(async () => assert.equal(await link.evaluate((n) => n === document.activeElement), true));
  },
  'the editor gives the focus back': async (page) => {
    await open(page, 'a_string');
    await button(page, 'Edit').press('Enter');
    await page.keyboard.press('Escape');
    await focused(page, { tag: 'BUTTON', label: 'Edit' });
  },
  'filters and messages are announced': async (page) => {
    await page.locator('#filter').fill('a_s');
    await until(async () => assert.equal(await page.locator('#count[role="status"]').textContent(), '2 of 37'));
    await page.locator('#filter').fill('');
    await open(page, 'a_table');
    await until(async () => assert.equal(await page.locator('#announcer').textContent(), 'Opened a_table'));
    await page.evaluate(() => activeTab().gridApi.setFilterModel({ 'col:region': { filterType: 'text', type: 'equals', filter: 'n' } }));
    await until(async () => assert.equal(await body(page).locator('.info [role="status"]').textContent(), '10 of 30 rows shown'));
  },
  'the variables are refreshed, and a tooltip says when': async (page) => {
    const refresh = page.getByRole('button', { name: 'Refresh variables', exact: true });
    const tip = page.getByRole('tooltip');
    const box = await refresh.boundingBox();
    assert.ok(box.width >= 24 && box.height >= 24, 'the button is too small');
    // With the keyboard it shows at once, and Escape hides it but leaves the focus.
    await page.locator('#filter').focus();
    for (let i = 0; i < 3; i++) await page.keyboard.press('Shift+Tab');
    await focused(page, { tag: 'BUTTON', label: 'Refresh variables' });
    await tip.waitFor();
    assert.match(await tip.textContent(), /Last refreshed: .*\d/);
    assert.equal(await refresh.getAttribute('aria-describedby'), await tip.getAttribute('id'));
    await page.keyboard.press('Escape');
    assert.ok(!await tip.isVisible());
    await focused(page, { tag: 'BUTTON', label: 'Refresh variables' });
    const before = await page.evaluate(() => scopes[''].refreshed);
    await page.keyboard.press('Enter');
    await until(async () => assert.equal(await page.locator('#announcer').textContent(), 'Refreshed the variables'));
    assert.ok(await page.evaluate(() => scopes[''].refreshed) > before);
    await focused(page, { tag: 'BUTTON', label: 'Refresh variables' });
    // With the mouse, it stays while the mouse goes on to it. After another day it has the date.
    await page.locator('#filter').click();
    await page.evaluate(() => { scopes[''].refreshed = new Date(2020, 4, 17, 12).getTime(); });
    await refresh.hover();
    await tip.waitFor();
    assert.match(await tip.textContent(), /2020/);
    await tip.hover();
    await page.waitForTimeout(400);
    assert.ok(await tip.isVisible());
    await page.locator('#filter').hover();
    await tip.waitFor({ state: 'hidden' });
  },
  'the zoom is shown, and can be reset': async (page) => {
    const zoom = page.locator('#zoom');
    await zoom.waitFor({ state: 'hidden' });   // a browser shows its own
    await page.addInitScript(() => {           // as electron-preload.js does
      window.electronZoom = { onChange: (f) => { window.setZoom = f; }, reset: () => window.setZoom(100) };
    });
    await page.reload();
    await row(page, 'a_matrix').waitFor();
    const set = (percent) => page.evaluate((p) => window.setZoom(p), percent);
    await set(100);
    assert.ok(await zoom.isHidden());
    await set(120);
    assert.equal(await zoom.textContent(), '120%');
    await until(async () => assert.equal(await page.locator('#announcer').textContent(), 'Zoom 120%'));
    await axe(page, 'zoomed');
    await zoom.press('Enter');
    assert.ok(await zoom.isHidden());
    await focused(page, { label: 'Refresh variables' });
    await set(83);
    await page.locator('#filter').focus();
    await zoom.click();                        // the mouse leaves the focus alone
    assert.ok(await zoom.isHidden());
    await focused(page, { label: 'Filter variables' });
  },
  'the theme can be chosen, and is remembered': async (page) => {
    const look = () => page.evaluate(() => ({
      page: getComputedStyle(document.body).backgroundColor,
      grid: getComputedStyle(document.querySelector('#vargrid .ag-row')).color,
    }));
    const pick = async (name) => {
      await page.getByRole('button', { name: 'Theme', exact: true }).press('Enter');
      await page.getByRole('menuitem', { name }).press('Enter');
    };
    const light = await look();
    await page.emulateMedia({ colorScheme: 'dark' });   // follows the system at first
    await until(async () => { const l = await look(); assert.ok(l.page !== light.page && l.grid !== light.grid); });
    const dark = await look();
    await pick('Light theme');
    await until(async () => assert.deepEqual(await look(), light));
    await axe(page, 'light on a dark system');
    await page.reload();
    await row(page, 'a_matrix').waitFor();
    assert.deepEqual(await look(), light);
    await page.emulateMedia({ colorScheme: 'light' });
    await pick('Dark theme');
    await until(async () => assert.deepEqual(await look(), dark));
    await axe(page, 'dark on a light system');
    await pick('System theme');
    await until(async () => assert.deepEqual(await look(), light));
  },
  'a heatmap colors the numbers, and can be changed with the keyboard': async (page) => {
    await open(page, 'slices');
    const plain = await colors(page, 0, 'c0');
    const pressed = () => button(page, 'Heatmap').getAttribute('aria-pressed');
    assert.equal(await pressed(), 'false');
    await button(page, 'Heatmap').press('Enter');
    await page.getByRole('menuitem', { name: 'Whole slice' }).press('Enter');
    await until(async () => assert.equal(await body(page).locator('.ag-cell.heat').count(), 20));
    assert.equal(await pressed(), 'true');
    await focused(page, { label: 'Heatmap' });
    const low = await colors(page, 0, 'c0'), high = await colors(page, 3, 'c4');
    assert.ok(low[0] !== high[0] && low[0] !== plain[0]);
    // Against all slices, the lowest one of this slice isn't the lowest.
    await heat(page, 'Whole array');
    await until(async () => assert.notDeepEqual(await colors(page, 0, 'c0'), low));
    // In the other theme, and back.
    await page.emulateMedia({ colorScheme: 'dark' });
    await until(async () => assert.notDeepEqual(await colors(page, 3, 'c4'), high));
    await page.emulateMedia({ colorScheme: 'light' });
    await until(async () => assert.deepEqual(await colors(page, 3, 'c4'), high));
    await button(page, 'Heatmap').press('Enter');
    await page.getByRole('menuitem', { name: 'Off' }).press('Enter');
    await until(async () => assert.deepEqual(await colors(page, 3, 'c4'), plain));
    assert.equal(await body(page).locator('.ag-cell.heat').count(), 0);
  },
  'missing values have no color, and a filter changes the scale': async (page) => {
    await open(page, 'a_table');
    await heat(page, 'Each column');
    assert.equal(await cellAt(page, 4, 'col:n').evaluate((n) => n.classList.contains('heat')), false);
    assert.equal(await cellAt(page, 0, 'col:region').evaluate((n) => n.classList.contains('heat')), false);
    const before = await colors(page, 1, 'col:revenue');
    await page.evaluate(() => activeTab().gridApi.setFilterModel({ 'col:revenue': { filterType: 'number', type: 'lessThan', filter: 3 } }));
    await until(async () => assert.equal(await body(page).locator('.ag-cell[col-id="col:revenue"]').count(), 2));
    await until(async () => assert.notDeepEqual(await colors(page, 1, 'col:revenue'), before));   // the highest one now
  },
  'the colors of heatmaps can be chosen, and are remembered': async (page) => {
    await open(page, 'a_matrix');
    await heat(page, 'Each column');
    const dialog = async () => { await button(page, 'Heatmap').click(); await page.getByRole('menuitem', { name: 'Colors…' }).click(); };
    await dialog();
    await page.getByRole('radio', { name: 'Your own' }).check();
    await page.getByRole('combobox', { name: 'Number of colors' }).selectOption('2');
    assert.ok(await page.getByLabel('Middle', { exact: true }).isHidden());
    await page.getByLabel('Lowest', { exact: true }).fill('#000000');
    await page.getByLabel('Highest', { exact: true }).fill('#ffff00');
    await confirm(page, 'Use these colors');
    const all = () => body(page).locator('.ag-cell.heat').evaluateAll((l) => l.map((n) => [getComputedStyle(n).backgroundColor, getComputedStyle(n).color].join(' ')));
    const has = (want) => until(async () => { const seen = await all(); for (const w of want) assert.ok(seen.includes(w), w); });
    const own = ['rgb(0, 0, 0) rgb(255, 255, 255)', 'rgb(255, 255, 0) rgb(0, 0, 0)'];
    await has(own);
    await page.reload();
    await row(page, 'a_matrix').waitFor();
    await open(page, 'a_matrix');
    assert.equal(await body(page).locator('.ag-cell.heat').count(), 0);   // off by default
    await heat(page, 'Each column');
    await has(own);
    await dialog();
    await page.getByRole('radio', { name: /^One hue/ }).check();
    await confirm(page, 'Cancel');
    await has(own);
  },
  'a heatmap of a pivot table leaves out the totals': async (page) => {
    await pivotOfSums(page);
    await heat(page, 'Whole table');
    await until(async () => assert.equal(await body(page).locator('.ag-cell.heat').count(), 3));
    assert.equal(await body(page).locator('.pivot-total .ag-cell.heat').count(), 0);
    // Another value isn't compared with this one.
    await page.evaluate(() => activeTab().pivot.place({ col: 'n' }, 'values'));
    await until(async () => assert.equal(await body(page).locator('.ag-cell.heat').count(), 6));
    await button(page, 'Heatmap').click();
    await page.getByRole('menuitem', { name: '✓ Each value' }).waitFor();
  },
  'the colormap of a heatmap can be picked and inverted': async (page) => {
    await open(page, 'slices');                       // all positive, so it has one hue
    await heat(page, 'Whole slice');
    const ends = async () => [(await colors(page, 0, 'c0'))[0], (await colors(page, 3, 'c4'))[0]];
    const pick = async (act) => {
      await button(page, 'Heatmap').click();
      await page.getByRole('menuitem', { name: 'Colors…' }).click();
      await act();
      await confirm(page, 'Use these colors');
    };
    const greens = ['rgb(250, 255, 248)', 'rgb(0, 57, 26)'];
    await pick(() => page.getByRole('combobox', { name: 'Colormap: One hue' }).selectOption('Greens'));
    await until(async () => assert.deepEqual(await ends(), greens));
    const invert = page.getByRole('button', { name: 'Invert: One hue' });
    await pick(async () => { await invert.press('Enter'); assert.equal(await invert.getAttribute('aria-pressed'), 'true'); });
    await until(async () => assert.deepEqual(await ends(), [...greens].reverse()));
    // Remembered, and the two kinds are picked apart from each other.
    await page.reload();
    await row(page, 'slices').waitFor();
    await open(page, 'slices');
    await heat(page, 'Whole slice');
    await until(async () => assert.deepEqual(await ends(), [...greens].reverse()));
    await pick(async () => {
      await page.getByRole('combobox', { name: 'Colormap: Two hues' }).selectOption('RdBu');
      await page.getByRole('radio', { name: /^Two hues/ }).check();
    });
    await until(async () => assert.equal((await ends())[1], 'rgb(8, 44, 89)'));
    // Around zero, the lowest positive number isn't at the other end. Without that, it is.
    assert.notEqual((await ends())[0], 'rgb(97, 1, 2)');
    const zero = page.getByRole('group', { name: 'Two hues' }).getByRole('checkbox', { name: 'The middle is zero' });
    await pick(() => zero.uncheck());
    await until(async () => assert.deepEqual(await ends(), ['rgb(97, 1, 2)', 'rgb(8, 44, 89)']));
    await page.reload();
    await row(page, 'slices').waitFor();
    await open(page, 'slices');
    await heat(page, 'Whole slice');
    await until(async () => assert.deepEqual(await ends(), ['rgb(97, 1, 2)', 'rgb(8, 44, 89)']));
    await pick(() => page.getByRole('combobox', { name: 'Colormap: Two hues' }).selectOption('RdGn'));
    await until(async () => assert.deepEqual(await ends(), ['rgb(97, 1, 2)', 'rgb(3, 53, 9)']));
  },
  'a heatmap of very many cells asks first': async (page) => {
    await open(page, 'a_vector');
    await page.evaluate(() => { activeTab().desc.nrows = 20_000_000; });   // as if it were that long
    const whole = async () => { await button(page, 'Heatmap').click(); await page.getByRole('menuitem', { name: 'Whole vector' }).click(); };
    await whole();
    assert.match(await page.locator('dialog').textContent(), /20,000,000 cells.*long time/);
    await confirm(page, 'Cancel');
    assert.equal(await body(page).locator('.ag-cell.heat').count(), 0);
    await whole();
    await confirm(page, 'Show heatmap');
    await body(page).locator('.ag-cell.heat').first().waitFor();
  },
  'splitters say where they are, and move without a drag': async (page) => {
    const splitter = page.locator('#splitter');
    assert.equal(await splitter.getAttribute('aria-valuenow'), '40');
    await splitter.focus();
    await page.keyboard.press('Shift+F10');
    await page.getByRole('menuitem', { name: 'Larger list' }).press('Enter');
    assert.equal(await splitter.getAttribute('aria-valuenow'), '50');
  },
};

const wanted = process.argv[2] || '';
const checks = [
  ...['light', 'dark'].flatMap((colorScheme) => Object.entries(views).map(([name, show]) => ({
    name: `${name} (${colorScheme})`, colorScheme, run: async (page) => { await show(page); await axe(page, name); },
  }))),
  ...Object.entries(keyboard).map(([name, run]) => ({ name, run })),
].filter((c) => c.name.includes(wanted));

const browser = await chromium.launch();
let failed = 0;

async function runCheck({ name, colorScheme = 'light', run }) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, colorScheme, reducedMotion: 'reduce', bypassCSP: true });
  context.setDefaultTimeout(15000);
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', (err) => errors.push(err));
  try {
    await page.goto(url);
    await row(page, 'a_matrix').waitFor().catch((err) => { throw errors[0] || err; });
    await run(page);
    assert.deepEqual(errors, []);
    console.log(`ok    ${name}`);
  } catch (err) {
    failed++;
    console.log(`FAIL  ${name}\n${err.message}`);
  } finally {
    await context.close();
  }
}

// If the page doesn't even start, say why once, instead of waiting for each check to time out.
await runCheck({ name: 'the page starts', run: async () => {} });
if (failed) checks.length = 0;

// A few at a time, but those of slow tabs on their own, as an edit made in another check loads all tabs again. So are those
// that add, rename or delete a variable, as others count them.
const alone = (c) => /slow to load|outdated tab|is duplicated|are deleted|is renamed|a new variable/.test(c.name);
const queue = checks.filter((c) => !alone(c));
await Promise.all(Array.from({ length: 4 }, async () => { while (queue.length) await runCheck(queue.shift()); }));
for (const c of checks.filter(alone)) await runCheck(c);
await browser.close();
julia.removeAllListeners('exit');
julia.stdin.end();
console.log(failed ? `${failed} checks failed` : `All ${checks.length} checks passed`);
process.exitCode = failed ? 1 : 0;
