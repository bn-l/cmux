---
name: markdown-themes
description: Create or edit a colour theme for the cmux Markdown viewer (the panel that `cmux markdown open` shows). Use when asked to make, change, fix or preview a Markdown viewer theme, palette or colour scheme.
---

# Making a cmux Markdown viewer theme

A theme is one JSON file holding a light and a dark version of every colour the
Markdown viewer uses: prose, code-block syntax, and optionally Mermaid diagrams
and Vega charts. cmux shows the dark version when the terminal background is
dark and the light version otherwise.

You cannot see the viewer. Check your work with `cmux markdown theme validate`,
and open the sample so the user can look at it.

## Steps

1. Find the themes folder, and create it if it does not exist yet:

   ```bash
   cmux markdown theme path
   mkdir -p "$(cmux markdown theme path)"
   ```

   Theme files live there as `<id>.json`. The id is the file name: lowercase
   letters, digits and hyphens, up to 64 characters, not starting with a
   hyphen. `default` is taken by the built-in theme.

2. Read the format reference before writing anything:

   ```bash
   cmux skills show markdown-themes references/format.md
   ```

3. Start from the built-in theme, or write the file from scratch:

   ```bash
   cmux markdown theme show default > "$(cmux markdown theme path)/<id>.json"
   ```

   Then change `name` and the colours. Two things to know about the built-in
   theme:
   - It sets `followTerminalBackground: true`, which shows the terminal's
     background instead of the file's `background`. Set it to `false` (or
     remove it) so the page shows the background you chose.
   - It keeps GitHub's code colours, five of which are below 4.5:1 contrast:
     light `keyword`, `builtIn`, `tag` and `additionText`, and dark `section`.
     Change them; `validate --strict` fails until you do.

4. Fill in every key in both `light` and `dark`. Every colour is a hex string:
   `#rgb`, `#rrggbb` or `#rrggbbaa`. Make text readable: at least 4.5:1
   contrast against what it sits on. The checker tests the pairs listed under
   "Contrast warnings" in the format reference.

5. Check the file until it is clean:

   ```bash
   cmux markdown theme validate --strict "$(cmux markdown theme path)/<id>.json"
   ```

   It exits 0 only when there are no errors and no contrast warnings. Each
   problem is printed with its key path, such as `dark.syntax.comment`.
   Contrast is only checked once there are no errors, so fix the errors first
   and run it again. Fix every warning too; if you keep one on purpose, tell
   the user which one and why.

   The checker does not compare syntax colours with each other. Check
   yourself that `keyword`, `title`, `constant`, `string`, `builtIn`,
   `comment`, `tag` and `bullet` are easy to tell apart.

6. Show the user both versions side by side:

   ```bash
   cmux skills show markdown-themes sample.md > /tmp/cmux-theme-sample.md
   cmux markdown open /tmp/cmux-theme-sample.md --theme <id> --mode light
   cmux markdown open /tmp/cmux-theme-sample.md --theme <id> --mode dark
   ```

   Any writable path works for the sample. Keep the file while the viewers
   are open; they watch it.

   `markdown open` refuses an unknown theme or one with errors, so when it
   succeeds the viewer shows your theme. `--theme` and `--mode` apply only to
   those two viewers; they do not change the user's settings. Saving the
   theme file again recolours the open viewers.

7. Tell the user how to use it: pick it under Settings > App > Markdown Viewer
   Theme, or set it in `~/.config/cmux/cmux.json`:

   ```json
   { "markdown": { "theme": "<id>" } }
   ```

   Do not edit `cmux.json` yourself unless the user asks you to.

## Rules that the checker enforces

- Hex colours only. Named colours, `rgb()`, `var()` and anything else are
  errors.
- No text anywhere in the file may contain `url(`, `@import`, `expression(` or
  `://`. Themes cannot load fonts, images or anything else.
- Unknown keys are errors, so typos are caught.
- `background` must be opaque.
- `mermaid` and `vega` are optional. Leave them out and cmux colours diagrams
  from the theme's prose colours, which keeps them consistent with the page.

## Choosing colours

- Pick the background, text and link colours first. Derive `mutedBackground`
  (code blocks, table stripes) and the borders from the background with a small
  step in lightness.
- Keep the syntax colours distinguishable from each other and from `text`, and
  check them against `mutedBackground`: that is the code-block background.
- Translucent colours (`#rrggbbaa`) are painted over what is behind them. The
  checker accounts for this.
- If the user names an existing palette, use its published hex values.
