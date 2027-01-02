# Accessibility

The window is being worked on towards [WCAG 2.2](https://www.w3.org/TR/WCAG22/) level AA. It hasn't had a
full audit. If something doesn't work for you, please open an issue.

## Keyboard

| Where | Keys | What they do |
|:--|:--|:--|
| Anywhere | Tab, Shift+Tab | Go to the next or previous control. A grid, a tree or the row of tabs counts as one |
| | Shift+F10, or the menu key | Open the right click menu of a variable (or of all the selected ones), tab, column header, cell, tree entry or divider |
| | Ctrl++, Ctrl+-, Ctrl+0 | Zoom in, zoom out, or go back to the normal size. Cmd instead of Ctrl on macOS |
| Refresh button | Escape | Hide its tooltip, which also shows when the button gets the focus |
| List of variables | Space | Open the variable in a temporary tab, which the next one replaces |
| | Enter | Open the variable in a tab that stays. If several are selected, only the one with the focus |
| | Shift+up/down, Shift+Space | Select several variables. With Ctrl, Shift+up/down goes to the first or last one |
| | Ctrl+Space | Add the variable to the selected ones, or take it out. On macOS the system may use this key itself |
| | Ctrl+A, Escape | Select all the variables shown, or none |
| Grids | Arrow keys | Go from cell to cell. Up from the first row goes to the filters and the headers |
| | Shift+arrow keys, Ctrl+A | Select cells |
| | Enter, or typing | Edit the cell |
| | Ctrl+C | Copy the selected cells |
| | Ctrl+V | Paste cells, from the focused or first selected one on |
| | Delete | Clear the selected cells |
| | Ctrl+G | Go to a row and column, from anywhere in the window while the tab shows a grid |
| Column headers | Enter | Sort. Shift+Enter sorts by more than one |
| | Shift+left/right, Alt+left/right | Move or resize the column |
| Column filters | Enter, Escape | Go into the filter, and out of it |
| Trees | Up, Down, Home, End | Go from entry to entry |
| | Right, Left | Open or close an entry, or go to what is inside it or around it |
| | Enter | Open the entry in its own tab |
| | F2 | Edit the entry, if it is a field of a mutable struct or a value of a dictionary. Enter saves (Ctrl+Enter if the text has several lines), Escape cancels |
| Tabs | Left, Right, Home, End | Go from tab to tab |
| | Delete | Close the tab |
| | Ctrl+Shift+PageUp/PageDown | Move the tab |
| Dividers | Arrow keys | Resize |

Tab leaves a grid instead of going to the next cell, as otherwise it would take thousands of them to get past
a long one. While editing a cell it does go to the next one.

## Mouse

Nothing needs a drag. To move or resize a column, right click its header and choose **Move or resize…**. The right
click menus of tabs and dividers do the same for them, and Shift+click selects a block of cells. In a pivot table,
use the **+** of an area and the menu of each field.

## Known gaps

- It hasn't been tested with a screen reader yet. AG Grid only has the rows in view in the page, which
  may be awkward to read.
- The colors of a heatmap are only for the eye. The numbers themselves, sorting and **Summary** tell the same.
- The × of a tab is hidden from screen readers, as a list of tabs may hold nothing but tabs. Close them with
  Delete or from their menu.
- Your own plots and images only have a generic description, as there is no way to know what they show.

## Checking it

`test/accessibility` opens the page in a browser, runs [axe-core](https://github.com/dequelabs/axe-core) on each
kind of view, and checks that the keyboard works. It runs in CI. To run it yourself, with Node.js installed:

```
cd test/accessibility
npm ci
npx playwright install chromium
npm run check
```

These find only some of the problems. Before a release, or after changing the page, also go through
`demo/supported_types_demo.jl` by hand:

1. **Keyboard only.** Open a variable of each kind, edit a cell, sort and filter a table, make a pivot table, split
   the view and close the tabs. You should always see what has the focus, and never lose it or get stuck.
2. **A screen reader**, NVDA on Windows or VoiceOver on macOS. Cells should be read with their row and column, tree
   entries with whether they're open, and messages and row counts when they change.
3. **200% and 400% zoom.** Nothing should be cut off or out of reach.
4. **High contrast** (Contrast themes on Windows). The focus, the selected cells and the tab shown should stand out.
