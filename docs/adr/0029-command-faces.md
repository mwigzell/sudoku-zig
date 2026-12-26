# ADR-0029 — Core owns the face of every command and setting

Status: accepted.
Date: 2026-12-24

## Decision

Core owns the words the player sees for a command, a setting or a menu entry, through one `Face`
(`src/core/face.zig`): its label (also the tooltip), the word typed for it, an icon id, an accessible
name and the id of the Help entry that explains it. Only the label is required.

- **Front ends draw, core names and shapes.** Core holds each icon's vector shapes (`src/core/icons.zig`) so no front end keeps its own copy; a front end draws them, chooses which controls
  it shows and where, and puts the face's words on them. None writes a label, tooltip, accessible
  name or Help link of its own for a core row.
- **No pad in core.** The legend is core's bar of enabled commands; the web pad is the page's
  choice of keys over the same rows.
- **Typed word and label are different fields.** The terminal parser and legend line keep working
  from `typed`; menus draw `label`.
- **Settings is not a command.** Core has no Settings command; the gear and the menu entry have a
  menu-only face and each front end opens Settings itself.
- **One vehicle across wasm.** `getCommandTable()` and `getConfigTable()` each serialize their rows
  once; JS looks a row up by tag or field. A new row is a core table edit.
- **Help is a core command.** Menu → Help sends the `help` command on every front end; core's flow
  answers with the `show_help` step, which each front end carries out by opening its viewer. The
  command may name a Help entry (the control last used); core's contents then list that entry
  first. F1 on web presses the Help row, so it takes the same path.

## Why

The help text is core's and names commands by their labels. Labels and tooltips written in the web
page and the terminal renderer drifted from it ("Copy puzzle" against "Copy", "Region" against
"Show Region") and overran their keys at large font sizes. One source removes the drift and lets
the pad use icons without losing the accessible names.

See `docs/command-faces.md` for the table shapes, the wire format and the icons.
