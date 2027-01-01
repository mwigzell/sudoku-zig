export type GameApi = Awaited<ReturnType<typeof import("./artifacts/glue.js").loadArtifact>>;

/** Core's log severities (`logger.Severity`), in rank order. */
export type LogLevel = "debug" | "info" | "warn" | "err" | "fatal";

export type ExecAction =
  | { action: "fill"; row: number; col: number; digit: number }
  | { action: "clear"; row: number; col: number }
  | { action: "undo" }
  | { action: "redo" }
  | { action: "bookmark" }
  | { action: "rewind" }
  | { action: "quit" }
  | { action: "save_guard" }
  | { action: "solve" }
  | { action: "reset" }
  | { action: "time" }
  | { action: "stopwatch"; state: "pause" | "play" }
  | { action: "hint"; row?: number; col?: number }
  | { action: "navigate"; row?: number; col?: number; direction?: "up" | "down" | "left" | "right"; unit?: "cell" | "box" }
  | { action: "set_config"; field: string; value: boolean | string }
  | { action: "toggle_pencil_mode" }
  | { action: "new"; difficulty?: string }
  | { action: "open"; path?: string }
  | { action: "import" | "paste" }
  | { action: "save" | "save_as" | "export" | "copy" }
  | { action: "help"; focus?: string }
  | { action: "game_info" };

/** A keyboard shortcut: the key, its modifiers, and the control it presses. */
export type Shortcut = {
  /** Lower-case `KeyboardEvent.key`. */
  key: string;
  /** Needs Ctrl (Cmd on Mac). */
  mod?: boolean;
  shift?: boolean;
  /** Selector of the menu item or pad button the key presses. */
  target: string;
};

export type WebSession = ReturnType<typeof import("./flows/session.js").createWebSessionFromStartup>;
/** Menubar item elements resolved from the page shell. */
export type MenuBarControls = ReturnType<typeof import("./menus/menu_bar.js").collectMenuBarControls>;
/** Wired menubar: `sync()` re-applies legend/config enablement and labels; `closeAll()` closes open dropdowns. */
export type MenuBar = ReturnType<typeof import("./menus/menu_bar.js").wireMenuBar>;
/** Core's cell selection as the page sees it: `getSelection()` reads it, `navigateTo()` sends a navigate to core. */
export type BoardSelection = ReturnType<typeof import("./board.js").wireSelection>;
/** File menu items `wireFileMenu` wires; a missing item is skipped. */
export type FileMenuControls = Partial<
  Pick<MenuBarControls, "new" | "open" | "import" | "export" | "save" | "saveAs" | "autoSave" | "gameInfo" | "currentFile" | "stopwatchPause">
>;
/** What each File item's wiring needs: the game and session, the views it refreshes, and the platform's step handlers. */
export type FileMenuWiring = {
  game: GameApi;
  boardEl: HTMLElement;
  statusEl: HTMLElement;
  session: WebSession;
  menuBar: MenuBar;
  createElement?: (tag: string) => HTMLElement;
  onViewRefresh?: () => void;
  steps: FlowHandlers;
};
/** The two Clipboard methods the page uses; tests and hosts may supply just these. */
export type ClipboardLike = Pick<Clipboard, "readText" | "writeText">;

