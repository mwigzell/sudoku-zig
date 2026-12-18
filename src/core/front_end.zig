// Which front end is running. The native `-r` flag chooses among the terminal ones, and web and
// Android register themselves; a choice the running binary cannot serve is a reported error.

/// A front end's identity: selects its Help content and, on native, its renderer.
pub const FrontEnd = enum { ansi, ascii, tui, web, android };
