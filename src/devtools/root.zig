//! The Chrome DevTools Protocol remote end (CDP part 1; the design is
//! tmp/plans/cdp-part1-design.md, the handler interface README.md).
//!
//! Compiled only with `-Dcdp=true` (the default); `-Dcdp=false` makes this
//! module's root unavailable.zig instead. It is a client of the host API
//! (BrowserHost, the Browser's tabs and host events) and of the platform's
//! devtools_transport capability; it names no impl and holds no engine
//! types - V8's inspector is reached through the engine protocol.

const std = @import("std");

/// Whether this build has the Chrome DevTools Protocol remote end.
pub const enabled = true;

/// What a request for CDP answers in a build without it (unavailable.zig).
pub const unavailable_message = "this Crane was built without CDP support (-Dcdp=false)";

/// The generated protocol types (tools/devtools_protocol_gen.zig).
pub const protocol = @import("protocol/root.zig");

pub const ids = @import("ids.zig");
/// A client of this protocol (client_side.zig has both for a program without a browser).
pub const client = @import("client.zig");
pub const json_rpc = @import("json_rpc.zig");
pub const outbound = @import("outbound.zig");
pub const dispatch = @import("dispatch.zig");
pub const host_bridge = @import("host_bridge.zig");
pub const page_domains = @import("domains/page_domains.zig");

/// A command's answer, kept or given at once (dispatch.zig).
pub const Reply = dispatch.Reply;
pub const PageSession = @import("page_session.zig").PageSession;
pub const BrowserSide = @import("browser_side.zig").BrowserSide;
/// The Browser-side record's tasks (install, attach, message, detach): what
/// the devtools thread posts, and a test drives a page session with.
pub const browser_side = @import("browser_side.zig");

pub const http = @import("http.zig");
pub const websocket_server = @import("websocket_server.zig");
pub const targets = @import("targets.zig");
pub const browser_target = @import("browser_target.zig");
pub const fetch_observer = @import("fetch_observer.zig");
pub const fetch_interception = @import("fetch_interception.zig");
pub const network_resources = @import("network_resources.zig");
/// The DOM agents' sink: the DOM's probes to every DOM-enabled session
/// (dom_events.zig).
pub const dom_events = @import("dom_events.zig");
/// A style sheet text's source data, for the CSS domain (css_source.zig).
pub const css_source = @import("css_source.zig");
/// What the browser holds of a tab whose page has a process of its own (GitHub #691).
pub const held_tab = @import("held_tab.zig");
/// The lists of sessions that are told of something one after another.
pub const walked_list = @import("walked_list.zig");

/// A renderer that is a process of its own (GitHub #691): the browser's half, and the
/// page's process itself.
pub const remote_renderer = @import("remote_renderer.zig");
pub const renderer_messages = @import("renderer_messages.zig");
pub const renderer_process = @import("renderer_process.zig");
pub const paused_cookies = @import("paused_cookies.zig");
/// The remote end's server: the devtools thread, its listener, pipe and
/// connections (server.zig).
pub const Server = @import("server.zig").Server;
/// An in-process client's end of a connection (Crane's MCP server).
pub const LocalLink = @import("server.zig").LocalLink;
/// Crane's own MCP server (lane mcp1), built with the CDP feature.
pub const mcp = @import("mcp/root.zig");
/// What a WebDriver session asks of a page (src/webdriver/session.zig).
pub const crane_webdriver = @import("domains/crane_webdriver.zig");
/// A message as `std.json.Value`.
pub const json_reader = @import("json_reader.zig");
/// A long one, of which nobody makes more than its command takes.
pub const large_message = @import("large_message.zig");
/// Host C ABI MCP exports (`crane_browser_start_mcp`, `crane_browser_stop_mcp`,
/// `crane_mcp_info_free`; include/crane.h).
pub const capi = mcp.http.capi;
/// The DevTools front end /json/list names (server.zig frontend_revision).
pub const server_frontend_revision = @import("server.zig").frontend_revision;
pub const ServerOptions = @import("server.zig").Options;

test {
    std.testing.refAllDecls(@This());
    _ = @import("cookies.zig");
    // A build that has every page in one process comes to these from nowhere (GitHub #2149, #2641).
    _ = @import("said_by_a_page.zig");
    _ = @import("webdriver_stores.zig");
    // Every handler compiles: the two dispatchers, instantiated.
    _ = &PageSession.handleMessage;
    _ = &struct {
        fn devtoolsThread(s: *targets.Session, a: std.mem.Allocator, c: *const json_rpc.Command) void {
            dispatch.dispatch(browser_target.Handlers, s, a, c);
        }
    }.devtoolsThread;
    _ = &struct {
        fn fetchOnDevtoolsThread(s: *targets.Session, a: std.mem.Allocator, c: *const json_rpc.Command) void {
            dispatch.dispatch(@import("server.zig").FetchDevtoolsHandlers, s, a, c);
        }
    }.fetchOnDevtoolsThread;
    _ = &Server.start;
    _ = &Server.stop;
    _ = &Server.waitUntilClosed;
}
