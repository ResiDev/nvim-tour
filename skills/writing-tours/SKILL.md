---
name: writing-tours
description: Write a playable code tour (.tours/*.tour, CodeTour format) instead of prose full of file:line references. Use when asked to explain how a flow works across several files, how a subsystem fits together, or to "write a tour" — the user plays it in their editor with tour.nvim or VS Code CodeTour.
---

# Writing code tours

When explaining how a flow works across several files, write a CodeTour file
instead of prose full of `file.ts:48` references. The user plays it back inside
their editor, step by step, with each step's explanation rendered next to the
actual code. The tour player is tour.nvim (or VS Code's CodeTour); you are the
author.

Save the tour to `.tours/<kebab-case-name>.tour` at the repo root, then tell
the user the command to play it: `:Tour <name>`.

## Format

JSON, CodeTour schema:

```json
{
  "$schema": "https://aka.ms/codetour-schema",
  "title": "Short answer to the question that was asked",
  "description": "One sentence on what the tour establishes.",
  "steps": [
    {
      "file": "path/relative/to/repo/root.ts",
      "text": "the anchored line, copied exactly as it appears",
      "line": 42,
      "title": "Three or four words",
      "description": "Markdown. What this changes about what the reader now knows.",
      "notes": [
        { "text": "    return acc", "line": 47, "note": "raw counts, no division yet" }
      ]
    }
  ]
}
```

Per step: `file` and `description` are required. Anchors, in resolution order:
`text` (the line quoted verbatim), `pattern` (JS-flavoured regex), `symbol` (a
definition's name, Treesitter-resolved), `selection` (1-based start/end
positions), `line` (1-indexed). `title` is strongly recommended. `notes` is
optional: short remarks pinned to individual lines, rendered at the end of
those lines while the step shows.

## Rules

- **Order the steps as an argument, not as a file listing.** Each step should
  be where it is because the previous one made it the next question. If the
  steps could be reordered without loss, the tour has no thread and should be
  prose instead.
- **Each `description` says what changed in the reader's understanding**, not
  what the code on screen says. They can read the function. Say why it matters
  here, what it implies about the step before, or what to watch for in the
  step after. If a description would survive being pasted under a different
  step, rewrite it.
- **Anchor with `text`: copy the line, do not describe it.** Give the line
  exactly as it appears in the file, leading whitespace and all, plus its
  `line` number. Copying cannot go wrong; escaping a regex can. It also
  survives the line being edited later, where a regex would simply stop
  matching.
- **One line per `text`.** If the step is about a block, quote its most
  distinctive single line — usually the head.
- **`line` disambiguates, it does not rescue.** When the same text appears
  more than once, the occurrence nearest `line` wins. If the text is gone the
  step breaks; it never silently lands on `line` instead.
- **`symbol` is the alternative when a step is about a definition** that you
  expect to move wholesale: `"symbol": "M.start"` finds it wherever it went
  (it matches a definition named `M.start` or `start`). `pattern` still works
  and is what VS Code understands, but prefer `text` — escaping is the thing
  most likely to go wrong. If you do write a `pattern`: JS regex flavour, first
  match from the top wins, and lookarounds/backreferences are refused.
- **Put the mechanics in `notes`, the narrative in `description`.** When a
  step's block has lines that each deserve a remark, pin them in place with
  `notes` — each one anchored like a step: quote the line verbatim in `text`,
  give `line` as a tie-break, keep `note` to one short clause. The description
  then says why the block matters instead of walking it line by line; the
  reader sees each remark next to the line it is about. Dead notes fail
  verification like dead anchors.
- **Link related places** in a description with `[label](path/to/file.ts)`,
  `[label](path/to/file.ts:42)`, `[label](path/to/file.ts#pattern)`, or
  `[label](#4)` to point at another step. The label is what shows; the target
  is followable, and dead links fail verification like dead anchors do.
- Give every step a `title`; it is what shows in the step list and in the
  virtual text left behind after the prose is dismissed.
- 5–12 steps. Longer than that and it is a document, not a tour.

## Verify — the tour is not done until this passes

```sh
nvim --headless -c 'TourCheck' -c 'qall'
```

This resolves every anchor and every link of every tour in the repo, prints a
report, and exits non-zero naming the offending steps if any fail. Fix and
re-run until it passes. A tour whose anchors do not resolve is worse than no
tour, because it sends the reader to the wrong line with confident prose
attached.

If you edited the code a tour describes, re-run the check afterwards — `text`
anchors tolerate drift and report a confidence score, but deleted or rewritten
lines break their steps.
