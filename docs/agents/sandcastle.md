# Sandcastle: one run per issue, one agent per step

The harness that runs an issue's `## Steps` through fresh agents, one step per iteration, and hands a
branch back for a human to accept or drop. It is deliberately **not** an autonomous closer: the host
writes to the tracker, a person decides what happens to the branch, and only a person closes an issue.

The code is `.sandcastle/` (Node/TypeScript, run through `tsx`), the three human commands are
`scripts/sandcastle-*.sh`, and the design record is the GitHub issue it was built from.

## Commands

| Command | What it does |
|---|---|
| `npm run sandcastle -- --issue 116` | Start a run over that issue's steps |
| `npm run sandcastle:plan -- --issue 116` | Print the run's shape — branch, bound, next step, agent-run count — and exit. Never invokes an agent |
| `npm run sandcastle:verdict` | Read the finished run: one block per step verdict, then the whole-branch matrix, then the diffstat |
| `npm run sandcastle:accept` | Merge the run branch into the **current** branch, file its record under `.scratch/sudoku/issues/`, remove its worktree, delete the branch |
| `npm run sandcastle:drop` | Take back the ticks the run wrote, remove its worktree, delete its commits |
| `npm run sandcastle:logs` | Show the newest agent transcript — the live view of a run. `-f` follows it, `-n <lines>` shows more, `--list` lists every transcript |
| `npm run sandcastle:test` | The harness's own `node --test` suites (also wired into `zig build verify`) |

One unaccepted run exists at a time. Aiming at the **same** issue again **continues** that run: same branch, same run directory, ticks and commits kept, and only the unticked steps left to do — a stopped run is resumable, not lost. Aiming at a **different** issue stops until the standing run is accepted or dropped (`decideResume`, `.sandcastle/resume.mts`).

## Continuing a stopped run

`npm run sandcastle -- --issue <the same number>` picks the stopped run back up. Nothing is re-ticked and nothing is re-done: the branch already carries the earlier steps' commits, the issue carries their ticks, and `plan.mts` bounds the run by the **unticked** steps plus the whole-branch review. The run keeps its stamp, so its verdicts and transcripts stay in one directory.

A run aimed at another issue, or one that left no `run.json` record of its aim, is a stop: settle it with accept or drop rather than letting a second run build on it.

## What a run does

1. **Aim.** `--issue N` is read once into a plan, with its labels. A refused plan (an issue without
   `ready-for-agent`, no `## Steps`, or steps written as a numbered list or headings instead of
   `- [ ]` checkboxes) prints the reason and exits 1 without touching the repo.
