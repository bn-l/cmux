---
title: Theme sample
purpose: Shows every element a Markdown viewer theme colours
tags:
  - colours
  - preview
---

# Heading one

Body text with a [link](https://example.com/docs), a [link to this file](sample.md),
`inline code`, <kbd>Cmd</kbd> + <kbd>K</kbd>, <mark>highlighted text</mark>,
**bold**, *italic* and ~~struck~~ words.

## Heading two

> A quoted paragraph. Quotes use the muted text colour and the border colour
> for the bar on the left.

- An unordered item
- Another item
  - A nested item

1. An ordered item
2. Another one

- [x] A finished task
- [ ] An open task

### Heading three

| Element | Colour key | Notes |
| --- | --- | --- |
| Body text | `text` | Most of the page |
| Links | `link` | Also existing-file links |
| Code blocks | `mutedBackground` | Also every other table row |
| Inline code | `inlineCodeBackground` | Like `this` |

#### Heading four

---

##### Heading five

###### Heading six

```swift
// A comment
import Foundation

struct Greeter {
    let name: String

    func greet(times: Int = 3) -> String {
        let count = 42
        print("Hello, \(name)")
        return String(repeating: "hi ", count: times + count)
    }
}
```

```python
@dataclass
class Point:
    x: float = 0.0  # a comment

    def scaled(self, factor: float) -> "Point":
        return Point(self.x * factor)
```

```typescript
export async function load(url: string): Promise<number[]> {
  const response = await fetch(url);
  return (await response.json()) as number[];
}
```

```json
{ "name": "sample", "count": 3, "enabled": true, "tags": null }
```

```bash
#!/usr/bin/env bash
for file in *.md; do
  echo "Rendering $file"
done
```

```html
<div class="card" id="main">
  <a href="/docs">Docs</a>
</div>
```

```css
.card:hover > a { color: #0969da; margin: 0 4px; }
```

```markdown
# A heading in a code block
- a bullet
**bold** and *emphasis*
```

```diff
@@ -1,3 +1,3 @@
 unchanged line
-removed line
+added line
```

```mermaid
flowchart LR
  A[Start] --> B{Choice}
  B -->|yes| C[Done]
  B -->|no| D[Retry]
  D --> A
```

```mermaid
sequenceDiagram
  participant User
  participant cmux
  User->>cmux: open sample.md
  cmux-->>User: rendered page
  Note right of cmux: themed colours
```

```vega-lite
{
  "data": {"values": [
    {"panel": "Terminal", "count": 8, "kind": "a"},
    {"panel": "Browser", "count": 5, "kind": "b"},
    {"panel": "Markdown", "count": 6, "kind": "c"},
    {"panel": "Diff", "count": 3, "kind": "d"},
    {"panel": "Editor", "count": 4, "kind": "e"}
  ]},
  "mark": "bar",
  "encoding": {
    "x": {"field": "panel", "type": "nominal"},
    "y": {"field": "count", "type": "quantitative"},
    "color": {"field": "kind", "type": "nominal"}
  }
}
```
