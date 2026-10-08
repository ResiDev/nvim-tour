---
name: writing-tours
description: Write a playable code tour (.tours/*.tour, CodeTour format) instead of prose full of file:line references. Use when asked to explain how a flow works across several files, how a subsystem fits together, or to "write a tour" — the user plays it in their editor with tour.nvim or VS Code CodeTour.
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
invariant, one decision — and is told through **parts**: steps of one to three
sentences, each anchored to the exact line it is about, often across several
files. The reader walks parts with `H`/`L` and jumps stages with `K`/`J`; while
they are on one part, the stage's other parts show as collapsed one-liners at
their anchors, so the stage reads as one explanation scattered through the code
rather than one essay next to it.

This shape exists to stop a failure mode: an explanation written as one long
card is disconnected from the code — the reader gets a wall of prose beside a
wall of code and must join them up themselves. Split the same explanation into
parts and every sentence sits on the line that proves it.

So: **do not write a paragraph and anchor it once. Write each sentence where
it belongs.** If a description mentions three places, that is a stage with
three parts, not one step with three mentions.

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

A step may also carry a `diagram`, drawn inside its card under the prose:

```json
"diagram": {
  "kind": "flow",
  "direction": "down",
  "nodes": [
    { "id": "list", "label": "listDecks", "file": "convex/decks/list.ts", "text": "export const listDecks = query({" },
    { "id": "tile", "label": "DeckTile", "file": "src/components/DeckTile.tsx", "symbol": "DeckTile" },
    { "id": "db", "label": "decks table" }
  ],
  "edges": [
    { "from": "db", "to": "list", "label": "rows" },
    { "from": "list", "to": "tile", "label": "row.deck" }
  ]
}
```

Kinds: `flow` (`nodes` + `edges`, each edge `from`/`to`/optional `label`,
`dashed`; `direction` `down` or `right`), `sequence` (`participants` with
`id`/`label`, `messages` with `from`/`to`/`label`/optional `reply: true`),
`calls` (`root`: a node with nested `children`, no ids). Nodes take the same
anchors as steps, or `"step": n` to link to a step.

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
  stand on its own. It may spend two or three sentences on context the code
  can't show — what problem this piece solves, what the code is trying to do,
  how it fits into the rest of the system — before making the stage's own
  point. Every later part can then assume that vocabulary.
- **The first stage orients the whole tour.** Anchor it on the flow's entry
  point (for "how does X happen" tours) or the central data structure (for
  "how does X fit together" tours). Its opening part carries the tour-level
  context: what this subsystem is for and what the main actors are called.
  Hand out names and the question, not answers — later stages do the walking.
- **Order the stages as an argument, not as a file listing.** Each stage
  should be where it is because the previous one made it the next question.
  Parts within a stage follow the point's own logic — definition before use,
  cause before effect.
- **Each description says what changed in the reader's understanding**, not
  what the code on screen says. They can read the function. Say why it matters
  here, what it implies about the part before, or what to watch for in the
  part after. If a description would survive being pasted under a different
  anchor, rewrite it.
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
- **Draw a `diagram` when the point is a shape**, not when it is a line. A
  stage's opening part is the usual home: the picture frames the walk the
  later parts make through the code. Use `flow` for data or control flow and
  state machines (`direction: "right"` for short pipelines), `sequence` for
  who-calls-whom over time and request/response, `calls` for a call tree from
  an entry point. Anchor every node that is real code (`file` + `text` or
  `symbol`, exactly like a step), or point it at a step with `"step": 4`; a
  node with neither is a plain label — fine for "user" or "disk". Keep it
  small: 3–8 nodes, labels of a word or two, edge labels short. A diagram
  restating what the parts already walk in order adds nothing — draw the
  branch, the cycle, the fan-out, the thing a list of steps cannot show.
  Dead diagram nodes fail verification like dead anchors.
- **Link related places** in a description with `[label](path/to/file.ts)`,
  `[label](path/to/file.ts:42)`, `[label](path/to/file.ts#pattern)`, or
  `[label](#4)` to point at another step. The label is what shows; the target
  is followable, and dead links fail verification like dead anchors do.
- `title` on a part is optional — the stage titles the card. Give solo steps
  (outside any stage) a `title`; it is what shows in the step list.
- 3–7 stages of 1–5 parts each. Longer than that and it is a document, not a
  tour.

## Verify — the tour is not done until this passes

```sh
nvim --headless -c 'TourCheck' -c 'qall'
```

This resolves every anchor, link, note and diagram node of every tour in the repo, prints a
report, and exits non-zero naming the offending steps if any fail. Fix and
re-run until it passes. A tour whose anchors do not resolve is worse than no
tour, because it sends the reader to the wrong line with confident prose
attached.

If you edited the code a tour describes, re-run the check afterwards — `text`
anchors tolerate drift and report a confidence score, but deleted or rewritten
lines break their steps.
