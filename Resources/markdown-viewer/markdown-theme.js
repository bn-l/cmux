// cmux Markdown viewer themes. Swift resolves the theme for the current mode
// and terminal background and sends it here (MarkdownWebRenderer.applyTheme):
//   cssVariables  CSS custom properties, set on #content
//   syntaxCSS     the highlight.js stylesheet
//   mermaid       merged into mermaid.initialize
//   vega          merged into the vegaEmbed options
(function() {
  'use strict';
  window.__cmuxMarkdownTheme = { mermaid: {}, vega: {} };
  window.__cmuxSetMarkdownTheme = function(payload) {
    var content = document.getElementById('content');
    if (content) {
      Object.keys(payload.cssVariables).forEach(function(name) {
        content.style.setProperty(name, payload.cssVariables[name]);
      });
      content.style.background = 'transparent';
    }
    var syntax = document.getElementById('cmux-syntax');
    if (syntax) { syntax.textContent = payload.syntaxCSS; }
    window.__cmuxMarkdownTheme = { mermaid: payload.mermaid || {}, vega: payload.vega || {} };
    // Mermaid caches its config; the shell re-initializes it on the next render.
    if (window.__cmuxApplyTheme) { window.__cmuxApplyTheme(); }
  };
})();
