# Command faces: labels and icons from core

Core owns the words the player sees for a command or a setting, and an optional icon (id and vector shapes). A front end draws the icon and lays out its own controls. The help text is core's and names commands by these labels, so labels written anywhere else drift from it. Decision record: `docs/adr/0029-command-faces.md`.

## Shape

- **`Face { label, typed?, icon?, aria?, help? }`** (`src/core/face.zig`): one struct, one pure constructor `Face.init(label, extras)`. Every field but `label` is optional.
  - `label` is the visible word and the tooltip (`title`); there is no separate tooltip field.
  - `typed` is the word the player types, which the terminal parser matches (`SaveAs`, `Rewind`); the terminal legend shows it through the prefix algorithm ("(R)ewind"). Setting rows and menu-only entries have none.
  - `aria` is the accessible name when it must say more than the label ("Clear selected cell"); `Face.ariaName()` gives it, or the label when absent.
  - `icon` is an `Icon` (id and vector shapes, `src/core/icons.zig`) the front end draws.
  - `help` is the id of a Help catalog entry (`src/core/help/catalog.zig`); several rows may share one entry. Absent, the row has no help link. A test checks every id exists.
- **Command rows** (`Commands`, `SessionCommands` in `src/core/command.zig`) are a tag and a `face`. `command.getName(tag)` is the face's `typed`; `command.face(tag)` is the face.
- **Menu-only entries** (`command.MenuOnly`: Settings, About) are a key and a face with no command behind them; each front end opens them itself.
- **Setting rows** (`src/core/config_table.zig`) are a field, a `face` and a kind (`Row.label()` reads the face).
- **The legend** stays booleans: which commands are enabled. It is the "pad bar" in core's terms. Core has no pad.

## Wasm

`getCommandTable()` serializes every command row and menu-only entry once as `{rows: [{tag, typed, label, icon: {id, shapes}|null, aria, help}]}` (`tag` is `menu` for the tagless Menu word, and the key for a menu-only entry). `getConfigTable()` rows carry the same `label, icon, aria, help`. JS keeps both tables in the session and looks a face up with `faces.commandFace(table, tag)` or `faces.settingFace(table, field)`. A new row is a core table edit: the boundary and the lookup do not change.

## Front ends

- **Web and Android (same shell):** the page chooses which keys the pad shows and where (`src/wasm/play_pad.js`), draws core's shapes for each icon (`faces.iconSvg`), and puts the face on the control (`faces.dress`: `title` is the label, `aria-label` the aria name, `data-help` the Help entry). The menu items take their text from the command table (`menu_bar.js` `labelCommandItems`) and the four menu titles from its `menu_file`, `menu_edit`, `menu_view` and `menu_help` entries (`labelMenuTitles`; `page.html` carries no title text); the hamburger and gear keep their pictures and are named from the `menu` and `settings` rows. Toggles (Pencil, Auto Pencil) keep the `aria-pressed` look; one icon per row, no on/off icon.
- **Native:** draws no icons. Its Menu groups its rows under the same four titles (`Menu.title`) and draws core's `label` for each row (`src/native/ascii/menu_entry.zig`); its parser and legend line keep working from `typed`.

## Help

Help is a core command (`help`, in `SessionCommands`) with an optional `focus`: the Help entry id of the control the player last used. Core's flow answers with the `show_help` step carrying that id, and then shows the board again. Every front end carries the step out: the terminal shows its contents list (`Facade.showHelp`), web and Android open the viewer. The terminal Menu's Help pick and the web Help row both send the command; F1 on web presses that row. `getHelpContents(focus)` is core's contents: when `focus` names an entry, `contents.focus` is that entry and the viewer lists it first; unknown or absent, it is null. The web page only remembers which control was last focused (`data-help`) and passes the id.

Game Info is a core command (`game_info`, in `SessionCommands`, typed `Info`). Core builds the facts and sentences (`src/core/game_info.zig`) and its flow answers with the `show_game_info` step carrying the text, then shows the board again. The terminal prints the text with its prompt (no box); web and Android open the prompt dialog, and the current-file label is a button that sends the same command. Greyed by `legend.game_info` when there is no game.

## Icons

Inline SVG, 24×24 viewBox, stroke only (`fill: none; stroke: currentColor; stroke-width: 2; stroke-linejoin: round; stroke-linecap: round`), the style of the menubar's `menu-icon`. Digits stay text. The hamburger and gear are the existing menubar SVGs.

The shapes live in core (`src/core/icons.zig`): one `Icon { id, shapes }` per icon, `shapes` being the SVG elements for that frame. They travel in the face as `icon: {id, shapes}`; a front end draws them (web: `faces.iconSvg`) or ignores them and shows the label. No front end keeps a copy. Ids: `eraser` (clear), `undo`, `redo`, `pencil` (pencil mode), `bulb` (hint), `region` (show_region).

## Not covered

The web File menu's Import and Export submenus (`src/wasm/menus/web_file_menu.js`) name themselves and their "Puzzle…" and "Saved game…" items in the page: they exist only on web, so they are not a shared row.