/** What a platform's step handlers are built with; unset hooks take the browser's. */
export type StepsOptions = {
  win?: typeof globalThis;
  doc?: Document;
  fetchFn?: typeof fetch;
  statusEl?: HTMLElement | null;
  promptDialog?: PromptDialog | null;
  generatingModal?: GeneratingModal;
  genWorker?: GenWorker;
  clipboard?: ClipboardLike;
  download?: (bytes: Uint8Array, filename: string) => unknown;
  pick?: (options?: Parameters<typeof import("./files.js").pickBytes>[1]) => Promise<PickResult>;
  exportText?: (bytes: Uint8Array, name: string) => ReturnType<typeof import("./files.js").persistPuzzleText>;
  /** Where Save and autosave write; see `SaveStore`. */
  store?: SaveStore;
  /** Read the player's file once for the Open or Import step; each platform has its own picker. */
  readFile?: (kind: ReadFileKind, path?: string | null) => Promise<PickResult>;
  /** Read the file the platform holds as current; null when it has none, so Restore uses the host's copy. */
  readCurrent?: () => Promise<PickResult | null>;
  /** Show the Help viewer on its contents, with this Help entry listed first when there is one. */
  showHelp?: (focus: string | null) => void;
};
/** Which write a store sees: a Save or an autosave. */
export type SaveKind = "save" | "autosave";
/** Where Save and autosave go on a platform: `fileExists` backs the replace question; `writeUserFile`, when present, writes the player's file before the host copy; `folder` tells the host which folder the file sits in. */
export type SaveStore = {
  folder: Folder;
  fileExists: (kind: SaveKind, write: GameWrite) => boolean | Promise<boolean>;
  writeUserFile?: (kind: SaveKind, bytes: Uint8Array, write: GameWrite) => Promise<WriteResult>;
  /** The Save As step: where the player's chosen file is written. */
  saveAs: FlowHandlers["saveAs"];
};
/** Which player's file a `readFile` hook reads: a saved game (Open) or a puzzle text (Import). */
export type ReadFileKind = "open" | "import";
/** `StepsOptions` with every hook resolved, as the handlers use it. */
export type StepContext = Required<Omit<StepsOptions, "generatingModal" | "genWorker" | "readCurrent" | "readFile" | "store" | "pick" | "download">> & {
  store: SaveStore;
  readFile: NonNullable<StepsOptions["readFile"]>;
  readCurrent?: StepsOptions["readCurrent"];
  game: GameApi;
  session: WebSession;
  generatingModal?: GeneratingModal;
  genWorker?: GenWorker;
};
export type GeneratingModal = ReturnType<typeof import("./dialogs/generating.js").wireGeneratingModal>;
/** Core's `prompt_message` step: `default` is the rightmost button; `dismiss` is what dismissing answers, or null when it does nothing. */
export type PromptStep = {
  step: "prompt_message";
  type: "information" | "warning" | "error";
  title: string;
  text: string;
  buttons: string[];
  default: number;
  dismiss: number | null;
  /** A shape per button (SVG path, 24 x 24 box; "" for none), drawn in place of the label. */
  icons?: string[];
  /** True when core's text changes while the dialog is open; the page reads it again (`getDialogText`). */
  live?: true;
};

/** What the prompt dialog shows: a prompt step without its tag, so Game Info (its own step) uses the same dialog. */
export type PromptContent = Omit<PromptStep, "step">;
/** Core's `generated_ready` step: the enabled buttons by label, and the answer index core takes for Cancel, Retry and Continue. */
export type GeneratedReadyStep = {
  step: "generated_ready";
  enabled: string[];
  cancel: number;
  retry: number;
  continue: number;
};
/** The button the player pressed on the Generating dialog once a puzzle was ready. */
export type GeneratedChoice = "cancel" | "retry" | "continue";
/** The shared prompt dialog; `show` resolves with the index of the button pressed. */
export type PromptDialog = {
  show: (step: PromptContent) => Promise<number>;
  dismiss: () => void;
};
export type PromptDialogElements = {
  el: HTMLElement;
  badgeEl: HTMLElement;
  titleEl: HTMLElement;
  textEl: HTMLElement;
  buttonsEl: HTMLElement;
  doc: Document;
  /** Core's answer for the open dialog's text (`game.getDialogText`); absent where nothing is live. */
  readText?: () => { text: string } | null;
};
export type GenWorker =
  | {
      workerUrl: string;
      wasmBytes: Uint8Array;
      WorkerCtor?: typeof Worker;
      fetchFn?: typeof fetch;
    }
  | undefined;

/** `flowStart` payload: which core flow to run. */
export type FlowStart =
  | { flow: "startup"; path?: string; target?: SaveHandle | null };

/** Generating dialog text from core (`getGenText`): title, overall state and the carving method's label. */
export type GenText = { title: string; busy: string; done: string; cancelling: string; fast_strip: string; dig_hole: string };

/** A cell of the board, as core reports it. */
export type CellCoord = { row: number; col: number };