2. **Preflight**, all fatal: the issue carries `ready-for-agent` (a label check, not a picker: an
   issue on `needs-info`, `ready-for-human` or `wontfix` is refused by the plan, before preflight),
   the working tree is clean, no earlier run's worktree remains (an earlier run's branch is resumed
   when it aimed at the same issue and refused when it aimed at another),
   and `.sandcastle/.env` holds a `GH_TOKEN` (bwrap hides the host's `gh` login).
3. **One sandbox for the whole run**, created once: bwrap, the `pi` agent on `ollama/sandcastle-worker`,
   the host's `~/.pi/agent` mounted, `npm install` before the first agent, `node_modules` copied in. Every
   step commits to the one run branch, cut from the branch the run was started on.
4. **One seed session per run, forked per role.** Before any step, the loop opens one session
   carrying the startup context — system prompt, the project's standing instructions, skills, tool
   schemas, and the domain model `seed-prompt.md` has it read — and records its id on the log. Every
   role then **forks** that seed with its own instruction as the delta. Fork, not resume: a reviewer
   exists to falsify the implementer's work, so it must not inherit the implementer's transcript, and
   a fork gives both a warm prefix and a clean role. An agent that cannot fork stops the run, naming
   that, rather than spawning cold for every step.
5. **Per step, two roles, looped.** An implementer performs that step only (red test, green, one `verify`
   run, red-on-revert proof, docs) and commits once; a reviewer tries to falsify it — re-reading the
   implementer's gate output rather than repeating the run — and writes `.sandcastle/verdict.json`.
   A reviewer that stops the step re-runs the implementer with the reviewer's own words, up to
   `MAX_RETRIES` (3) more times; the stop after the last retry fails the run out. A step with no
   commit, two commits, or a reviewer that commits at all stops the run outright.
6. **The host reads the verdict** and decides (see below). On a pass it ticks that step on the issue and
   records the tick. Nothing else is ever written to the issue, and acceptance criteria are never touched.
7. **After the last tick, the whole-branch review** runs: one more fork reads the entire diff and judges
   the issue's acceptance criteria, writing `.sandcastle/verdict-acs.json`. The host then ticks every
   criterion that session proved — matched one for one against the issue body, so a criterion it invented
   or skipped stops the run — and leaves the issue open. The run exits 0 only if every criterion is proven
   with evidence.

The iteration bound is the **unticked** steps plus that final review; agent runs are two per step plus one,
all forked from the run's one seed. A resumed issue therefore costs only what is left.

Every agent run leaves an `agent-cost` line in the run's log: the session it used and its input,
cached-input and output tokens. The seed's id is logged before the first role runs, so a fork's
cached prefix is traceable to the session it came from, and two consecutive steps can be compared
without opening the agent's own session file.

## The parity window

A step-scoped suspension of the cross-arm parity check, for an issue whose steps change a contract
parity observes — a `CommandTag`, a flow `Step` kind, a fixture `expect` field, a runner step. Parity
compares the front ends **against each other**, so the first arm of such a change is red even when it is
correct. The issue body declares the window, and the gate runs those steps with the check omitted.

```md
## Parity window
off for steps 1–4 (#141) — `zig build verify -Dparity=off -Dparity-off-issue=141`
parity is back on from step 5; final acceptance is plain `zig build verify`
```

The shape `plan.mts` reads, and refuses rather than guesses at:

- The heading is `## Parity window`; the next `##` heading closes the section.
- One line reads `off for steps <first>–<last>`, with an en dash, a hyphen or an em dash between the
  ends; one step on its own is written `off for steps <N>`. A range that runs backwards, or one
  written in words, is a refusal.
- The section names the issue the window belongs to as `(#N)`. That issue must be open: the entry asks
  the tracker once, before a plan is printed or a run starts, and a window with no owner stops there.
- Every step in the range must be a step the issue has; a window that reaches past the last one is a
  refusal, not a shorter window.
- The shape written inside a fenced code block is documentation, never a declaration — an issue that
  documents the window is not an issue that declares one.
- A section whose first line is `closed` is history, so a later run cannot inherit a window; deleting
  the section says the same thing.

The window's steps run the gate with the flag; every other step and the whole-branch review run plain
`zig build verify`. The flag is only ever passed inside a declared window — never to a run without one, and
never to the whole-branch review, which is the integration gate. `scripts/verify-parity-off.sh` refuses it
without an issue number, or for one the tracker does not report open, and prints `── parity OFF (#N) ──`
so the omission is visible in the gate's own log. Steps that do not change a parity-observed contract
declare no window at all, so their green is the plain gate. See ADR-0022 §3 and
`docs/agents/verify-standards.md` for the gate half.

## The device lane: a close gate and a push gate

`zig build verify` runs no Android test: the suite in `src/android/test/FileBridgeTest.java` needs a
connected device, and the harness preflight checks none, so the gate stays device-free. The lane is held
at the two boundaries a branch passes — close and push — and by the scenario a step adds (`AGENTS.md`
rule 11, `implement-prompt.md` step 6).

**Close: one recorded run per branch.** When the issue's branch has Android in scope, the host runs the
closeout (`.sandcastle/closeout.mts`) once the step loop is green, outside the sandbox — the command is
the project's, `ProjectConfig.android.gate.command`, spelled:

```sh
zig build android-gate -Dandroid-methods=<a>,<b> -Devidence-out=<run directory>/android-evidence.json
```

It runs exactly the methods the branch owes — those it adds or changes, those the issue declares under
`## Android scenarios`, and the pinned smoke when it changes none — in one instrumented run, and writes
`android-evidence.json` beside the verdicts: each required method and why, the command, the result, the
device, the duration, the commit, whether the tree was clean, and when. A dirty worktree is refused
before the run, because evidence from uncommitted code proves nothing; with no device the target fails
naming `scripts/android-emulator-start.sh`. The target never skips, and a branch that changes the
Android app without adding, changing or declaring a scenario stops with `no scenario names this change`.

The run then ends `ready to accept` with the evidence in its directory, or `stopped: device` with the
gate's own reason — never a skip, and never a discovery after the merge. `accept` asks again before it
merges: `accept.mts --check` reads the evidence and the branch and refuses with one reason naming the
defect — no evidence, a failed run, another commit, a dirty tree, or a required method the record does
not name — and the close path reuses that check, so an accept cannot skip it. `drop` ignores evidence
entirely, and `archive.mts` copies the file into the accepted record.

**Push: the device-free suite.** A push waits for `zig build push-gate` (`scripts/push-gate.sh`): plain
`zig build verify`, then `zig build verify-slow` (see `docs/agents/verify-slow.md`) — cheapest
first, stopped at the first failure, each lane's status written to
`.push-gate/<commit>.json`. A filtered device run proves a method, which is what a close owes; the
whole device suite and the memory check run once per release, in `zig build push-gate -- --release`,
and a missing device fails that lane rather than skipping it (never skipped). See `docs/agents/push-gate.md`.

## What a verdict must say

A step verdict (`verdict.mts`), every field evidence the reviewer produced itself:

| Field | Meaning |
|---|---|
| `step` | The step it judges; a verdict naming another step stops the run |
| `test_added` | The failing test, as `file: what it asserts`. Empty stops the run |
| `red_on_revert` | What happened when the step's production change was reverted. Empty stops the run |
| `parity` | The gate the implementer ran for this step, `on` or `off (#N)`, as the reviewer read it from the commit. A step outside the window that ran with the check off — or a windowed step that ran the gate whole — stops the run |
| `standards` | `clean`, or the violation; anything else stops the run |
| `on_track`, `drift` | Whether the diff is this step, and whether the branch is still heading for the issue |
| `ac_at_risk` | Criteria this step endangers; any entry stops the run |
| `concerns` | What the next step or the accepting human should know |

The whole-branch verdict carries `criteria` (`criterion`, `status` of `proven`/`unproven`, `evidence`),
`parity_restored`, `parity_line`, `standards` and `concerns`. It passes only when every criterion is `proven`
**with non-empty evidence** and standards are `clean`; an unproven or unevidenced criterion stops the run and
names itself. Each criterion is matched against the issue body by its text: one the issue does not word that
way, or one the matrix leaves out, is a stop — the reviewer may neither invent a criterion nor skip the one
it could not prove. The proven ones are then ticked by the host, exactly as a step is.

The whole-branch review is the integration gate, so it is always handed the gate whole — never a window's
command — and its verdict must quote the parity line that run printed (`project.parity.line`). The host stops
the run when the citation is missing or is not that line, and when a declared window is not proven restored;
the reviewer's goodwill is not what closes the window.

The final pass also answers the **standards lens** in `logs/<stamp>/verdict-standards.json`: one entry per
numbered rule in the branch's own `AGENTS.md` "## Coding standards", each `PASS` with `file:line` or a
`VIOLATION` naming its site. The harness reads that same list from that file rather than keeping its own,
so a rule added to `AGENTS.md` is required by the next run with no change here. A rule unjudged, invented,
or unevidenced stops the run, and so does any `VIOLATION` — the standards lens is not advisory.

The one figure in that report the host does not take on trust is the shotgun count: the reviewer names
the symbols the branch carries through several files, and the host counts the branch's tracked files
that name them (`git grep -l`), keeping its own numbers in `logs/<stamp>/shotgun.json`. Tracked files
only, since an untracked verdict the reviewer just wrote names every symbol it reports and would count
itself. A symbol the branch does not have stops the run; a count of three or more files is reported as
`plumbing`, fewer as `carried`.

A malformed verdict file is always a problem, never an empty pass.

## The tick ledger

Every tick the host writes is recorded in `.sandcastle/logs/<stamp>/ticks.json` — the issue, the position of
each step ticked as it passed, and the position of each acceptance criterion the final pass proved. That record is what makes `sandcastle:drop` able to rewrite exactly
the bytes the run wrote: it re-reads the issue as it stands now, flips those checkboxes back to `- [ ]` — steps and
criteria alike — and says which positions it took back. A run with no record (from before the ledger existed) prints that the issue
is being left as it is, and the drop continues.

## Accept, drop, verdict

- **accept** merges the run branch into whatever branch you are on. It refuses when a
  second `sandcastle/*` branch exists, the run's worktree has uncommitted changes, or the run's
  Android device evidence does not prove what the branch requires — that check is
  `.sandcastle/android_evidence.mts`, asked as `accept.mts --check` **before** the merge, so a
  refusal leaves the branch unmerged. It then files the run's record, removes the worktree and
  deletes the branch. The record copy sits beside the issue
  under `.scratch/sudoku/issues/<number>-<slug>/` — the verdicts, the shotgun count and a README
  naming the branch, its commits, the judged criteria and the concerns not fixed — because the run
  directory is gitignored and would not survive a clone. It is committed on the accepted branch.
- **drop** asks once, then reverts the recorded ticks, removes the worktree and deletes the branch. The
  verdicts and the ledger stay in the log directory as the record of what the run did.
- **verdict** is read-only: it never merges, never deletes, and never touches the issue.

Ticking acceptance criteria is the whole-branch reviewer's call, carried out by the host on its evidence —
the same split as a step. Accepting a run then closes the issue it was aimed at, because the run already
proved its criteria: the number comes from the run's own record (`logs/<stamp>/run.json`, written before any
agent starts), falling back to the ledger for a run older than that record. A run that leaves neither closes
nothing and says so, rather than guessing a number and closing someone else's issue.

