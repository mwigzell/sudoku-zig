# ADR-0014 — Persistent settings, host bootstrap, and in-app editing

Date: 2026-09-28

## Context

Player preferences lived in code defaults and CLI flags with no durable file and no consistent UI across deployments. Issues **#61**, **#62**, and **#63** (GitHub, closed) shipped a vertical slice: a disk-backed config file, web host bootstrap parity with native, and first-pass menubar/menu wiring.

Gaps that motivated this ADR as a **standing product rule** (not only a one-off ticket):

- Disk is not the product UI — users must not rely on hand-editing JSON for normal preference changes.
- Web boot must not invent difficulty/log defaults in JS when the host already resolved the config from disk + CLI (**#62**).
- Each supported **front-end entry** is a **sibling** (ADR-0011): the same nominal fields in the config should be changeable through that entry's interactive shell where the platform is supported.

## Decision

Where Config lives at runtime, how it changes in session and how it reaches disk: [ADR-0020](0020-config-beside-the-engine-and-the-config-table.md).

### Startup merge (native and web host)

One pipeline, owned by core, resolves the config at startup for native and web host alike: load the file from the data directory, apply the command-line overrides the player actually named, save the player's preferences back, and hand that one resolved config to the runtime. The web host serves it to the page for the first wasm init, so the page never invents its own defaults.

- **The entry supplies capabilities as values; core reads nothing itself.** The host entry resolves the platform data directory and parses the command line; core's pipeline reads neither the environment nor argv, so no core file imports a platform adapter.
- **A missing data directory is core's call.** The entry reports it as unavailable with the platform's reason; core falls back to the working directory, still applies the overrides, writes nothing back, and logs the fall-back once. The entry resolves the capability, core owns the behaviour and its line.
- **The renderer is never saved.** The renderer choice is command-line only.
- **A generating New Game at web boot uses the host-resolved difficulty**, never a page literal. File → New keeps an explicit difficulty picker for that action.

### Persistence and runtime copy

Owned by ADR-0020. **Session bytes** (the in-progress puzzle) stay separate from config: native save files / web page storage — never mixed into the config file.

### In-app editing (product rule)

Every saved config field must be **editable in the supported front end** for that deployment — not only via CLI or manual file edit. Per ADR-0020 the Settings menus on both are drawn from core's config table, so a field with a table row appears in each; a few items (such as the web theme and Auto Save) are placed by hand.

Splitting controls across Settings and View on web is acceptable; hiding a persisted field behind disk-only edit is **not**.

### Solvability warnings

One player toggle (default **off**) drives the proactive "no solution" warnings on move and load (ADR-0012); hint/solve behaviour is unchanged when it is off.

## Consequences

- New persisted prefs follow ADR-0020: a config field plus a row in core's config table; the Settings menus on each platform are drawn from it. Renderer choice is not a persisted pref until product explicitly adds it.
- Renderer kinds stay off the wasm wire.
- Contract tests for the config store, the startup pipeline, the host's config POST merge and web host bootstrap are extended when fields are added.
- ADR-0010's wasm boundary is unchanged; this ADR owns **where config comes from at boot** and **how changes return to disk**, not the REPL-shaped shell.
- ADR-0011's layer table references this ADR for settings ownership rows.