/** Board snapshot as wasm `getSnapshot` and `show_game` report it. */
export type GameSnapshot = {
  /** The game's file as core words it: its base name, or core's word for a game with none. */
  file_label: string;
  /** Per cell; `marks` are exactly the marks core draws there (bit `k` = digit `k + 1`), already 0 for a cell that draws none. */
  cells: Array<SnapshotCell>;
  /** The Pencil switch, read by the pad's Pencil button: core's `is_pencil`, not the Auto Pencil setting. */
  is_pencil: boolean;
  /** Digits with nothing left to place, core's `complete_digits` (bit `k` = digit `k + 1`); the pad greys their keys. */
  complete_digits: number;
  /** Core's selected cell, or null. */
  selected: CellCoord | null;
  /** The fill that killed the board while the Solvability Warning shows, or null. */
  dead_cell: CellCoord | null;
  /** Cell indices (`row * 9 + col`) Show Region shades around the selected cell; null when none are shaded. */
  region: number[] | null;
  /** The Config as core holds it. */
  config: Config;
  /** The stopwatch as of this snapshot. */
  stopwatch: StopwatchView;
  /** The commands this game state offers, one flag per wire name; the menus and pad enable from it. */
  legend: Record<string, boolean>;
};

/** Core's stopwatch, as `getStopwatch` and the snapshot report it; the page draws `label` and `time` as given. */
export type StopwatchView = {
  elapsed_ms: number;
  phase: "stopped" | "running" | "paused";
  /** `mm:ss`, or `h:mm:ss` from one hour. */
  time: string;
  /** The time in brackets, as the menubar shows it; empty when no game is playing. */
  label: string;
  /** Core's Pause shape (an SVG path in a 24 x 24 box) for the button that pauses the stopwatch. */
  pause_icon: string;
  /** Core's name for that button: its label and tooltip. */
  pause_label: string;
};

/** One cell of the board snapshot: one cell of core's `GameSnapshot`. */
export type SnapshotCell = {
  value: number;
  given: boolean;
  conflict: boolean;
  clearable: boolean;
  fillable: boolean;
  marks: number;
  /** Core's Hilight Digit rule: the cell holds the hilighted digit. */
  hilight: boolean;
  /** Core's spoken text for the cell: position, value, each state that applies, and candidates when marks show. */
  label: string;
};

/** The Config as core writes it to `config.json`: one entry per config table row, on/off as a boolean, a choice by name. */
export type Config = Record<string, boolean | string>;

/** One choice of a config table row: the name `config.json` stores and the label the player sees. */
export type ConfigChoice = { name: string; label: string };

/** What core says a row looks like: label (also the tooltip), icon, accessible name and Help entry id; null when absent. */
/** An icon from core: id, and its shapes as SVG elements for a 24x24 viewBox. */
export type Icon = { id: string; shapes: string };
export type Face = { label: string; icon: Icon | null; aria: string | null; help: string | null };

/** One saved Config field: its name, its face, and its choices (null for an on/off field). */
export type ConfigRow = Face & { field: string; choices: ConfigChoice[] | null };

/** One command row: its tag (`menu` for the terminal's Menu word; the key of a menu-only entry), the word typed for
 * it (null when nobody types it), and its face. */
export type CommandRow = Face & { tag: string; typed: string | null };

/** Core's command table (`getCommandTable`): one row per command. */
export type CommandTable = { rows: CommandRow[] };

/** One step in core's handler interface: the step on the wire, the handler method that carries it out, what the method
 * receives (`arg`) and the input its result answers with (`answer`). */
export type StepTableEntry = {
  step: string;
  method: keyof FlowHandlers;
  arg: "game_write" | "file_name" | "path" | "optional_path" | "step" | "difficulty" | "forget" | "config" | "text" | "none";
  answer: "wrote" | "read" | "pressed" | "ack" | "default_target" | "generated" | "forgot" | "persisted" | "copied" | "end";
};

/** Core's step table (`getStepTable`): the steps its handler interface covers. */
export type StepTable = { steps: StepTableEntry[] };

/** Core's config table (`getConfigTable`): the words for on and off, then the rows in Settings order. */
export type ConfigTable = { on: string; off: string; rows: ConfigRow[] };

/** File → Settings: the dialog, the box core's rows are generated into, and its Close button. */
export type SettingsModal = {
  el: HTMLElement | null;
  fieldsEl: HTMLElement;
  dismissEl: HTMLElement | null;
};

/** The serving host's build facts (`/build-info.json`), separate from the Config. */
export type HostBuildInfo = {
  debug_build: boolean;
};

/** A game write step: the file to write as core holds it, and whether a file already there may be replaced. */
export type GameWrite = { target: SaveHandle; replace: boolean };