## The project seam

The harness is project-neutral. The generic modules — `plan`, `loop`, `verdict`, `standards`, `ledger`,
`resume`, `events`, `report`, `archive`, `android_evidence` — never name this repository: they take a typed
`ProjectConfig` (`project_config.mts`) as a value, built for this repo by `project.mts`. That adapter holds the facts a run
needs: the gate command (`zig build verify`), the standards file and its section, the tracker's readiness
label, the agent model, the prompt and verdict paths, and the docs paths.

`main.mts` owns what only the project can do: the `gh` tracker writes, the bwrap sandbox, `npm install`,
and the agent. `boundary.test.mts` enforces the split: a generic module that names a repo fact, reads a
project file by an ambient path, hard-codes `process.cwd()` or spawns a subprocess fails the suite. Adding
a project fact means filling a `ProjectConfig` field; changing harness policy is an ADR, not a config flag.

## Files

| Path | Role |
|---|---|
| `.sandcastle/main.mts` | Entry: plan, preflight, sandbox and agent configuration, the `gh` tracker, the run |
| `.sandcastle/project.mts` | This repository's facts — gate command, standards file and section, readiness label, agent, paths, docs |
| `.sandcastle/project_config.mts` | The `ProjectConfig` type the generic modules take as a value |
| `.sandcastle/plan.mts` | Reading `## Steps`, the tick and untick, the iteration bound, the plan text |
| `.sandcastle/loop.mts` | The step loop, the tracker write, the whole-branch review |
| `.sandcastle/verdict.mts` | Verdict shapes, their field-by-field validation, and the pass/stop rules |
| `.sandcastle/ledger.mts`, `drop.mts` | The tick record, and the tracker half of a drop |
| `.sandcastle/archive.mts` | The record an accept leaves beside the issue: the verdicts copied and the README that indexes them |
| `.sandcastle/android_evidence.mts` | What an Android-scope branch must prove on a device, and whether a run's evidence proves it |
| `.sandcastle/report.mts`, `report_cli.mts` | Turning verdict files into the readable report, and the command that prints it |
| `.sandcastle/seed-prompt.md`, `seed.mts` | The run's one seed session: what it reads, and the fork every role is handed |
| `.sandcastle/role_prompt.mts` | A role's prompt resolved for a fork: `{{KEY}}` filled, `!`cmd`` blocks run in the sandbox |
| `.sandcastle/{implement,review,final-review}-prompt.md` | What each role is told, as the delta on the seed |
| `.sandcastle/CODING_STANDARDS.md` | Points the agents at the standards' owners |
| `.sandcastle/logs/<stamp>/` | `step-<n>-verdict.json`, `verdict-acs.json`, `verdict-standards.json`, `shotgun.json`, `ticks.json`, `run.json`, `android-evidence.json`, `events.jsonl`, `run.log` |
| `.scratch/sudoku/issues/<number>-<slug>/` | An accepted run's record: the verdict files copied, `shotgun.json`, `android-evidence.json`, and the README naming the branch and its concerns |
| `.sandcastle/logs/sandcastle-<branch>-<role>-step-<n>of<m>.log` | The agents' transcripts, one per session; `npm run sandcastle:logs` reads the newest |
| `.sandcastle/.env` | `GH_TOKEN` for the sandboxed agents (untracked) |
| `.sandcastle/boundary.test.mts` | The seam's test: a generic module may not name a project fact, read one by an ambient path or spawn a process |

