//! WebDriver's remote end (W3C WebDriver 7 to 15): what a session's commands do in a page, on
//! the page's thread. A module of its own (`webdriver_remote`), for the two that run it: a page
//! session of the DevTools server, which src/webdriver's sessions are clients of
//! (src/devtools/domains/crane_webdriver.zig, GitHub #691), and an in-process local end, the
//! runner of the web platform tests.

/// The commands, and a session's part of them.
pub const remote_end = @import("remote_end.zig");
/// The error codes, the timeouts and the forms of the answers.
pub const protocol = @import("protocol.zig");
/// The WebAuthn extension commands, by name.
pub const state_commands = @import("state_commands.zig");
/// The keyboard tables (15.6.2).
pub const keys = @import("keys.zig");
/// WebDriver BiDi's commands (transport-free).
pub const bidi = @import("bidi.zig");
pub const bidi_log = @import("bidi_log.zig");

test {
    _ = protocol;
    _ = keys;
    _ = @import("node_references.zig");
    _ = @import("retrieval.zig");
    _ = @import("input.zig");
    _ = @import("printing.zig");
}