/** One core step (wasm `flowStart` / `flowNext` result). */
export type FlowStep =
  | { step: "resolve_default_target" | "copy_puzzle" | "paste_puzzle" }
  | { step: "show_help"; focus: string | null }
  | (PromptContent & { step: "show_game_info" })
  | ({ step: "save" | "save_as" | "autosave" } & GameWrite)
  | { step: "export_puzzle"; name: string }
  | PromptStep
  | { step: "restore"; path: string }
  | { step: "open" | "import_puzzle"; path: string | null }
  | {
      step: "show_game";
      text: string | null;
      snapshot: GameSnapshot;
      cell?: { row: number; col: number };
      loaded?: true;
      /** Present when `text` is the durable line core left standing: the page keeps the bar as it is. */
      status_life?: "preserve";
    }
  | { step: "generate_game"; difficulty: string }
  | GeneratedReadyStep
  | { step: "forget_locator"; path: string; delete: boolean }
  | { step: "persist_config"; config: Config }
  | { step: "show_status"; text: string }
  | { step: "done" }
  | { ok: false; error: string; step?: undefined };

/** The step core sends when it shows a game: the snapshot every redraw (`onShown`) reads. */
export type ShowGameStep = Extract<FlowStep, { step: "show_game" }>;

/** The folder the page asks the host to write a file into: the visible `default` folder, or the hidden `data_dir`. */
export type Folder = "default" | "data_dir";

/** Core's `SaveHandle` on the wire: the file's locator, whether the platform built it as its own default file,
 * and the scheme that reaches the file (`media_store` carries the Uri). */
export type SaveHandle =
  | { locator: string; is_default: boolean; scheme: "path" }
  | { locator: string; is_default: boolean; scheme: "media_store"; uri: string };

/** Platform result of a write step; `exists` means a fixed file is there and was left alone,
 * `writtenNotCurrent` that the bytes landed but
 * the settings store refused to name them the current file (core words that outcome). */
export type WriteResult =
  | { ok: true; name?: string; target?: SaveHandle }
  | {
      ok: false;
      exists?: boolean;
      cancelled?: boolean;
      writtenNotCurrent?: RefusalKind;
      error?: string;
    };

/** Where a read came from, as core's `ReadSource` on the wire: a file the session adopts, a file only named
 * (core labels the game and the current file stays), or bytes with no file behind them. */
export type ReadSource =
  | { kind: "adopted"; target: SaveHandle }
  | { kind: "named"; name: string }
  | { kind: "unlabelled" };

/** Platform result of a reading step (`restore`, `open`, `import_puzzle`, `paste_puzzle`). */
export type PickResult =
  | { ok: true; bytes: Uint8Array; source: ReadSource }
  | { ok: false; cancelled?: boolean; error?: string };

/** Platform result of a `persist_config` or `copy_puzzle` step. */
export type PersistResult = { ok: true } | { ok: false; error?: string };

/** The refusal kind the host named, carried to core verbatim: judging which kinds exist is core's job
 * (the wasm boundary), so the page holds the value as an opaque string. */
export type RefusalKind = string;

/** Platform result of a `/current-file` pointer write or forget. `hostSaid` is the host's own refusal
 * sentence, in the body of a refused write, so the page can show what the host said instead of wording it;
 * `reason` is the refusal kind the host named, handed back to core for either arm. */
export type PointerWriteResult =
  | { ok: true; is_default?: boolean }
  | { ok: false; error: string; hostSaid?: string; reason?: RefusalKind | null };

/** Platform result of a `generate_game` step. */
export type GenerateResult = { ok: true; line: string } | { ok: false; cancelled?: boolean; error?: string };


