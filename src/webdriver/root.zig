//! WebDriver Server Implementation
//!
//! Implements the W3C WebDriver protocol to allow external tools like wptrunner
//! to control the Crane browser.
//!
//! ## Supported Endpoints
//!
//! | Method | Path (after /session/{id}) | Command |
//! |--------|------|---------|
//! | GET | /status (no session) | Server status |
//! | POST | /session (no session) | New session |
//! | DELETE | | Delete session |
//! | POST, GET | /url | Navigate To, Get Current URL |
//! | POST | /back, /forward, /refresh | Back, Forward, Refresh |
//! | GET | /title | Get Title |
//! | GET, POST, DELETE | /window | Get Window Handle, Switch To Window, Close Window |
//! | GET | /window/handles | Get Window Handles |
//! | POST | /window/new | New Window |
//! | POST | /frame, /frame/parent | Switch To Frame, Switch To Parent Frame |
//! | GET, POST | /window/rect | Get Window Rect, Set Window Rect |
//! | POST | /window/minimize | Minimize Window |
//! | GET | /screenshot, /element/{id}/screenshot | Take Screenshot, Take Element Screenshot |
//! | POST | /element, /elements | Find Element(s) |
//! | GET | /element/active | Get Active Element |
//! | POST | /element/{id}/element(s) | Find Element(s) From Element |
//! | GET | /element/{id}/shadow | Get Element Shadow Root |
//! | POST | /shadow/{id}/element(s) | Find Element(s) From Shadow Root |
//! | GET | /element/{id}/computedrole, /computedlabel | Get Computed Role, Label |
//! | POST | /element/{id}/click | Element Click |
//! | POST | /element/{id}/value | Element Send Keys |
//! | POST | /execute/sync, /execute/async | Execute (Async) Script |
//! | GET, DELETE | /cookie | Get All Cookies, Delete All Cookies |
//! | GET | /cookie/{name} | Get Named Cookie |
//! | POST, DELETE | /actions | Perform Actions, Release Actions |
//! | POST, GET | /timeouts | Set Timeouts, Get Timeouts |
//! | POST, GET | /alert/... | the user prompt commands |
//! | POST | /permissions | Set Permission (Permissions B.1.1) |
//! | POST, GET | /privacy | Set and Get Global Privacy Control (GPC 8) |
//! | ... | /webauthn/authenticator/... | the WebAuthn extension commands |
//!
//! A session is a DevTools server with the session's pages, and a client of it
//! (session.zig). The commands that run in a page are the remote end's, a
//! module of its own (remote.zig): a page session of that server runs them, and
//! an in-process local end - the WPT runner - calls them directly. WebDriver
//! BiDi's commands (bidi.zig) have no transport yet (GH #297).
//!
//! ## Usage
//!
//! ```zig
//! var server = try WebDriverServer.init(allocator, 9515);
//! defer server.deinit();
//! try server.run(); // Blocks until shutdown
//! ```
//!
//! ## References
//!
//! - W3C WebDriver Spec: https://w3c.github.io/webdriver/
//! - Servo WebDriver: https://book.servo.org/architecture/servodriver.html

pub const Server = @import("server.zig").Server;
pub const Config = @import("server.zig").Config;
pub const Session = @import("session.zig").Session;
pub const SessionManager = @import("session.zig").SessionManager;
pub const protocol = remote.protocol;
/// Crane's version, build.zig.zon's: New Session's browserVersion.
pub const crane_version = @import("build_options").crane_version;
pub const commands = @import("commands.zig");
const remote = @import("webdriver_remote");
/// The remote end steps on the Browser's thread, transport-free: what an
/// HTTP session and an in-process local end (the WPT runner) both run.
pub const remote_end = remote.remote_end;
pub const RemoteEnd = remote_end.RemoteEnd;
/// WebDriver's keyboard tables (15.6.2).
pub const keys = remote.keys;
/// WebDriver BiDi's commands (transport-free).
pub const bidi = remote.bidi;
pub const bidi_log = remote.bidi_log;

test {
    _ = @import("server.zig");
    _ = @import("session.zig");
    _ = @import("commands.zig");
    _ = @import("capabilities.zig");
}
