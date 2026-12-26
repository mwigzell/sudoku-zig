# Step handler

How a platform carries out the steps a core flow issues. A **step** is one thing a flow asks of the platform (`docs/flow-steps.md`); the **step handler** is the interface every platform implements to carry them out; the **step table** is core's one list of steps that drives it. The terms are in `CONTEXT.md`. The code is `src/core/flow/step_handler.zig`.

## Shape: a visitor over steps

`Step` (`src/core/flow/step.zig`) is the element. Each operation over steps is a visitor with one method per step:

| Visitor | Where | Does |
|---|---|---|
| handler | native `NativeSteps` (`src/native/shell/shell.zig`); web and Android handlers (`src/wasm/flows/steps.js`, `web_steps.js`, `android_steps.js`) | carries the step out, returns its result |
| describer | native `StepDescriber` (`src/test/parity/native.zig`); web `STEP_DESCRIBERS` (`src/wasm/flows/parity.test.mjs`) | writes what the step carries into the parity transcript |
| encoder | `writeStepJson` (`src/wasm/boundary.zig`) | writes the step's payload for the page |

The engine that walks the steps (`runFlow` on native, `step_runner.js` on the page, `dispatch`) names no step. It looks the step up in the table and calls the method the row names.

## The step table: `METHODS`

`METHODS` is a comptime array of `StepMethod`, one row per `Step` tag. It drives the compile-time checks, `dispatch`, `describe` and the JSON core serves to the page.

| Field | Meaning |
|---|---|
| `step` | the `Step` tag; also the step's name on the wire |
| `name` | the handler method, in camelCase; the page's handler uses the same name, and the describer is `describe` plus the name (`describeSaveAs`) |
| `arg` | what the method receives (`Arg`) |
| `answer` | how its result answers core (`Answer`) |

Example: `{ .step = "save_as", .name = "saveAs", .arg = .game_write, .answer = .wrote }` means `handler.saveAs(write)` returns a `Wrote`, and core receives it as `Input.wrote`.

### `Arg` kinds

| `arg` | Method receives | Steps |
|---|---|---|
| `game_write` | the step's `GameWrite` | `save`, `save_as`, `autosave` |
| `file_name` | the file name | `export_puzzle` |
| `path` | the path | `restore` |
| `optional_path` | the path, or null when the player chooses | `open`, `import_puzzle` |
| `step` | the step's payload (the page: the step object) | `prompt_message`, `generated_ready`, `show_game`, `show_help`, `show_game_info` |
| `difficulty` | the difficulty | `generate_game` |
| `forget` | the file to forget and whether to delete it | `forget_locator` |
| `config` | the Config | `persist_config` |
| `text` | the status sentence | `show_status` |
| `none` | nothing | `paste_puzzle`, `resolve_default_target`, `copy_puzzle`, `done` |

In Zig every kind except `game_write`, `file_name`, `path`, `optional_path` and `none` passes the step's own payload type; the kind names how the page unpacks it from the step object.

### `Answer` kinds

| `answer` | Result type | Becomes | Steps |
|---|---|---|---|
| `wrote` | `Wrote` | `Input.wrote` | `save`, `save_as`, `autosave`, `export_puzzle` |
| `read` | `Read` | `Input.read` | `restore`, `open`, `import_puzzle`, `paste_puzzle` |
| `pressed` | `usize`, the button index | `Input.pressed` | `prompt_message`, `generated_ready` |
| `ack` | nothing | `Input.ack` | `show_game`, `show_help`, `show_game_info` |
| `default_target` | `SaveHandle` | `Input.default_target` | `resolve_default_target` |
| `generated` | `Generated` | `Input.generated` | `generate_game` |
| `forgot` | `Forgot` | `Input.forgot` | `forget_locator` |
| `persisted` | `Outcome` | `Input.persisted` | `persist_config` |
| `copied` | `Outcome` | `Input.copied` | `copy_puzzle` |
| `end` | none | none: the step ends the flow | `show_status`, `done` |

A step with answer `end` has no handler method that must exist. `dispatch` answers null for it and the runner reports it as the flow's outcome. It still has a describer.

## Native

`NativeSteps` declares `pub const Error` and one method per row whose answer is not `end`. `dispatch(NativeSteps, &steps, step)` checks that at compile time (`requireHandler`): a missing or misshapen method fails the build naming the handler and the method. `runFlow` calls `dispatch`, tells the step observer, and gives the `Input` to the flow. A null answer ends the flow.

## Page: web and Android

1. **Serving.** `boundary.writeStepTableJson` writes every `METHODS` row as `{step, method, arg, answer}`. `entry_wasm.zig` exports it as `getStepTable` (also named in `build.zig`), and `glue.js` wraps it as `game.getStepTable()`.
2. **Registering.** `step_table.register(game, handlers, platform, vocabulary)` runs once at boot (`app_wire.js`). It throws, naming the platform and each item, if an `arg` or `answer` kind is not in the runner's `VOCABULARY`, or a non-`end` row's method is not a function on the handlers.
3. **Running.** `step_runner.js` finds the row with `entryFor`. `TABLE_ARGS[arg]` builds the argument list, the handler method is called (a throw is turned into a failed result for the answer kinds that report an outcome), and `TABLE_ANSWERS[answer]` turns the result into the input for `flowNext`. An `end` row goes to `endFlow`, which calls the method if the platform has one (`showStatus`) and returns `{ kind: <step> }`.

`TABLE_ARGS` and `TABLE_ANSWERS` are the page's side of `Arg` and `Answer`: their keys are the vocabulary. The kind names are strings in the JSON, so the check is at boot, not at compile time.

Web and Android share one handler set, `sharedSteps(ctx)`, which returns every `FlowHandlers` method. A platform supplies only I/O hooks on the context: `store` (Save, autosave, Save As), `readFile` (Open, Import), `readCurrent` (Restore's first source, optional) and `exportText` (Export). The context has no browser default for these, so a platform that omits one fails on first use. A step a platform never receives answers failed with a reason for the log.

## Describers

A parity recorder implements the second interface: `describeX(event, arg)` per row, filling the transcript event with what the step carries, in the transcript's terms. A step that carries nothing the transcript compares has an empty method. `describe` (Zig) and `describerName` (JS) route a step to its method the way `dispatch` does. The native and web recorders are independent; neither takes its description from core.

## Adding a step

1. **Declare it.** Add the tag to `Step` (`step.zig`) and a row to `METHODS`, choosing `arg` and `answer` from the tables above. A kind that fits none is a new `Arg` or `Answer` kind: add it to the enums, `AnswerType`/`MethodFn`, `TABLE_ARGS`/`TABLE_ANSWERS` and `types.d.ts`.
2. **Encode it.** Add its arm to `writeStepJson` (`boundary.zig`); the build fails until you do.
3. **Handle it.** Add the method to `NativeSteps`, and to `sharedSteps` (`steps.js`); when only the I/O differs, add or extend a hook. The build, or registration at boot, names the missing one.
4. **Describe it.** Add `describeX` to both parity recorders; add the method to the fakes in `step_handler.zig`.
5. **Type it.** Add the step to `FlowStep` and the method to `FlowHandlers` in `types.d.ts`.
6. **Issue it.** A flow issues the step and a parity scenario covers it; parity fails for a step nothing issues.

Removing a step is the same list in reverse. The engine is not edited.
