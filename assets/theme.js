'use strict';

// The theme: that of the system, light or dark. This is loaded before the page is drawn, so that it
// doesn't start in the wrong one. The choice is kept in a cookie, for the reason that the layout is (see
// app.js). The colors are in style.css.

const THEMES = { system: 'System theme', light: 'Light theme', dark: 'Dark theme' };
const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
let theme = /(?:^|; )variable_explorer_theme=(light|dark)/.exec(document.cookie)?.[1] ?? 'system';

function isDark() { return theme === 'system' ? systemDark.matches : theme === 'dark'; }

function applyTheme() {
  if (theme === 'system') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = theme;
}

function setTheme(to) {
  theme = to;
  document.cookie = `variable_explorer_theme=${to}; max-age=31536000; path=/; samesite=strict`;
  applyTheme();
}

applyTheme();