`logs/`, `worktrees/`, `.env` and a stray `verdict.json` are gitignored: a run's evidence is local.

## The two shapes a run can take

**A single multi-step issue**: the steps are the issue's own work. Each step's reviewer judges the step
and nothing else; when the last step passes, the whole-branch review judges the issue's acceptance
criteria in `logs/<stamp>/verdict-acs.json` (`PASS` with evidence, or `FAIL`), and the host ticks the
`PASS` ones and leaves the issue open.

**A parent whose steps are sub-issues**: a step's checkbox names a child issue (`- [ ] #125 …`), so the
child is the step. That child's reviewer judges the **child's** criteria and the host ticks them on the
child; the parent's step is ticked once the child's criteria pass. The whole-branch review still runs at
the end, judging only the parent's own end-to-end criteria — often none — so a shape-B run never skips it.
Every tick records the issue it landed on, so a drop takes a child's marks back from the child.

## Watching a run

`npm run sandcastle:status` says where the newest run stands, read from that run's directory alone
(no git, no GitHub): its issue and branch, its phase, which step it is on, how much it has ticked, how
long it has been going, and the last thing it logged. The phase is `live` while the last event is recent,
`stalled` when the run has gone quiet for 90s without finishing, `finished` when it logged its own end or
a stop. An agent session can think for minutes without logging anything, so the loop beats for it: a
`heartbeat` line every 30s for as long as a wait is outstanding, which is what keeps a working run `live`.

