//! The questions the terminal asks in place of a file picker; web and Android show the platform's own.
//! Core owns the words so every text-asking front end says the same thing.

/// Asked when Open's step arrives without a file name.
pub const OPEN_PROMPT = "Open file: ";

/// Asked when Import's step arrives without a file name.
pub const IMPORT_PROMPT = "Import file: ";

/// Asked when Save As's step arrives; an empty answer cancels, and Save re-saves the current file.
pub const SAVE_AS_PROMPT = "Save as: ";

/// Asked when Export's step arrives; an empty answer cancels.
pub const EXPORT_PROMPT = "Export file: ";
