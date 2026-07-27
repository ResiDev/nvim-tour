# tour.nvim

Guided, annotated walkthroughs of a codebase, played back in Neovim.

A tour is a sequence of steps. Each step is anchored to a file and a range and
carries a paragraph of prose that appears when you arrive there. You walk the
flow in your editor, with the explanation on screen next to the real code.

The motivating use case is an AI agent explaining a flow. Instead of a wall of
prose full of `file.ts:48` references you have to retype, it writes a tour file
and you walk it. **The plugin is a player; the agent is the author.** There is no
tour-recording UI, by design.

Tours use [CodeTour](https://github.com/microsoft/codetour)'s file format, so the
same `.tours/*.tour` files play in VS Code and JetBrains too.

Requires Neovim 0.10+. No dependencies.

## Install

<details open>
<summary>lazy.nvim</summary>

```lua
{
  'tour.nvim',
  dir = vim.fn.stdpath('config') .. '/tour.nvim',
  cmd = { 'Tour', 'TourNext', 'TourPrev', 'TourGoto', 'TourList', 'TourStop' },
}
```

</details>

`setup()` is optional — every command works without one.

## Commands

| Command | What it does |
| --- | --- |
| `:Tour` | Pick a tour from `.tours/` and start at step 1 |
| `:Tour {name}` | Start a named tour (tab-completes) |
| `:TourNext` / `:TourPrev` | Move a step |
| `:TourGoto {n}` | Jump to step `n` |
| `:TourList` | Pick any step of the active tour and jump to it |
| `:TourStop` | End the tour and clean up |

While a tour is active:

| Key | |
| --- | --- |
| `]t` | next step |
| `[t` | previous step |
| `q` | close the float, without ending the tour |

These three are set on start and **restored** on `:TourStop` — including
Neovim's built-in `]t` / `[t` tag mappings, which are saved and put back rather
than deleted. `q` shadows macro recording for the duration of a tour; if you
record macros reflexively, rebind or disable it (see Configuration).

The keys are also printed along the float's bottom border, so you do not have to
remember them.

The float never takes focus — you can keep editing while it is open. By default
it is pinned to whichever screen edge is furthest from the step, and the code is
scrolled so the anchored line sits in the middle of what the float is *not*
covering. The point is to be able to read around the step, not just at it. Set
`float.position = 'cursor'` if you would rather it hug the anchored range.

## The `.tour` format

Tours live in `.tours/*.tour` at the repo root, as JSON:

```json
{
  "$schema": "https://aka.ms/codetour-schema",
  "title": "Where collection stats get computed",
  "description": "Optional. Shown when the tour starts.",
  "steps": [
    {
      "file": "convex/decks/resolve.ts",
      "line": 125,
      "title": "The wire",
      "description": "`stats` ships **raw accumulators**.\n\nNothing here is a finished number — note who divides them, next step."
    },
    {
      "file": "src/components/Card.tsx",
      "pattern": "const totals = decks\\.reduce",
      "description": "Here's who."
    }
  ]
}
```

Per step:

| Field | |
| --- | --- |
| `file` | repo-relative path. **Required.** |
| `description` | markdown, rendered in the float. **Required.** |
| `title` | short label, shown in the float's border and the step list |
| `line` | 1-indexed line number |
| `pattern` | JS-flavoured regex matched against the file's content |
| `selection` | `{"start": {"line", "character"}, "end": {…}}`, both 1-based |

**Anchor resolution order: `pattern`, else `selection.start`, else `line`, else
the top of the file.**

Two rules worth knowing:

- **A `pattern` that matches nothing does not fall back to `line`.** The step is
  marked broken, the float says why, and the cursor does not move. You can skip
  past it with `]t`. Landing on the wrong line under confident prose is the one
  failure that makes a tour worse than useless.
- **A `pattern` that matches several places takes the first match**, scanning
  from the top of the file. If you mean the third occurrence, write a more
  specific pattern.

Patterns are translated from JavaScript regex syntax to Vim's very-magic syntax.
Character classes, groups, alternation, quantifiers (including lazy ones),
anchors and `\b` all work. Lookahead, lookbehind, named groups, backreferences
and `\B` have no faithful Vim equivalent, so they are **refused** rather than
approximated — the step reports itself as broken.

Unsupported CodeTour fields (`commands`, `shellCommands`, `view`, `nextTour`,
`ref`) are ignored, not rejected: a tour written for VS Code still plays here.
Steps anchored by `directory` or `uri` instead of `file` are reported as
unsupported.

`:checkhealth tour` resolves every anchor in every tour, so a pattern that has
rotted since the tour was written shows up before you walk into it.

## Writing tours with an AI agent

Drop this into your `CLAUDE.md` (or equivalent):

````markdown
## Writing code tours

When explaining how a flow works across several files, write a CodeTour file
instead of prose full of `file.ts:48` references. Save it to
`.tours/<kebab-case-name>.tour` and tell me the command to play it (`:Tour
<name>`).

Format — JSON, CodeTour schema:

```json
{
  "$schema": "https://aka.ms/codetour-schema",
  "title": "Short answer to the question I asked",
  "description": "One sentence on what the tour establishes.",
  "steps": [
    {
      "file": "path/relative/to/repo/root.ts",
      "pattern": "a JS regex matching a distinctive line",
      "title": "Three or four words",
      "description": "Markdown. What this changes about what I now know."
    }
  ]
}
```

Rules:

- **Order the steps as an argument, not as a file listing.** Each step should be
  where it is because the previous one made it the next question. If the steps
  could be reordered without loss, the tour has no thread and should be prose.
- **Each `description` says what changed in my understanding**, not what the code
  on screen says. I can read the function. Tell me why it matters here, what it
  implies about the step before, or what to watch for in the step after. If a
  description would survive being pasted under a different step, rewrite it.
- **Prefer `pattern` over `line`.** Line numbers rot on the next edit; patterns
  survive. Anchor to something distinctive on the line — a function signature, a
  specific call — and escape regex metacharacters (`decks\\.reduce`, not
  `decks.reduce`). Only use `line` when nothing on the line is distinctive.
- **Patterns are matched against a single line, and the first match wins.** Make
  a pattern specific enough to be unique in its file.
- Stick to plain regex: no lookahead, lookbehind, named groups or
  backreferences.
- Give every step a `title`; it is what I see in the step list and in the
  virtual text left behind after the float closes.
- 5–12 steps. Longer than that and it is a document, not a tour.
- Verify every anchor before you finish: for each step, read the file and
  confirm the pattern matches exactly one intended line.
````

## Configuration

Defaults, all optional:

```lua
require('tour').setup {
  tour_dir = '.tours',
  mappings = {
    next = ']t',
    prev = '[t',
    close_float = 'q',
    focus_float = false, -- e.g. '<leader>tf', to scroll a long description
  },
  float = {
    width = 64,        -- columns; a value <= 1 is a fraction of &columns
    border = 'rounded',
    max_height = 0.4,  -- fraction of the screen
    position = 'far',  -- 'far' pins it to the screen edge furthest from the
                       -- step; 'cursor' hugs the anchored range instead
  },
}
```

Set any mapping to `false` to leave that key alone. The float's footer lists
whichever mappings are enabled, so disabling one removes it from the hint.

Highlight groups, all `default`-linked so your colorscheme wins:
`TourHighlight` (→ `Search`), `TourVirtText` (→ `Comment`), `TourBroken`
(→ `DiagnosticVirtualTextError`), `TourFloat`, `TourFloatBorder`, `TourTitle`,
`TourFooter` (→ `Comment`).

## Development

```sh
make test    # unit tests for parse and resolve
make smoke   # end-to-end playback in a throwaway repo
make check   # both
```

No test-runner dependency; it runs headless on the `nvim` in `$PATH`.

## Non-goals

Recording tours from inside Neovim; CodeTour's `commands` / `shellCommands` /
`nextTour` directives; pinning a tour to a git ref; multi-repo tours; a
tree-view sidebar.
