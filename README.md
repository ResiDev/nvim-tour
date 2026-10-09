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
  cmd = {
      'Tour',
      'TourNext',
      'TourPrev',
      'TourGoto',
      'TourHere',
      'TourList',
      'TourStop',
      'TourCheck',
      'TourPreview',
      'TourFollow',
      'TourQuickfix',
      'TourOpen',
    },
}
```

</details>

`setup()` is optional — every command works without one.

## Commands

| Command | What it does |
| --- | --- |
| `:Tour` | Open the tour picker, newest first |
| `:Tour {name}` | Start a named tour (tab-completes) |
| `:TourNext` / `:TourPrev` | Move a step |
| `:TourStageNext` / `:TourStagePrev` | Jump a stage at a time |
| `:TourGoto {n}` | Jump to step `n` |
| `:TourHere` | Go back to the step you are on |
| `:TourList` | Pick any step of the active tour and jump to it |
| `:TourStop` | End the tour and clean up |
| `:TourCheck [name]` | Resolve every anchor of every tour without playing them |
| `:TourPreview [name] [columns]` | Print every card as text, diagrams included — for authors who cannot see the editor |
| `:TourFollow [n]` | Follow a link in the current step |
| `:TourQuickfix` | Send the active tour to the quickfix list |
| `:TourOpen` | Open the current step's prose in a focusable window |
| `:TourMap` | The whole tour zoomed out: the overview, every stage, where you are; jump to any stage |
| `:TourDiff` | Review tours: the step's file before and after, side by side |
| `:TourChanges` | Review tours: every hunk of the diff in the quickfix list, with the steps explaining it |

While a tour is active:

| Key | |
| --- | --- |
| `L` or `]t` | next step |
| `H` or `[t` | previous step |
| `J` | next stage's first part |
| `K` | this stage's first part, then the previous stage's |
| `q` | dismiss the prose, without ending the tour |
| `Enter` | follow a link in the current step |
| `gO` | open the prose in a window you can enter |
| `g.` | go back to the step you are on |
| `gz` | toggle focus (dimming) for the rest of the tour |
| `gm` | the map: every stage and where you are — Enter or a number jumps |
| `g?` | show every live tour key in a small float |

These are set on start and **restored** on `:TourStop` — including Neovim's
built-in `]t` / `[t` tag mappings, which are saved and put back rather than
deleted. `L` and `H` shadow the cursor-to-bottom/top-of-screen motions while
the tour plays — following a tour is reading, and h/l is already how a Vim
hand says back and forward. `J` and `K` shadow join and keywordprg the same
way, moving a stage at a time the way `(` and `{` move. `q` shadows macro
recording for the duration of a tour; if any of these bother you, rebind or
disable them (see Configuration).

The bottom border of the prose teaches only the essentials — `L next  H prev
gz focus  g? keys  q close` — because a border has no room for everything.
`g?` is the rest: a small float listing every live mapping, all keys of each
action, closed again by `g?`, `q` or `Esc`. In a narrow window the border hint
drops its least essential entries rather than overflowing — moving a step and
the way to `g?` are the last to go.

### Getting back to the step

A tour never holds you in place: you can edit, follow a link, wander into
another file, and nothing interrupts you. `g.` (or `:TourHere`) is the way back —
it returns to the current step in its own window, and brings the prose back if
you dismissed it with `q`.

It **replays** the step rather than restoring a saved cursor position, so the
anchor is resolved again from scratch. Fix the code the step was describing and
`g.` lands on where that line is now, not where it used to be.

`g.` is the default because it is one of the few two-key `g` sequences Vim leaves
entirely alone — `gt`, `go`, `g]` and `gh` all already mean something, and `]T`
is `:tlast`.

### Picking a tour

`:Tour` with no argument opens a list of every tour in `.tours/`, **newest
first**, with the cursor already on the top row — so playing the tour that was
just written for you is one keystroke.

```
╭ Tours ──────────────────────────────────────────────────────────────╮
│ why-stats-are-raw  —  Where collection stats get computed  ·  20m …  │
│ deck-resolution    —  How a deck resolves its cards  ·  2h ago  ·  9 │
│ old-import-path    —  will not parse  ·  6d ago                      │
╰──────────────────────  ⏎ play  x mark  v range  d delete  q close ───╯
```

| Key | |
| --- | --- |
| `Enter` | play the tour under the cursor |
| `x` | mark this row, and move down — for tours that are not adjacent |
| `v` | start a range here; `j`/`k` extend it — for tours that are |
| `d` | delete what is marked, or the row under the cursor |
| `q` / `Esc` | close |

The list is sorted by recency because tours are written to answer a question you
asked minutes ago. Recency alone would let a newly written broken file take the
top row, so anything that will not parse sinks below everything playable — still
listed, since the picker is where you would come looking for it, but never in the
way. Nothing is resolved to build the list: showing staleness here would mean
running all of `:TourCheck` on every invocation to answer a question you get
three seconds later by walking the tour.

Tours are meant to be read once and regenerated, so they pile up. **Nothing
expires on its own** — auto-deleting files inside a directory you may be tracking
in git is the kind of help that eventually eats the one tour you meant to keep.
`d` is the way out, behind a single confirmation naming everything it covers.
There is no undo, because a tour is regenerable by definition.

`:Tour {name}` still skips the list entirely and tab-completes.

### Where the prose goes

By default it is **inline**: the description is rendered as virtual lines
immediately above the anchored line, pushing the code down the way an inline
image pushes text down in a word processor. It is adjacent to the step it
describes, it covers nothing, and it scrolls with the buffer. The buffer's text
is never modified — the rows are `virt_lines` extmarks.

```
     5  local function complete()
     6
        ╭─ Step 1/10 — Everything that runs at startup ────────────────────╮
        │ This file, and only this file, is read when Neovim starts.       │
        │                                                                  │
        │ It defines six commands whose bodies are require calls, so       │
        │ nothing else in the plugin is loaded until you actually run one. │
        ╰──────────────────────────────────────── L next  H prev  q close ─╯
     7  vim.g.loaded_tour = true    1. Everything that runs at startup
     8
```

Above rather than below, because an anchor is usually the *head* of something — a
function signature, a class, an `if`. Prose below the head wedges itself between
the head and the body and splits the construct you are reading about; above it,
it reads as an introduction and leaves the code whole. `ui.inline_side = 'below'`
puts it back on the other side.

Four modes, via `float.position`:

| Mode | |
| --- | --- |
| `inline` (default) | virtual lines above the anchor; the code flows around them |
| `beside` | a float to the right of the code, level with the step, when the widest line on screen leaves room — otherwise falls back to `far` |
| `far` | a float pinned to the screen edge furthest from the step, with the code scrolled so the anchor sits mid-way through the uncovered region |
| `cursor` | a float hugging the anchored range, flipping above/below |

No mode ever takes focus — you can keep editing while the prose is on screen.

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
| `text` | the anchored line, quoted verbatim — a tour.nvim extension |
| `line` | 1-indexed line number |
| `pattern` | JS-flavoured regex matched against the file's content |
| `symbol` | a definition's name, resolved with Treesitter — a tour.nvim extension |
| `selection` | `{"start": {"line", "character"}, "end": {…}}`, both 1-based |
| `notes` | margin notes pinned to individual lines — a tour.nvim extension |
| `stage` | opens a stage titled this; the steps after it are its parts — a tour.nvim extension |
| `diagram` | a diagram drawn in the card, nodes anchored like steps — a tour.nvim extension |

**Anchor resolution order: `text`, `pattern`, `symbol`, `selection.start`,
`line`, then the top of the file.**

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
anchors and both boundary assertions (`\b`, `\B`) all work. Lookahead,
lookbehind, named groups, backreferences and unicode escapes have no faithful
Vim equivalent, so they are **refused** rather than approximated — the step
reports itself as broken.

Where the two flavours read the same text differently, JavaScript wins: `\b` is
about `[0-9A-Za-z_]` rather than Vim's `'iskeyword'`, `[]` matches nothing and
`[^]` matches anything, the `-` in `[\w-z]` is a literal, and `{,3}` is not a
quantifier. `make fuzz` checks the whole translation against a real JavaScript
engine; see [Development](#development).

Unsupported CodeTour fields (`commands`, `shellCommands`, `view`, `nextTour`,
`ref`) are ignored, not rejected: a tour written for VS Code still plays here.
Steps anchored by `directory` or `uri` instead of `file` are reported as
unsupported.

### `overview` and the map — the tour, zoomed out

Tell them what you are going to tell them; tell them; tell them what you told
them. The **map** is the first and last of those. It opens when a tour with
more than one stage starts, comes back on `gm` (or `:TourMap`) as a table of
contents, and opens again when you step past the last part, as the recap:

```
╭ Review tours ──────────────────────────────────────────────────────────╮
│ ab0690a..87a93d0  ·  12 files  ·  +1136 −15                             │
│                                                                        │
│ A review tour is an ordinary tour pinned to a diff. First the one ...   │
│                                                                        │
│   ┌───────────┐  rev  ┌───────────┐     ┌───────┐    ╭▶ drawing ...    │
│   │ the field ├──────▶│ revisions ├────▶│ hunks ├────┤                 │
│                                                                        │
│ ✓  1  One field turns a tour into a review   4 parts  parse.lua  +92 −1 │
│ ▸  2  Reading code at a revision             4 parts  git.lua   +214 −3 │
│    3  What changed: hunks                    2 parts  git.lua   +200 −0 │
│                                                                        │
│ Not in the tour: 4 hunks in check.lua, session.lua  +27 −0              │
╰─────────────────────────────────── Enter go   1-9 stage   gm or q close ╯
```

The author writes the top-level `overview` — a few sentences on what is coming
and in what order, and optionally a diagram whose boxes link stages
(`"stage": 2`); a bare string is the prose alone. The rest is read off the
tour: one row per stage with its parts and files, your progress (`·` started,
`▸` here, `✓` done), and for a review tour the lines each stage walks and what
the tour leaves to the diff. `j`/`k` move between stages, `Enter` or `1`–`9`
jumps, `Enter` on a box of the diagram goes to its stage. Without an
`overview` the map still shows, with the tour's `description`. Set
`ui.map_on_start = false` to open it only on `gm`.

### `stage` — one concept, told across several parts

A step carrying `"stage": "How one domain answers another"` opens a **stage**;
the steps that follow are its **parts**, until the next step with a `stage`
field. A stage makes one point — its parts are short (a sentence or three),
each anchored to the line that proves it, and they may span files.

```json
{ "stage": "The wire shape", "file": "query.ts", "text": "return row.deck", "description": "…" },
{ "file": "query.ts", "text": "aggregate: {", "description": "…" },
{ "file": "types.ts", "text": "interface DeckTile", "description": "…" }
```

Playing a staged tour:

- The card is titled by chapter — `Stage 2/5 — The wire shape · 3/4` — and
  carries a **stage map**: one dot per part with its filename
  (`● query.ts  ◉ types.ts`), so a stage that spans files never springs the
  journey on you.
- `L`/`H` walk the parts and roll straight across stage boundaries; `J`/`K`
  move a stage at a time.
- The stage's other parts anchored in the same file show as a **trail**:
  each collapses to one quiet line at its anchor — first sentence, markdown
  stripped — so the stage's shape is visible in the code and `L` visibly
  walks it.
- With focus on (`gz`), the union of the stage's part scopes stays lit: the
  stage, not the part, is the thing being read.

VS Code ignores the field and plays the parts as ordinary steps, so the file
stays CodeTour-compatible. A tour with no `stage` fields plays exactly as it
always did — every step is its own stage, and `J`/`K` degrade to step
navigation.

### `text` — quoting the line instead of describing it

```json
{ "file": "src/Card.tsx", "text": "  const totals = decks.reduce((acc, d) => {", "line": 88 }
```

Every other anchor asks the author to *describe* the line: escape it as a regex,
name the definition it sits in, count to it. `text` asks them to **copy it**.
There is nothing to get wrong, which matters most when the author is an agent —
hand-escaping `decks\\.reduce` has several failure modes and quoting has none.

It is also the only anchor that survives the line being edited. Resolution is a
ladder, and it stops at the first rung that answers:

1. a line equal to the quoted text
2. a line equal to it ignoring whitespace — reindentation and reformatting do
   not count as drift
3. the closest line by edit distance, above `match_floor`

The first two are certain and play silently. The third resolves *and tells you
how sure it is*, because a line that gained an argument since the tour was
written is still the right line, and a line rewritten from scratch is not.

A drifted step wears its score on the border, coloured red through green:

```
╭─ Step 1/3 — The signature drifted 81% ─────────╮
```

Nothing is shown when the match was certain. A badge on every step is noise you
stop reading, and then it cannot warn you when it matters. `gO` opens the prose
window with the evidence at the top — the line the tour was written against, and
the line that is there now — so you can judge the relocation yourself.

Below `match_floor` (0.6 by default) there is no plausible candidate and the step
is reported broken, exactly as a dead `pattern` is. This is a floor under "did we
find it at all", not a confidence cutoff — without one, a deleted line resolves
to whatever the least-bad line in the file happens to be.

**`line` alongside `text` is a tie-break, not a fallback.** When the quoted text
occurs several times, the occurrence nearest `line` wins; when the text is gone
entirely, the step breaks rather than falling back to `line`. Giving both is
recommended: it costs the author nothing, resolves ambiguity here, and is what
VS Code will use, since `text` is a tour.nvim extension.

### `symbol` — anchoring to meaning instead of text

```json
{ "file": "lua/tour/init.lua", "symbol": "M.start", "description": "..." }
```

A regex anchors to characters; `symbol` anchors to a *definition*. When
`M.step` gained a third parameter, the pattern `function M\.step\(step, lines\)`
stopped matching — a symbol anchor would not have noticed. It is also far easier
for an agent to get right than a hand-escaped regex.

`M.start` matches a definition named either `M.start` or `start`. Resolution
prefers Treesitter's `locals` query and falls back to walking the tree for
definition-shaped nodes, so it works wherever a parser is installed, with or
without query files. If the symbol is not defined in the file, the step is
reported broken — it never falls back to `line`.

`symbol` is a tour.nvim extension. VS Code ignores unknown fields, so a tour
using it still opens there; give the step a `line` as well if you want a
sensible fallback in another editor.

### `notes` — margin notes, on the lines themselves

A step's description explains a block from outside; the reader still has to map
sentence three to line five. `notes` closes that gap: short remarks pinned to
individual lines of the step's code, rendered as quiet virtual text at the end
of each line while the step is showing.

```json
{
  "file": "src/Card.tsx",
  "text": "const totals = decks.reduce((acc, d) => {",
  "line": 42,
  "description": "This builds the accumulator the next step divides.",
  "notes": [
    { "text": "    acc.new += d.newCount", "line": 44, "note": "denormalised on the deck row" },
    { "text": "    return acc", "line": 47, "note": "raw counts, no division yet" }
  ]
}
```

```
  const totals = decks.reduce((acc, d) => {
    acc.new += d.newCount   ◂ denormalised on the deck row
    ...
    return acc              ◂ raw counts, no division yet
```

The card carries the narrative — *why* this code is here, what it sets up for
the next step. The notes carry the mechanics — *what and where* — on the lines
themselves.

Each note is anchored exactly like a `text` step: quote the line verbatim, add
`line` as a tie-break. Notes resolve independently of the step's own anchor, so
they tolerate the same drift and survive each other's lines moving. A note is
one line; a longer thought belongs in the description. A note whose line is
gone is skipped at play time and reported by `:TourCheck`, like a dead link.

Notes are a tour.nvim extension; VS Code ignores the field. Highlight group:
`TourNote`.

### `diagram` — a picture in the card, every box anchored

Some flows are a shape before they are a sequence of lines: who calls whom,
which way a request travels, where a retry loops back. A step can carry a
`diagram`, drawn in box-drawing characters inside the card, under the prose:

```json
{
  "file": "lua/tour/session.lua",
  "symbol": "M.goto_step",
  "description": "Every move funnels through here.",
  "diagram": {
    "kind": "flow",
    "nodes": [
      { "id": "goto", "label": "goto_step", "file": "lua/tour/session.lua", "symbol": "M.goto_step" },
      { "id": "resolve", "label": "resolve.step", "file": "lua/tour/resolve.lua", "symbol": "M.step" },
      { "id": "show", "label": "render.show", "file": "lua/tour/render.lua", "symbol": "M.show" }
    ],
    "edges": [
      { "from": "goto", "to": "resolve", "label": "step" },
      { "from": "resolve", "to": "show", "label": "loc" }
    ]
  }
}
```

```
        ┌───────────┐
        │ goto_step │
        └─────┬─────┘
              │ step
       ┌──────▼───────┐
       │ resolve.step │
       └──────┬───────┘
              │ loc
       ┌──────▼──────┐
       │ render.show │
       └─────────────┘
```

Three kinds:

| `kind` | | Shape |
| --- | --- | --- |
| `calls` | an indented call tree, naming the file wherever the tree crosses into a new one | `root`: a node with nested `children` |
| `sequence` | participants as lifelines, messages as arrows in time order | `participants` (nodes) + `messages` (`from`, `to`, `label`, `reply`) |
| `flow` | boxes and arrows, laid out in layers, `down` (default) or `right` | `nodes` + `edges` (`from`, `to`, `label`, `dashed`), `direction` |

**Every node is anchored the way a step is** — `file` plus `text`, `symbol`,
`pattern` or `line` — or points at another step with `"step": 4`, or carries
neither and is just a label. The anchors resolve through the same code as steps,
on every visit:

- the node for the code the step is on draws **bold** — you are here;
- a node whose code has gone draws in the broken colour, and `:TourCheck`
  reports it like any dead anchor;
- `Enter` lists the linked nodes after the prose's own links; inside `gO`,
  `Tab` / `S-Tab` walk the nodes and `Enter` follows the one under the cursor.

A picture cannot wrap, so **the card widens to fit it**, up to the window,
giving up its indent first. When even that is not enough the diagram degrades
in steps it tells you about, under the picture: shorter labels, then a
left-to-right flow redrawn top-down, then a plain list of connections with
every node still followable. It never draws a cut-off picture silently.

Flows are laid out Sugiyama-style — cycles broken, nodes ranked and reordered to
uncross the edges, long edges given channels of their own — and every edge is
routed on the character grid as a cheapest path, where bends and crossings cost
extra and boxes cannot be crossed. Back edges and long edges need no special
cases; a self-loop becomes a `↻ label` beside its box.

Diagrams are a tour.nvim extension; VS Code ignores the field.

### `diff` — a review tour, explaining a change

A tour can be pinned to a diff and explain it — a branch, a commit, the work
you have not committed yet — the way a reviewer wishes every PR came:

```json
{
  "title": "Bounded cache",
  "diff": { "base": "4f1c2a9…", "head": "9a8b7c6…", "ignore": ["*.lock"] },
  "steps": [
    { "stage": "Entries carry metadata", "file": "cache.lua", "symbol": "M.set",
      "description": "Values are stored wrapped, so each can count its hits." },
    { "stage": "Eviction replaces clear", "file": "cache.lua", "side": "old",
      "symbol": "M.clear", "description": "`clear` is gone: nothing needed it." }
  ]
}
```

- `base` and `head` are any revisions git understands; leave `head` out to
  explain the working tree. Prefer commit ids: a branch name moves.
- A step reads the **new** side of its file by default, and the **old** side
  with `"side": "old"` — the only place deleted code can still be pointed at.
  An old-side step opens a read-only `tour://<rev>/<file>` buffer. Diagram
  nodes take `side` too.
- Wherever the tour lands, the change is drawn into the code: lines this side
  has washed in its colour, the other side's lines hanging in place as virtual
  lines, and the changed part of a rewritten line picked out on both.
- `:TourDiff` puts the other side beside the step in Vim's own diff mode, and
  stays on as you step; `:TourChanges` lists every hunk with the steps that
  explain it.
- `:TourCheck` also checks that both revisions exist, and reports how many
  of the diff's hunks the tour walks. That is information, not a rule: a good
  review tour explains what matters and leaves the mechanical rest to the
  diff. `:TourChanges` shows which hunks it leaves out. The tour directory is
  never part of the change.

Only git and Neovim's own diff are used — no other plugin.

### Links

`[label](target)` in a description renders as just the label. `Enter` (or
`:TourFollow`) follows it; with several links in a step you get a picker.

You cannot put a cursor **in** the inline prose — it is virtual text, so there
is no buffer position there and nothing for `gf` to sit on. That is what `gO`
(`:TourOpen`) is for: it opens the same description as real markdown text in a
window placed **exactly on top of the block**, at the same position, width and
height, so it reads as stepping into the prose rather than opening something
else. `path` is set to the repo root, so `gf`, `/`, `y` and `Enter` all work
normally — both `Enter` and `gf` follow the markdown link the cursor is inside,
as well as any bare path. When the step has a diagram it is in there too, as
text: `Tab` / `S-Tab` hop from node to node, `Enter` follows the one under the
cursor. `q` or `Esc` closes it and you are back on the code.

Link targets are verified by `:TourCheck` too — a dead link is the same defect
as a dead anchor.

| Target | |
| --- | --- |
| `path/to/file.lua` | opens the file, repo-relative |
| `path/to/file.lua:42` | ...at a line |
| `path/to/file.lua#pattern` | ...at the first match of a pattern |
| `#4` or `step:4` | jumps to another step of this tour |
| `https://...` | handed to `vim.ui.open` |

### Checking a tour

```sh
nvim --headless -c 'TourCheck' -c 'qall'    # exits non-zero if any anchor fails
```

`:TourCheck` resolves every anchor of every tour without playing them —
steps, notes, links and diagram nodes. Headless
it prints a report and exits non-zero; interactively it fills the quickfix list
with the broken steps, pointing at the `.tour` file where the fix goes.
`:checkhealth tour` reports the same thing as part of a wider check.

### Statusline

`require('tour').status()` returns `Tour 3/12 — The wire`, or an empty string
when no tour is playing. Set `ui.winbar = true` to have the plugin put the same
string in the winbar of the window the tour plays in (off by default — the
winbar is your layout, not the plugin's).

## Writing tours with an AI agent

The repo ships the authoring instructions as a Claude Code skill in
[`skills/writing-tours/`](skills/writing-tours/SKILL.md). Copy it into your
personal skills directory once and it is available in every project, loaded
only when a tour is being written:

```sh
cp -r /path/to/tour.nvim/skills/writing-tours ~/.claude/skills/writing-tours
```

A copy rather than a symlink, deliberately: sandboxed and remote Claude Code
sessions often mount `~/.claude` without the directory the plugin lives in,
and a symlink pointing out of the mount dangles silently — the skill just
never appears. Re-run the copy when the skill changes.

The agent picks it up when asked to explain a flow or write a tour, or invoke
it explicitly with `/writing-tours`.

The skill carries its own verifier, `verify.lua`, which the agent runs with
`nvim -l` — the same on Linux, macOS and Windows, needing no shell and no user
config. It finds tour.nvim on the runtimepath or in the usual plugin-manager
directories (or `$TOUR_NVIM`), checks every anchor and diagram node, and prints
every card as it will render, so the agent can read its diagrams back.

For other agents (or if you prefer always-on instructions), drop this into your
`CLAUDE.md` / `AGENTS.md`:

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
      "text": "the anchored line, copied exactly as it appears",
      "line": 42,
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
- **Anchor with `text`: copy the line, do not describe it.** Give the line
  exactly as it appears in the file, leading whitespace and all, plus its `line`
  number. Copying cannot go wrong; escaping a regex can. It also survives the
  line being edited later, where a regex would simply stop matching.
- **One line per `text`.** If the step is about a block, quote its most
  distinctive single line — usually the head.
- **`line` disambiguates, it does not rescue.** When the same text appears more
  than once the nearest occurrence to `line` wins. If the text is gone the step
  breaks; it never silently lands on `line` instead.
- **`symbol` is the alternative when a step is about a definition** that you
  expect to move wholesale: `"symbol": "M.start"` finds it wherever it went.
  `pattern` (a JS regex) still works and is what VS Code understands, but prefer
  `text` — escaping is the thing most likely to go wrong.
- **Put the mechanics in `notes`, the narrative in `description`.** When a
  step's block has lines that each deserve a remark, pin them in place:
  `"notes": [{"text": "the line, quoted verbatim", "line": 44, "note": "one
  short clause"}]`. They render at the end of those lines, next to the code
  they describe. The description then says why the block matters, instead of
  walking it line by line. One line of text and one clause of note each.
- **Link related places** with `[label](path/to/file.ts)`,
  `[label](path/to/file.ts:42)` or `[label](#4)` to point at another step. The
  label is what shows; the target is followable.
- Give every step a `title`; it is what shows in the step list and in the
  virtual text left behind after the prose is dismissed.
- **When the point is a shape — a branch, a cycle, a fan-out, who calls whom —
  add a `diagram` to the step** instead of drawing ASCII art: `"kind": "flow"`
  (`nodes` with `id`/`label`, `edges` with `from`/`to`/`label`),
  `"sequence"` (`participants`, `messages` in order) or `"calls"` (`root` with
  nested `children`). Anchor every node that is real code like a step (`file`
  plus `text` or `symbol`). 3–8 nodes, labels of a word or two.
- 5–12 steps. Longer than that and it is a document, not a tour.

**Then verify it, and do not tell me it is done until this passes:**

```sh
nvim --headless -c 'TourCheck' -c 'qall'
```

It resolves every anchor and diagram node and exits non-zero with the offending
step numbers if any of them fail. A tour whose anchors do not resolve is worse
than no tour, because it sends me to the wrong line with confident prose
attached. Then read the cards back as they will render, diagrams included:

```sh
nvim --headless -c 'TourPreview <name>' -c 'qall'
```
````

## Dimming (experimental)

While a step is showing, every line outside the step's *scope* is washed toward
the background, so the code the prose is about is the only code at full colour.
The prose says "look here"; dimming makes the screen agree.

The scope is the smallest definition-shaped Treesitter ancestor of the anchor —
usually the enclosing function or class — so a whole construct stays lit, not
one line in a sea of grey. Without a parser it falls back to the
blank-line-delimited paragraph around the anchor.

It is a wash, not a wall: only the foreground is dimmed, and the surrounding
code stays readable — the point is "read this first", not "there is nothing
else".

`gz` toggles it for the rest of the tour — the `focus` hint in the prose's
footer gains a `✓` while it is on. `q` clears it along with the prose, and
`ui.dim = false` turns it off entirely. A broken step never dims: greying
out everything around a guess would lend it confidence it has not earned.

### Term links (experimental)

Dimming's counterpart, inside the lit scope: every identifier the step's prose
names in backticks — `` `job_id` ``, `` `M.start` `` — is underlined where it
occurs in the scope, in the accent colour. The explanation's words and the
code's words are the same words, and now they look it.

It costs the author nothing: the terms are read out of the description the
prose already has. Whole words only (`start` never lights up inside
`restart`), phrases and fenced code blocks are ignored, and a trailing `()` is
dropped so `` `helper()` `` finds `helper`. Cleared with the prose;
`ui.link_terms = false` turns it off. Highlight group: `TourTerm`.

## Configuration

Defaults, all optional:

```lua
require('tour').setup {
  tour_dir = '.tours',
  match_floor = 0.6,     -- lowest similarity a `text` anchor may resolve at
  mappings = {
    next = { 'L', ']t' }, -- one key or a list of keys, per action
    prev = { 'H', '[t' },
    stage_next = 'J', -- jump to the next stage's first part
    stage_prev = 'K', -- back to this stage's first part, then the previous stage's
    dismiss = 'q',
    follow = '<CR>', -- follow a link without leaving your code
    open = 'gO',     -- open the prose in a window you can enter
    here = 'g.',     -- go back to the step you are on
    dim = 'gz',      -- toggle focus (dimming) for the rest of the tour
    help = 'g?',     -- show every live tour key in a small float
  },
  ui = {
    width = 64,          -- columns; a value <= 1 is a fraction of &columns
    style = 'card',      -- 'card' | 'rail' | 'plain'
    border = 'rounded',  -- 'rounded' | 'single' | 'double' | 'solid' | 'none'
    position = 'inline', -- 'inline' | 'beside' | 'far' | 'cursor'
    inline_side = 'above', -- which side of the anchor inline prose sits on
    max_height = 0.4,    -- float height cap, as a fraction of the screen
    highlight_code = true,
    dim = true,          -- experimental: dim the code outside the step's scope
    link_terms = true,   -- experimental: underline the prose's `terms` in the code
  },
}
```

Set any mapping to `false` to leave that key alone; an action with several keys
takes them as a list. The footer lists whichever mappings are enabled (the
first key of a list), so disabling one removes it from the hint.

### Colours

Nothing is hardcoded and nothing links to `NormalFloat` — the prose sits *in*
your buffer, so borrowing a floating window's palette makes it read as a foreign
surface. Instead every colour is mixed from your colorscheme's `Normal` plus one
accent taken from `@markup.heading` / `Title` / `Function`, and recomputed on
`ColorScheme`. On a transparent colorscheme no background is set at all.

Two styles matter most:

- `style = 'card'` (default) — a panel tinted a few percent off your buffer
  background, a dim border, and an accent rail down the left edge.
- `style = 'rail'` — no box and no background, just the accent rail and the
  title. The lightest possible touch.

Every group is still `default`-linked, so defining any of them yourself wins:
`TourFloat`, `TourFloatBorder`, `TourRail`, `TourTitle`, `TourFooter`,
`TourBold`, `TourItalic`, `TourCode`, `TourLink`, `TourHighlight`,
`TourAnchorLine`, `TourSign`, `TourVirtText`, `TourBroken`, `TourBrokenBg`,
`TourDim`, `TourTerm`, `TourTrail`, `TourMap`, `TourMapCurrent`,
`TourDrift1`–`TourDrift4`, and for diagrams `TourDiagramBox`, `TourDiagramEdge`,
`TourDiagramLifeline`, `TourDiagramNode`, `TourDiagramText`, `TourDiagramLabel`,
`TourDiagramHint`, `TourDiagramHere`.

`TourDrift1`–`4` are the drift ramp, worst to best. They are mixed from your
colorscheme's `DiagnosticError`, `DiagnosticWarn` and `DiagnosticOk` so the scale
runs red → orange → yellow → green in whatever palette you use.

### Markdown in a description

Rendered inline: `code spans`, **bold**, *italics*, headings, lists,
blockquotes, rules, and `[links](path/to/file.lua)` (the label shows, the target
does not). Fenced code blocks are syntax-highlighted with Treesitter when a
parser for the fence's language is installed — set `ui.highlight_code = false`
to render them plain.

## Development

```sh
make test    # unit tests for the pure modules
make smoke   # end-to-end playback in a throwaway repo
make check   # both
make fuzz    # differential test of the pattern translation (needs node)
```

No test-runner dependency; `check` runs headless on the `nvim` in `$PATH`.

`make fuzz` is the one exception, and the reason for it is worth stating. The
JS-regex-to-Vim-pattern translation is the one place where being subtly wrong is
both easy and invisible — a pattern that still matches, but a column off, puts
confident prose next to the wrong code. So it generates a few thousand JS
regexes, matches each one with a real JavaScript engine and with the Vim pattern
it translates to, and fails if the two land in different places. It found five
mistranslations that 130 unit tests had not, most of them in `\b`, plus one
pattern that hung Neovim outright — Vim falls back from its NFA engine to an
exponential backtracking one on complex patterns, so `resolve.compile` now pins
the engine. Each finding is also a case in `tests/resolve_spec.lua`, so
`make check` covers them without node.

```sh
make fuzz FUZZ_COUNT=8000     # more patterns
FUZZ_SEED=99 make fuzz        # a different corpus
```

Anchors are checked separately, against the real files: `:TourCheck`, or
`nvim --headless -c TourCheck -c qall` in CI.

## Non-goals

Recording tours from inside Neovim; CodeTour's `commands` / `shellCommands` /
`nextTour` directives; pinning a tour to a git ref; multi-repo tours; a
tree-view sidebar.
