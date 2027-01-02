//! The handler modules of page sessions, by domain, and their per-session
//! state (src/devtools/README.md).
//!
//! A domain is served on page sessions when it is listed here; Browser and
//! Target are the devtools thread's (browser_target.zig) for every session.
//! Adding a domain: its module in this directory, a line in `Handlers`, a
//! field in `States`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const wire = @import("ipc").wire;
const log = std.log.scoped(.devtools);

pub const Handlers = struct {
    pub const Page = @import("page.zig");
    pub const Runtime = @import("runtime.zig");
    pub const DOM = @import("dom.zig");
    pub const DOMDebugger = @import("dom_debugger.zig");
    pub const DOMSnapshot = @import("dom_snapshot.zig");
    pub const DOMStorage = @import("dom_storage.zig");
    pub const CSS = @import("css.zig");
    pub const Emulation = @import("emulation.zig");
    pub const Log = @import("log.zig");
    pub const Inspector = @import("inspector.zig");
    pub const Performance = @import("performance.zig");
    pub const Audits = @import("audits.zig");
    pub const Debugger = @import("debugger.zig");
    pub const Profiler = @import("profiler.zig");
    pub const HeapProfiler = @import("heap_profiler.zig");
    pub const Input = @import("input.zig");
    pub const Network = @import("network.zig");
    pub const Fetch = @import("fetch.zig");
    pub const Security = @import("security.zig");
    pub const Storage = @import("storage_key.zig");
    pub const Accessibility = @import("accessibility.zig");
    pub const Animation = @import("animation.zig");
    pub const WebAuthn = @import("webauthn.zig");
    /// Crane's own: a WebDriver server's (docs/devtools.md, GitHub #2610), and the private, in-process-only
    /// methods for its MCP server: get_page_markdown's (GitHub #465, [ruling md1-1]), and the watch by
    /// which a client hears that a page is another one (GitHub #1494).
    pub const Crane = @import("crane_content.zig");
};

/// The domains of whose state the browser keeps something for the tab's next page, where
/// the process of this one ends (GH #420, #691): those that declare
/// - `pub const Kept`: plain data, which another process may be told (src/ipc/wire.zig);
/// - `pub fn keep(session, arena) !Kept`: what it is now, on the page's thread. It may
///   borrow from the session and its tab, or stand in `arena`;
/// - `pub fn restore(session, *const Kept) void`: the same again on the session in the
///   next page, once it is attached there.
///
/// Chrome does the same (third_party/blink/public/mojom/devtools/devtools_agent.mojom,
/// `RendererOriginatingSessionState`): each answer and each event of a renderer's agents
/// brings what changed of their state, a map of names to bytes that the browser keeps and
/// does not read (content/browser/devtools/devtools_session.cc, session_state_cookie_),
/// and an agent in the next renderer is given it (each agent's Restore()). Firefox writes a
/// session's data in the parent process before a content process hears of it (remote/shared/
/// messagehandler/sessiondata/SessionData.sys.mjs); Safari's inspector sends all of it
/// again. A page's process knows best what a command came to there, and the browser needs
/// no second reading of each command: Chrome's way.
pub const Keeps = enum(u8) { Page, Runtime, DOM, DOMSnapshot, DOMStorage, CSS, Emulation, Log, Inspector, Performance, Audits, Network, Fetch, Security, Accessibility, WebAuthn, Animation, Crane };

comptime {
    for (@typeInfo(Handlers).@"struct".decl_names) |name| {
        // hasdecl: a handler module declares `Kept` pub when the browser keeps something of it.
        if (@hasDecl(@field(Handlers, name), "Kept") != @hasField(Keeps, name)) @compileError(name ++ " is in page_domains.Keeps, or declares a `Kept`: one without the other");
    }
}

/// What the browser keeps of one session: a message for each of its domains.
pub const Kept = struct {
    /// OWNED, by the allocator that the others are given. Null: as in a new session.
    messages: std.EnumArray(Keeps, ?[]u8) = .initFill(null),

    pub fn Of(comptime domain: Keeps) type {
        return @field(Handlers, @tagName(domain)).Kept;
    }

    pub fn deinit(self: *Kept, allocator: Allocator) void {
        for (&self.messages.values) |*message| if (message.*) |bytes| allocator.free(bytes);
        self.* = .{};
    }

    /// `domain`'s message from now on. Whether it is another one than before.
    pub fn put(self: *Kept, allocator: Allocator, domain: Keeps, bytes: []const u8) Allocator.Error!bool {
        const at = self.messages.getPtr(domain);
        if (at.*) |before| if (std.mem.eql(u8, before, bytes)) return false;
        const copy = try allocator.dupe(u8, bytes);
        if (at.*) |before| allocator.free(before);
        at.* = copy;
        return true;
    }

    /// What `from` has takes the place of what this has of those domains; none of it is left there.
    pub fn take(self: *Kept, allocator: Allocator, from: *Kept) void {
        for (&self.messages.values, &from.messages.values) |*mine, *its| {
            const bytes = its.* orelse continue;
            if (mine.*) |before| allocator.free(before);
            mine.* = bytes;
            its.* = null;
        }
    }

    pub fn set(self: *Kept, allocator: Allocator, comptime domain: Keeps, value: Of(domain)) Allocator.Error!void {
        const bytes = try wire.encode(allocator, Of(domain), value);
        defer allocator.free(bytes);
        _ = try self.put(allocator, domain, bytes);
    }

    /// `domain`'s state; null where there is none, or none that can be read: a page's
    /// process may say anything. What it points to stands in the message, or in `arena`.
    pub fn get(self: *const Kept, comptime domain: Keeps, arena: Allocator) ?Of(domain) {
        const bytes = self.messages.get(domain) orelse return null;
        return wire.decode(bytes, arena, Of(domain)) catch |err| {
            log.warn("devtools: what a page's process said of its session's {t} domain is no such state: {t}", .{ domain, err });
            return null;
        };
    }
};

/// One field per domain: `session.states.Page`.
pub const States = struct {
    Page: Handlers.Page.State = .{},
    Runtime: Handlers.Runtime.State = .{},
    DOM: Handlers.DOM.State = .{},
    DOMDebugger: Handlers.DOMDebugger.State = .{},
    DOMSnapshot: Handlers.DOMSnapshot.State = .{},
    DOMStorage: Handlers.DOMStorage.State = .{},
    CSS: Handlers.CSS.State = .{},
    Emulation: Handlers.Emulation.State = .{},
    Log: Handlers.Log.State = .{},
    Inspector: Handlers.Inspector.State = .{},
    Performance: Handlers.Performance.State = .{},
    Audits: Handlers.Audits.State = .{},
    Debugger: Handlers.Debugger.State = .{},
    Profiler: Handlers.Profiler.State = .{},
    HeapProfiler: Handlers.HeapProfiler.State = .{},
    Input: Handlers.Input.State = .{},
    Network: Handlers.Network.State = .{},
    Fetch: Handlers.Fetch.State = .{},
    Security: Handlers.Security.State = .{},
    Storage: Handlers.Storage.State = .{},
    Accessibility: Handlers.Accessibility.State = .{},
    Animation: Handlers.Animation.State = .{},
    WebAuthn: Handlers.WebAuthn.State = .{},
    Crane: Handlers.Crane.State = .{},
};
