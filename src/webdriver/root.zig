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
//! A session is a client of a browser's DevTools server (session.zig), wherever
//! that browser is (browser.zig): nothing of one is in this module, which is all
//! that crane-webdriver has (GitHub #2610). The commands that run in a page are the
//! remote end's, a module of its own in the browser (remote.zig): a page session of that
//! server runs them, and an in-process local end - the WPT runner - calls them
//! directly. WebDriver BiDi's commands (bidi.zig) have no transport yet (GH #297).
//!
//! ## Usage
//!
//! ```zig
//! const crane: child.Options = .{};
//! var server: Server = .init(allocator, .{}, crane.starter());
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
/// What a session has of its browser, and who starts one.
pub const Browser = @import("browser.zig").Browser;
pub const Link = @import("browser.zig").Link;
pub const Starter = @import("browser.zig").Starter;
pub const Why = @import("browser.zig").Why;
/// A browser for each session that is a program of its own. Not where no second process may be started.
pub const child = if (@import("platform").capabilities.page_processes == .unsupported or @import("platform").capabilities.devtools_transport == .unsupported) struct {} else @import("child.zig");
pub const Wanted = @import("capabilities.zig").Wanted;
/// What the two ends say to each other, and how a client of the DevTools protocol reads an answer's id and a window's: for who drives a browser without a
/// session of WebDriver's (the runner of the web tests, GitHub #2040).
pub const wire = @import("webdriver_wire");
pub const responseId = @import("devtools_client").client.responseId;
pub const parseFrameId = @import("devtools_client").ids.parseFrameId;
pub const protocol = wire.protocol;
/// Crane's version, build.zig.zon's: New Session's browserVersion.
pub const crane_version = @import("build_options").crane_version;
pub const commands = @import("commands.zig");

test {
    _ = @import("server.zig");
    _ = @import("session.zig");
    _ = @import("commands.zig");
    _ = @import("capabilities.zig");
    _ = @import("browser.zig");
    // (By its path: a build that starts no other program has no `child`, and what its tests ask starts none. GitHub #2641.)
    _ = @import("child.zig");
}
