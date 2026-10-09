---
name: writing-tours
description: Write a playable code tour (.tours/*.tour, CodeTour format) instead of prose full of file:line references. Use when asked to explain how a flow works across several files, how a subsystem fits together, or to "write a tour"; and to explain a change — a branch, PR, commit or uncommitted diff — as a review tour pinned to it. The user plays it in their editor with tour.nvim or VS Code CodeTour.
---

# Writing code tours

When explaining how a flow works across several files, write a CodeTour file
instead of prose full of `file.ts:48` references. The user plays it back inside
their editor with each explanation rendered next to the actual code. The tour
player is tour.nvim (or VS Code's CodeTour); you are the author.

Save the tour to `.tours/<kebab-case-name>.tour` at the repo root, then tell
the user the command to play it: `:Tour <name>`.

## Shape: stages of short parts

A tour is a sequence of **stages**. A stage makes one point — one concept, one
invariant, one decision — and is told through **parts**: short steps, each
anchored to the exact line it is about, often across several files. The reader
walks parts with `H`/`L` and jumps stages with `K`/`J`; while they are on one
part, the stage's other parts show as collapsed one-liners at their anchors, so
the stage reads as one explanation scattered through the code rather than one
essay next to it.

This shape exists to stop a failure mode: an explanation written as one long
card is disconnected from the code — the reader gets a wall of prose beside a
wall of code and must join them up themselves. Split the same explanation into
parts and every sentence sits on the line that proves it.

So: **do not write a paragraph and anchor it once. Put each claim about the
code on the line that shows it.** If a description mentions three places, that
is a stage with three parts, not one step with three mentions. What isn't on
any one line — who uses this, why it was built this way, what goes wrong —
belongs in the stage's opening part, which may be as long as it needs.

## The overview — write it first

Tell them what you are going to tell them; tell them; tell them what you told
them. The stages are the middle. The **map** is the other two: it opens when
the tour starts, saying what is coming and in what order, comes back on `gm`
as a table of contents to jump from, and opens again past the last step as the
recap. Most of it is generated — one row per stage with its parts and files,
the reader's progress, and for a review tour the lines each stage walks and
what the tour leaves out. What you write is the top-level `overview`:

```json
"overview": {
  "description": "A request arrives at the router, is checked by two middlewares, and lands in a handler that talks to the store. First the path it takes, then where it can be refused, then what the store promises.",
  "diagram": {
    "kind": "flow",
    "direction": "right",
    "nodes": [
      { "id": "path", "label": "the path", "stage": 1 },
      { "id": "refuse", "label": "refusals", "stage": 2 },
      { "id": "store", "label": "the store", "stage": 3 }
    ],
    "edges": [
      { "from": "path", "to": "refuse" },
      { "from": "path", "to": "store" }
    ]
  }
}
```

- **Write it before the stages, as their plan.** Two to four sentences: the
  shape of the thing, then the order you will tell it in and why that order.
  If you cannot write it, you do not have stages yet — you have a list of
  places. `overview` may also be just that string.
- **The diagram is optional**, and its boxes are *stages* (`"stage": 2`), not
  code: how the parts of the explanation depend on each other. Draw one when
  the stages are not simply a line; a straight chain adds nothing the table
  does not already say.
- **Stage titles are the table of contents.** They are what the reader scans
  to decide where to jump: make each one a claim ("Eviction replaces clear"),
  not a file name.

## Write for a reader who wasn't there

The reader knows the language and the problem area, but not this codebase, and
was not in the conversation that led to the tour. Write for them:

- **Say each stage's point in plain words before anchoring anything.** With the
  overview as the plan, write a sentence or two per stage that makes sense with
  no code on screen. If a stage's point doesn't, the tour won't make it
  clearer; splitting it across lines only hides that.
- **Define each term the first time it appears**, in bold where it is defined.
  Code names that look like ordinary words need it most: say what they mean
  here, and say "despite the name" when the name misleads. No private
  shorthand, such as `walkthrough=` for a prop.
- **Give anything abstract a concrete case**: who does what, and what happens
  next. "Say an app sends each step to analytics" beats "an observer".
- **When a stage makes a judgement, its first sentence says so**: a bug, a trap
  for later, fine as it is, a trade-off, and how much it matters. The verdict
  is the same everywhere the stage is mentioned, in the overview and the first
  stage too.
- **Say why a design was chosen before what it costs.** Most code is the way it
  is for a reason, and a criticism that skips the reason reads as a
  misunderstanding.
- **Say what you checked.** When a claim rests on running the code, say what
  you ran and what happened. When you could not confirm something, say so.
- **Lay out long openings for reading.** Break them into paragraphs (`\n\n`
  in the JSON), and put a list of three or more things in a bulleted list.

The same opening part, before and after:

> Before: `subscribe` is documented as "calls the listener at once, then on
> each change". The first subscriber also does everything in the diagram: it
> starts hearing `reset`, sends `mounted`, and sends `start`.
>
> After: This is a trap in the Run's interface. Say an app sends each step of a
> tour to analytics while the tour itself isn't drawn. The only way to hear a
> Run change is `subscribe`, and it also switches the Run on: the Run listens
> to the whole page as if its tour were on screen, and takes the user's arrow
> keys.

The first walks the code and leaves the reader to guess the point. The second
gives the verdict, the situation and the harm, so the later parts only have to
show why.

## Format

JSON, CodeTour schema. A step carrying `stage` opens a stage; the steps after
it are its parts, until the next `stage`. (VS Code ignores the field and plays
the parts as ordinary steps — the file stays fully CodeTour-compatible.)

```json
{
  "$schema": "https://aka.ms/codetour-schema",
  "title": "Short answer to the question that was asked",
  "description": "One sentence on what the tour establishes.",
  "steps": [
    {
      "stage": "How one domain answers another",
      "file": "convex/decks/list.ts",
      "text": "export const listDecks = query({",
      "line": 12,
      "description": "This is what the previous stage called. The whole handler is the model for how one domain answers another."
    },
    {
      "file": "convex/decks/list.ts",
      "text": "    return rows.map((row) => row.deck);",
      "line": 48,
      "description": "The query returns `row.deck`, never `row` — the internal counters have no route to the browser."
    },
    {
      "file": "src/components/DeckTile.tsx",
      "text": "export function DeckTile({ deck }: DeckTileProps) {",
      "line": 9,
      "description": "`deck` is five fields, chosen by what this tile draws.",
      "notes": [
        { "text": "  const due = deck.dueCount;", "line": 14, "note": "already rolled up server-side" }
      ]
    }
  ]
}
```

Per step: `file` and `description` are required. Anchors, in resolution order:
`text` (the line quoted verbatim), `pattern` (JS-flavoured regex), `symbol` (a
definition's name, Treesitter-resolved), `selection` (1-based start/end
positions), `line` (1-indexed). `notes` is optional: short remarks pinned to
individual lines, rendered at the end of those lines while the step shows.
`diagram` is optional: a picture drawn in the card — see **Diagrams** below.

## Rules

- **One stage, one point.** The stage title names the point ("How one domain
  answers another", "The wire shape"); its parts are the walk that proves it.
  If you cannot title a stage in a few words, it is two stages.
- **Each part explains one locally coherent piece of the code that contributes
  to the stage’s larger point.** Anchor it to the smallest code location that
  demonstrates that piece, then explain concretely what it does, why it
  matters, and how it connects to the stage. Prioritize clarity over brevity.
  Split a part when the explanation moves to a different code location or a
  distinct idea.
- **The opening part carries the stage's framing.** `K` lands here, so it must
  stand on its own: someone who reads only the opening parts should still get
  the tour's argument. Spend what it takes on context the code can't show —
  what problem this piece solves, who uses it, why it was built this way — and
  define the terms the later parts will use. Every later part can then assume
  that vocabulary.
- **The first stage orients the whole tour.** Anchor it on the flow's entry
  point (for "how does X happen" tours) or the central data structure (for
  "how does X fit together" tours). Its opening part carries the tour-level
  context: what this subsystem is for and what the main actors are called.
  Hand out names and the question. For a tour that argues something, such as
  a design review, state the claim too, so each later stage reads as evidence
  for it.
- **Order the stages as an argument, not as a file listing.** Each stage
  should be where it is because the previous one made it the next question.
  Going from high level to low usually works, across the whole tour or inside
  one stage. Some shapes that often fit, to use, mix or ignore:
  - how does X work: what it's for → the pieces and how they talk → the code,
    in reading order;
  - what's wrong with X: the situation → what goes wrong → why → the evidence
    → what would fix it;
  - what changed: what and why → the design → the implementation.

  Whatever the shape, a term is defined before it is used.
- **Each description says what changed in the reader's understanding**, not
  what the code on screen says. They can read the function. Say why it matters
  here, what it implies about the part before, or what to watch for in the
  part after. If a later part's description would survive being pasted under
  a different anchor, rewrite it. Opening parts are the exception: their
  framing is meant to cover the whole stage.
- **Anchor with `text`: copy the line, do not describe it.** Give the line
  exactly as it appears in the file, leading whitespace and all, plus its
  `line` number. Copying cannot go wrong; escaping a regex can. It also
  survives the line being edited later, where a regex would simply stop
  matching.
- **One line per `text`.** If the part is about a block, quote its most
  distinctive single line — usually the head.
- **`line` disambiguates, it does not rescue.** When the same text appears
  more than once, the occurrence nearest `line` wins. If the text is gone the
  step breaks; it never silently lands on `line` instead.
- **`symbol` is the alternative when a part is about a definition** that you
  expect to move wholesale: `"symbol": "M.start"` finds it wherever it went
  (it matches a definition named `M.start` or `start`). `pattern` still works
  and is what VS Code understands, but prefer `text` — escaping is the thing
  most likely to go wrong. If you do write a `pattern`: JS regex flavour, first
  match from the top wins, and lookarounds/backreferences are refused.
- **Put the mechanics in `notes`, the narrative in `description`.** When a
  part's block has lines that each deserve a remark, pin them in place with
  `notes` — each one anchored like a step: quote the line verbatim in `text`,
  give `line` as a tie-break, keep `note` to one short clause. A note is for a
  line worth a clause; a line worth a sentence is the anchor of the next part.
  Dead notes fail verification like dead anchors.
- **Link related places** in a description with `[label](path/to/file.ts)`,
  `[label](path/to/file.ts:42)`, `[label](path/to/file.ts#pattern)`, or
  `[label](#4)` to point at another step. The label is what shows; the target
  is followable, and dead links fail verification like dead anchors do.
- `title` on a part is optional — the stage titles the card. Give solo steps
  (outside any stage) a `title`; it is what shows in the step list.
- 3–7 stages of 1–5 parts each. Longer than that and it is a document, not a
  tour.

## Diagrams — when the point is a shape

A step may carry a `diagram`, drawn in box-drawing characters inside its card,
under the prose. You describe the structure; tour.nvim lays it out, routes the
arrows and fits it to the reader's window. **Never draw ASCII art yourself** —
not in a `diagram`, not in a fenced block in a description. Hand-drawn art
misaligns, cannot be followed, and is never checked.

**When to draw one.** When a list of steps cannot show the point: a branch, a
fan-out or fan-in, a cycle or retry, a state machine, who-calls-whom over time,
a call tree. Not when the parts already walk the same chain in order — a
picture of `a → b → c` above three parts that go a, b, c adds nothing. The
usual home is a stage's **opening part**: the picture frames the walk its later
parts make. One diagram per stage at most; most tours need one or two.

**Pick the kind by the question:**

| The question | `kind` |
| --- | --- |
| What does this entry point end up calling? | `calls` |
| Who talks to whom, in what order? Request/response, async handoffs | `sequence` |
| Where does data or control go — branches, loops, states? | `flow` |

**Every node that is real code gets an anchor**, exactly like a step: `file`
plus `text` (quoted verbatim) or `symbol`. Or `"step": 4` to link to a step of
this tour. A node with neither is a plain label — fine for things that are not
code: "user", "disk", "the network". The reader can follow every anchored node
(Enter, or gO then Tab), the node for the step's own code is drawn bold, and a
node whose code has gone is drawn red and fails verification.

```json
"diagram": {
  "kind": "flow",
  "direction": "down",
  "nodes": [
    { "id": "db", "label": "decks table" },
    { "id": "list", "label": "listDecks", "file": "convex/decks/list.ts", "text": "export const listDecks = query({" },
    { "id": "tile", "label": "DeckTile", "file": "src/components/DeckTile.tsx", "symbol": "DeckTile" },
    { "id": "empty", "label": "EmptyState", "file": "src/components/EmptyState.tsx", "symbol": "EmptyState" }
  ],
  "edges": [
    { "from": "db", "to": "list", "label": "rows" },
    { "from": "list", "to": "tile", "label": "row.deck" },
    { "from": "list", "to": "empty", "label": "none", "dashed": true }
  ]
}
```

```json
"diagram": {
  "kind": "sequence",
  "participants": [
    { "id": "ui", "label": "DeckTile", "file": "src/components/DeckTile.tsx", "symbol": "DeckTile" },
    { "id": "api", "label": "listDecks", "file": "convex/decks/list.ts", "text": "export const listDecks = query({" }
  ],
  "messages": [
    { "from": "ui", "to": "api", "label": "useQuery" },
    { "from": "api", "to": "api", "label": "aggregate" },
    { "from": "api", "to": "ui", "label": "row.deck[]", "reply": true }
  ]
}
```

```json
"diagram": {
  "kind": "calls",
  "root": {
    "label": "listDecks", "file": "convex/decks/list.ts", "text": "export const listDecks = query({",
    "children": [
      { "label": "requireUser", "file": "convex/auth.ts", "symbol": "requireUser" },
      { "label": "aggregate", "file": "convex/decks/stats.ts", "symbol": "aggregate" }
    ]
  }
}
```

Fields: `flow` takes `nodes` (each with a unique `id`) and `edges` (`from`,
`to`, optional `label`, `dashed`), and `direction` `"down"` (default) or
`"right"` — right only for short pipelines of 3–5 nodes; it is redrawn down
when it does not fit. A `flow` label may span two lines with `\n`. `sequence`
takes `participants` (with `id`) and `messages` in time order (`from`, `to`,
`label`, `reply: true` for a dashed return; `from` = `to` for a self-call).
`calls` takes a `root` node with nested `children`; no ids.

**Keep it small, or it degrades.** 3–8 nodes. Node labels of one to three
words — the function's name, not a sentence. Edge labels of one or two words.
The card is at most as wide as the reader's window; a diagram that does not fit
is drawn simpler — labels shortened, then a right flow redrawn down, then a
plain list — with a note under it saying so. Check the result with
`:TourPreview` (below) and shrink the diagram until it draws without a note.

## Review tours — explaining a change

When asked to explain a diff — a branch, a PR, a commit range, uncommitted
work, "what changed and why" — write a **review tour**: a tour pinned to the
diff. The reader plays it and lands in each changed file with the change drawn
into the code (changed lines washed, removed lines shown in place) and your
explanation beside it. `:TourDiff` puts the before and after side by side, and
`:TourChanges` lists every hunk with the steps that explain it.

**Pick the revisions yourself**, with git:

| Explaining | `base` | `head` |
| --- | --- | --- |
| a branch against main | `git merge-base main HEAD` | `git rev-parse HEAD` |
| one commit | `git rev-parse <sha>^` | `git rev-parse <sha>` |
| uncommitted work | `git rev-parse HEAD` | leave `head` out — the working tree |

Write full commit ids, not branch names: a tour pinned to `main` changes
meaning the next time someone pushes. Then read the change with
`git diff --stat <base> <head>` and `git diff <base> <head>`.

```json
{
  "title": "Bounded cache",
  "description": "The cache now evicts the oldest entry past a limit.",
  "diff": {
    "base": "4f1c2a9e0b7d3c6a5e8f9a0b1c2d3e4f5a6b7c8d",
    "head": "9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b",
    "ignore": ["package-lock.json", "*.snap"]
  },
  "steps": [
    {
      "stage": "Entries carry their own metadata",
      "file": "src/cache.lua",
      "symbol": "M.set",
      "description": "Values are stored wrapped, so each entry can carry its hit count."
    },
    {
      "file": "src/cache.lua",
      "symbol": "M.get",
      "description": "Reads unwrap the entry and count the hit.",
      "notes": [{ "text": "  return entry.value", "note": "callers still get the bare value" }]
    },
    {
      "stage": "Eviction replaces clear",
      "file": "src/cache.lua",
      "side": "old",
      "symbol": "M.clear",
      "description": "`clear` is gone: nothing called it once eviction existed."
    }
  ]
}
```

- **Group by intent, not by file.** A stage is one reason for the change
  ("entries carry metadata", "eviction replaces clear"), told across every file
  that reason touched. Order: the core change first, then what it forced, then
  the mechanical rest (renames, tests, config).
- **Anchors read one side of the diff.** By default the new side — the code
  after the change. `"side": "old"` reads the code before it: the only way to
  point at something the change deleted. Quote lines as they read *on that
  side*. Diagram nodes take `side` too (they default to their step's), so a
  `calls` diagram can show the old call path next to the new one.
- **Explain the diff well; do not walk all of it.** Spend steps on what a
  reviewer needs to understand: the core change, the decisions, the
  non-obvious consequences. Leave mechanical edits (renames, formatting,
  regenerated files) to the diff, or mention them in one step with margin
  notes on a few examples. The check reports how many hunks the tour walks;
  that is a hint for spotting a forgotten part, not a target. Files not worth
  a glance (lockfiles, generated code, snapshots) can go in `diff.ignore` to
  keep that count and `:TourChanges` honest.
- **Say why, not what.** The reader sees what changed in the diff. Your prose
  says why: the problem, the decision, what would break without it.

## Verify — the tour is not done until this passes

From the repo root, with this skill's directory in place of `<skill-dir>`:

```sh
nvim -l <skill-dir>/verify.lua <tour-name>
```

`nvim -l` behaves the same on Linux, macOS and Windows and needs no shell.
The script finds tour.nvim on its own (the runtimepath, then the usual plugin
manager directories; set `TOUR_NVIM=/path/to/tour.nvim` if it cannot), then:

1. **Checks** every anchor, link, margin note and diagram node, naming each one
   that does not resolve — and for a review tour, that both revisions exist.
   It also prints how many of the diff's hunks the tour walks. Exit status 1 if any fail — fix them and re-run. A
   tour whose anchors do not resolve is worse than no tour: it sends the reader
   to the wrong line with confident prose attached. `warn` lines do not fail
   the check; they name diagrams being drawn simpler than written — shrink them.
2. **Prints the map, then every card** as it will render — prose wrapped, diagrams laid out —
   at 120 columns (`verify.lua <tour-name> 90` for a narrower window). You
   cannot see the editor; this is how you read your tour back. Look at each
   diagram: is it the shape you meant, are labels whole, is there a
   `(… shortened …)` or `(… shown as a list)` note under it?
   For a review tour it also prints, under each card, the hunks that step
   explains: check each step sits on the change its prose is about. A card
   followed by `(explains no hunk of the diff)` is anchored beside the change,
   not on it.

**Then read it again as the reader.** The check proves the anchors exist, not
that the tour makes sense, and a tour can pass it and still lose the reader.
Read the map and each stage's opening part on their own, and ask:

- Could someone new say what each stage claims and why it matters?
- Is every term defined before it is used, and every name given before it is
  relied on?
- Does each stage that makes a judgement say so first, and do the overview, the
  first stage and the stage itself give the same verdict?
- Does any claim say more than the evidence, with "every", "always" or "the
  only"?

Fix what fails, then run the check again.

Exit status 2 means tour.nvim was not found. If `nvim` is not installed at
all, or the plugin is not on this machine, say so: the tour is unverified, and
the user should run `:TourCheck` and `:TourPreview <tour-name>` in their editor,
which do the same two things.

If you edited the code a tour describes, re-run the check afterwards — `text`
anchors tolerate drift and report a confidence score, but deleted or rewritten
lines break their steps.