/** The platform's handler for each step, used by every flow; handlers report facts and never decide what happens next. */
export type FlowHandlers = {
  resolveDefaultTarget: () => SaveHandle | Promise<SaveHandle>;
  promptMessage: (step: PromptStep) => number | Promise<number>;
  save: (target: GameWrite) => WriteResult | Promise<WriteResult>;
  saveAs: (target: GameWrite) => WriteResult | Promise<WriteResult>;
  autosave: (target: GameWrite) => WriteResult | Promise<WriteResult>;
  exportPuzzle: (name: string) => WriteResult | Promise<WriteResult>;
  copyPuzzle: () => PersistResult | Promise<PersistResult>;
  pastePuzzle: () => PickResult | Promise<PickResult>;
  restore: (path: string) => PickResult | Promise<PickResult>;
  open: (path: string | null) => PickResult | Promise<PickResult>;
  importPuzzle: (path: string | null) => PickResult | Promise<PickResult>;
  showGame: (step: ShowGameStep) => void | Promise<void>;
  generateGame: (difficulty: string) => GenerateResult | Promise<GenerateResult>;
  generatedReady: (step: GeneratedReadyStep) => number | Promise<number>;
  forgetLocator: (forget: { path: string; delete: boolean }) => PointerWriteResult | void | Promise<PointerWriteResult | void>;
  persistConfig: (config: Config) => PersistResult | Promise<PersistResult>;
  showHelp: (step: Extract<FlowStep, { step: "show_help" }>) => void;
  showGameInfo: (step: Extract<FlowStep, { step: "show_game_info" }>) => number | Promise<number>;
  showStatus: (text: string) => void;
};

/** How a flow ended. */
export type FlowOutcome = { kind: "show_status"; text: string } | { kind: "done" };

/** What an Android bridge save or open reports; `taken` means this install may not write the file (an earlier
 * install created it, or its permission is gone). */
export type AndroidBridgeResult =
  | { ok: true; name?: string; base64?: string; target?: SaveHandle }
  | { ok: false; cancelled?: boolean; reason?: "cancelled" | "taken"; name?: string; error?: string };

/** Android WebView file bridge (`android_bridge.js` over the Java `__SudokuAndroidBridge`); absent elsewhere. */
export type AndroidFileBridge = {
  /** Write the file `target` (core's) names, else a new file the player names. */
  save: (base64: string, suggestedName: string, target: SaveHandle | null) => AndroidBridgeResult;
  /** Write a new file the player names; the picker starts beside `target`'s file. */
  saveAs: (base64: string, suggestedName: string, target: SaveHandle | null) => AndroidBridgeResult;
  /** Write the file `target` names, or the default visible file when it names none. */
  autosave: (base64: string, suggestedName: string, target: SaveHandle | null) => AndroidBridgeResult;
  /** Whether the file `target` names is still there; false when it names none or it was deleted. */
  targetFileExists: (target: SaveHandle) => boolean;
  /** Whether this install's default visible file is there (another install's file answers taken on write instead). */
  defaultFileExists: (suggestedName: string) => boolean;
  /** Pick an existing file and write to it. */
  reclaimFile: (base64: string) => AndroidBridgeResult;
  /** Pick a saved game and read it; the picker starts beside `target`'s file. */
  open: (target: SaveHandle | null) => AndroidBridgeResult;
  /** The file another app handed over, once: its Uri as text, or "" when none is waiting. */
  takeIncomingFile: () => string;
  /** The system clipboard's text, or "" when it holds none; the WebView refuses the page's own read. */
  readClipboard: () => string;
  /** The text another app shared, once, or "" when none is waiting. */
  takeIncomingText: () => string;
  /** Read the file `uri` names, reporting its name and bytes and binding nothing. */
  openIncoming: (uri: string) => AndroidBridgeResult;
  /** Pick a puzzle text file and read it; the bound file is unchanged. */
  importPuzzle: () => AndroidBridgeResult;
  /** Write the puzzle to a new text file the player names; the bound file is unchanged. */
  exportPuzzle: (base64: string, suggestedName: string) => AndroidBridgeResult;
  /** Read the file `target` names, for restore; `ok: false` when it names none or it cannot be read. */
  readCurrentFile?: (target: SaveHandle | null) => AndroidBridgeResult | Promise<AndroidBridgeResult>;
  setSystemBars: (themeName: string) => void;
  /** Hide or show the status and navigation bars; the player can still swipe them in briefly. */
  setSystemBarsHidden: (hidden: boolean) => void;
  notifyWebBootReady: () => void;
  /** The app's boot failure sentence; the page shows it instead of the browser's. */
  bootFailedText: () => string;
};

/** One extra Help row a platform lists: `id` names its button, `label` is the platform's own text, `onClick` runs its action. */
export type PlatformMenuRow = { id: string; label: string; onClick: () => void };

/** The Java `__SudokuAndroidBridge` the WebView injects: every method takes and returns plain strings
 * (or a boolean/void), which `android_bridge.js` turns into `AndroidFileBridge`. */
