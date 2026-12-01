# Markdown viewer theme format

A theme file is a JSON object. Comments are not allowed.
Files are limited to 256 KB.

```json
{
  "name": "Display name",
  "light": { "...": "a mode" },
  "dark": { "...": "a mode" }
}
```

| key | required | value |
|---|---|---|
| `name` | yes | 1 to 80 characters, shown in Settings |
| `light` | yes | the mode used on light terminal backgrounds |
| `dark` | yes | the mode used on dark terminal backgrounds |

## A mode

| key | required | value |
|---|---|---|
| `background` | yes | opaque hex colour of the page |
| `followTerminalBackground` | no | `true` or `false` (default `false`) |
| `colors` | yes | object with every key in the colours table |
| `syntax` | yes | object with every key in the syntax table |
| `mermaid` | no | `{"preset": "<name>"}` or `{"variables": {...}}` |
| `vega` | no | `{"preset": "<name>"}` or `{"config": {...}}` |

`followTerminalBackground: true` makes the mode show the terminal's own
background when the terminal's brightness matches the mode. cmux then computes
`mutedBackground`, `inlineCodeBackground`, `border`, `mutedBorder` and
`neutralBorder` from the terminal background and ignores the file's values for
those five. When the mode is shown on a terminal of the other brightness (for
example with `cmux markdown open --mode light` on a dark terminal), the file's
own `background` and colours are used.

## Colours

Each key sets one CSS variable on the page.

| key | sets | colours |
|---|---|---|
| `text` | `--fgColor-default` | body text, table text, `<kbd>` text |
| `mutedText` | `--fgColor-muted` | quotes, `h6`, front matter, the code copy button |
| `link` | `--fgColor-accent` | links and links to existing files |
| `success` | `--fgColor-success` | success text |
| `attention` | `--fgColor-attention` | attention text |
| `danger` | `--fgColor-danger` | danger text |
| `done` | `--fgColor-done` | done text |
| `mutedBackground` | `--bgColor-muted` | code blocks, `<kbd>`, every other table row, front matter, the code copy button |
| `inlineCodeBackground` | `--bgColor-neutral-muted` | inline `code` |
| `markBackground` | `--bgColor-attention-muted` | `<mark>` highlights |
| `border` | `--borderColor-default` | table cells, quote bar, front matter, the code copy button, `hr` |
| `mutedBorder` | `--borderColor-muted` | `h1`/`h2` underline, table row lines |
| `neutralBorder` | `--borderColor-neutral-muted` | `<kbd>` border and shadow |
| `accentBorder` | `--borderColor-accent-emphasis` | accent borders |
| `successBorder` | `--borderColor-success-emphasis` | success borders |
| `attentionBorder` | `--borderColor-attention-emphasis` | attention borders |
| `dangerBorder` | `--borderColor-danger-emphasis` | danger borders |
| `doneBorder` | `--borderColor-done-emphasis` | done borders |
| `focusOutline` | `--focus-outlineColor` | keyboard focus ring |
| `heading` | `--cmux-heading` | `h1` to `h5` (`h6` uses `mutedText`) |
| `selection` | `--cmux-selection` | selected text background (usually translucent) |

## Syntax

Code blocks are highlighted by highlight.js. Each key colours these classes:

| key | highlight.js classes |
|---|---|
| `text` | `hljs` (plain code), `hljs-subst`, `hljs-emphasis`, `hljs-strong` |
| `keyword` | `hljs-keyword`, `hljs-doctag`, `hljs-type`, `hljs-template-tag`, `hljs-template-variable`, `hljs-variable.language_` |
| `title` | `hljs-title` (function and class names) |
| `constant` | `hljs-number`, `hljs-literal`, `hljs-attr`, `hljs-attribute`, `hljs-meta`, `hljs-operator`, `hljs-variable`, `hljs-selector-attr`, `hljs-selector-class`, `hljs-selector-id` |
| `string` | `hljs-string`, `hljs-regexp` |
| `builtIn` | `hljs-built_in`, `hljs-symbol` |
| `comment` | `hljs-comment`, `hljs-code`, `hljs-formula` |
| `tag` | `hljs-name` (HTML/XML tag names), `hljs-quote`, `hljs-selector-tag`, `hljs-selector-pseudo` |
| `section` | `hljs-section` (Markdown headings in code, bold) |
| `bullet` | `hljs-bullet` (list markers in code) |
| `additionText` | added lines in `diff` blocks |
| `additionBackground` | background of added lines |
| `deletionText` | removed lines in `diff` blocks |
| `deletionBackground` | background of removed lines |

## Mermaid

- Leave `mermaid` out to colour diagrams from the mode's prose colours.
- `{"preset": "<name>"}` uses one of Mermaid's themes: `default`, `neutral`,
  `dark`, `forest` or `base`.
- `{"variables": {...}}` passes Mermaid
  [theme variables](https://mermaid.js.org/config/theming.html) with Mermaid's
  `base` theme. Values must be hex colours, except `darkMode`, which is `true`
  or `false`. Font variables are not allowed; the viewer's font applies.

## Vega

- Leave `vega` out to colour charts from the mode's prose colours.
- `{"preset": "<name>"}` uses one of Vega's themes: `dark`, `excel`,
  `fivethirtyeight`, `ggplot2`, `googlecharts`, `latimes`, `powerbi`, `quartz`,
  `urbaninstitute`, `vox`, `carbonwhite`, `carbong10`, `carbong90`,
  `carbong100`, or `default` for Vega's look with no theme.
- `{"config": {...}}` passes a Vega
  [config object](https://vega.github.io/vega/docs/config/). Keys named `url`,
  `href` or `src` are not allowed, and nesting is limited to 12 levels.

## Contrast warnings

`cmux markdown theme validate` warns when a pair is below 4.5:1 (WCAG AA):

- `text`, `mutedText`, `link`, `heading`, `success`, `attention`, `danger`
  and `done` on `background`;
- `text` on `inlineCodeBackground`;
- `link` on `mutedBackground` (links in striped table rows);
- every syntax text colour on `mutedBackground` (the code block);
- `additionText` and `deletionText` on their own backgrounds.

Translucent colours are painted over what they sit on before the ratio is
computed. Contrast is only checked when the file has no errors. Warnings do
not stop the theme from loading; `--strict` makes them fail the check.

The checker does not compare colours with each other, so it cannot tell you
that two syntax colours look alike.
