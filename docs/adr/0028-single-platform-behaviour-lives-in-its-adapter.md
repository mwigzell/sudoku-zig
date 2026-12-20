# ADR-0028 — Behaviour only one platform has lives in that platform's adapter

Status: accepted.
Date: 2026-12-20

## Decision

Core owns policy, text and flow only for behaviour **every** front end really has. The test for
any behaviour: would native, web and Android all do it? If not, it is not core's.

- **A platform fact stays in that platform's adapter, text included.** Core's contract with a
  write is "it worked or it failed"; it does not host a dialog, a retry loop or wording for
  something one arm alone can produce.
- **Parity covers what every arm does.** A scenario asserts a contract all arms share. A
  difference between platforms is not a parity contract, and covering it with a `not_on` entry
  only hides it. The aim is that `not_on` becomes obsolete. Only the owner adds or removes an entry.
- **A difference an arm cannot stage is not an exemption.** If native can answer a step
  (`.failed`, `.cancelled`) the runner injects it, as with the generator seam, instead of
  exempting native.
- **Platform differences are covered by the platform's own tests**, not by parity.

This refines the central-plumbing rule (AGENTS.md, rule 9): that rule keeps shared behaviour out of
adapters; this one keeps single-arm behaviour out of core.

## What it decided

- **`taken` (Android).** An earlier install owns the file, or its permission is gone. Android
  alone produces it. The Android adapter (`android_steps.js`, `writeUserFile`) shows the
  "Can't save" alert with "Choose file" and "New name", no dismiss, and asks again whenever a
  picker closes. Core hears only the write's result. `Wrote.taken`, the `reclaim_file` step and
  the `TAKEN_*` text left core. Device scenarios in `FileBridgeTest.java` cover the alert.
- **Save As on Android stays plain.** The player has just made the file in the picker, so a
  refusal is very unlikely and a retry offers the same picker again. A failure there is a
  generic failure, not the alert.
- **Open and Save As target after the write (web).** The browser holds no path, so web binds no
  file and later writes go to the default file. That is a platform difference, covered by web's
  own tests; the parity scenarios assert only that Open loads the board and Save As writes the
  file.
- **Generation failure and cancel.** Native's real generator cannot fail, but its step handler
  can answer `.failed` and `.cancelled`; the shell's generator is an injected seam, so the three
  generation scenarios run on every arm with no exemption.

## Consequences

- A new platform-only behaviour starts in the adapter. It moves to core only when a second arm
  gains it.
- Adapter-owned text is compared in tests against the adapter's own constants.
- Known adapter-side policy to review under this rule: Android's pointer persistence after Open
  (`rememberLoadedFile`, `android_steps.js`).