`npm run sandcastle:watch` follows the newest run instead of asking once: each event as it lands, then
the phase, and it exits when the run ends (Ctrl-C stops watching, not the run).

Every run keeps two copies of the same log, one line per transition: `logs/<stamp>/events.jsonl` for
programs (`status` reads it) and `logs/<stamp>/run.log` for a person.

## Reading a stopped run

A stopped run leaves its branch and worktree with the verdicts it produced, and says why in `[stop] …`.
The verdict files say what the reviewer saw; the diff is `git diff <base-branch>...<branch>`. The two usual
causes are a step that did not prove itself (no red-on-revert evidence, a gate run that is not the step's
gate, a criterion at risk) and an agent that went off-script (two commits, or a reviewer that wrote).

A run is cut from and accepted into the branch it was started on.

Prompt arguments `SOURCE_BRANCH` and `TARGET_BRANCH` are reserved by sandcastle itself; the harness passes
the run's own base as `BASE_BRANCH` so a review range never depends on the host's checkout.

## Limits worth knowing

- **No issue picking.** `--issue N` is required; the harness never chooses from labels. It does read
  one: an issue without `ready-for-agent` is refused, because the label is triage's word that the work
  is specified.
- **A step retries up to `MAX_RETRIES` (3) times.** A step the reviewer stops on is re-run in the
  same run, handed the reviewer's own words, until it passes or the cap is exhausted; the stop after
  the last retry fails the run out with the last reviewer verdict. Retries reset on resume: a resumed
  run starts the failed step fresh at attempt 1.
- **Ticks outlive a drop before the ledger existed.** A pre-ledger run's ticks cannot be reverted, and the
  drop says so.
- **The gate covers the harness**, via the `sandcastle-test` build step in `zig build verify`; a timing
  budget change goes in `docs/verify-timing.json` when the suites legitimately grow.