export type NativeAndroidBridge = Record<string, (...args: (string | boolean)[]) => string | boolean | void>;

declare global {
  interface Window {
    __SudokuAndroidBridge?: NativeAndroidBridge;
    AndroidFileBridge?: AndroidFileBridge;
    /** File System Access API: Chromium only, absent from the DOM lib. */
    showOpenFilePicker?: (options?: unknown) => Promise<FileSystemFileHandle[]>;
  }
  /** Android's Back: presses the open dialog's dismiss button or closes the open menu; true when it did. */
  var __sudokuBack: (() => boolean) | undefined;
  /** Runs core's `save_guard` flow; resolves when it ends. Set by the app on Android once it holds the game. */
  var __sudokuSaveGuard: (() => Promise<unknown>) | undefined;
  /** Android's: stop the page's one-second beat while the app is off screen. */
  var __sudokuIdle: (() => void) | undefined;
  /** Android's: start the beat again on return, redrawing at once. */
  var __sudokuWake: (() => void) | undefined;
  /** Android's: open the file another app handed over, if one is waiting. */
  var __sudokuIncoming: (() => Promise<unknown>) | undefined;
  /** Extra Help rows the platform lists before the shell builds its menu; absent on web. */
  var platformMenuRows: PlatformMenuRow[] | undefined;
}

declare global {
  /** Globals the page and Android host put on `globalThis`; each is absent where its host does not set it. */
  var AndroidFileBridge: AndroidFileBridge | undefined;
  var __SudokuAndroidBridge: NativeAndroidBridge | undefined;
  var __hideSudokuBootSplash: (() => unknown) | undefined;
  var __sudokuSignalAndroidBootReady: (() => void) | undefined;
  var __sudokuShowBootFailure: (() => void) | undefined;
}

/** A caught value read for `.message` / `.name`: any thrown value may carry them, none is guaranteed to. */
export type ErrorLike = { message?: string; name?: string } | null | undefined;

/** Which carving method a generation is running; "" before the first progress event. */
export type GenMethod = "" | "fast_strip" | "dig_hole";

/** The generating dialog's progress rows: the text per slot and the running carving method. */
export type GenProgressRowState = { rows: string[]; method: GenMethod };

/** Makes a DOM element by tag name. */
export type CreateElement = (tag: string) => HTMLElement;

/** Core's generation progress event: wire phase and core's text. */
export type GenProgressFn = (phase: number, text: string) => void;

/** Holder the generate task fills with its cancel function; the dialog's Cancel button calls it. */
export type CancelRef = { fn: (() => void) | null };

/** Help → About: the dialog and the elements core's About text fills. */
export type AboutModal = {
  el: HTMLElement;
  titleEl: HTMLElement;
  summaryEl: HTMLElement;
  copyrightEl: HTMLElement;
};

/** Core's About metadata (`getAbout`); every field may be absent. */
export type AboutInfo = {
  name?: string;
  version?: string;
  commit?: string;
  summary?: string;
  build_date?: string;
  copyright?: string;
  licence?: string;
};

/** Front ends that run the web shell; the name core's `setFrontEnd` expects. */
export type FrontEndName = "web" | "android";

/** One Help entry in core's contents (`getHelpContents`). */
export type HelpEntryRef = { id: string; title: string };

/** One Help section in core's contents. */
export type HelpSection = { id: string; title: string; entries: HelpEntryRef[] };

/** Core's Help contents: the sections the Help menu lists. */
export type HelpContents = { focus: HelpEntryRef | null; sections: HelpSection[] };

/** One Help entry (`getHelpEntry`): core's rendered HTML, or `ok: false` for an unknown id. */
export type HelpEntry = { ok: boolean; id?: string; title?: string; html?: string; error?: string };

/** The Help viewer's page elements; `help_viewer.js` draws core's contents and entries into them. */
export type HelpViewer = {
  el: HTMLElement;
  titleEl: HTMLElement;
  tocEl: HTMLElement;
  bodyEl: HTMLElement;
  contentsBtn: HTMLButtonElement;
  closeBtn: HTMLButtonElement;
};

declare global {
  /** File System Access API save picker: Chromium only, absent from the DOM lib. */
  var showSaveFilePicker:
    | ((options?: unknown) => Promise<FileSystemFileHandle>)
    | undefined;
}
