//! The Audits domain on page sessions (lane cdph, P4; design 1.4 "A" and
//! 3.11): enabled per session, as Puppeteer asks. What a session hears then is
//! in issues.zig (GitHub #49).

const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const A = protocol.Audits;
const issues = @import("../issues.zig");
const frames = @import("../frames.zig");

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
};

pub fn enable(session: *PageSession, params: A.enable.Params) !A.enable.Result {
    _ = params;
    if (session.states.Audits.enabled) return .{};
    session.states.Audits.enabled = true;
    issues.enabled(session);
    return .{};
}

pub fn disable(session: *PageSession, params: A.disable.Params) !A.disable.Result {
    _ = params;
    session.states.Audits.enabled = false;
    return .{};
}

/// The answer has none: they are told as events, as in Chrome 160.
pub fn checkFormsIssues(session: *PageSession, params: A.checkFormsIssues.Params) !A.checkFormsIssues.Result {
    _ = params;
    if (frames.navigable(session, session.tab)) |bc| issues.checkForms(session, bc);
    return .{ .formIssues = &.{} };
}

pub const onNavigation = issues.onNavigation;

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// Whether the domain is enabled.
pub const Kept = struct { enabled: bool = false };

pub fn keep(session: *PageSession, _: @import("std").mem.Allocator) @import("std").mem.Allocator.Error!Kept {
    return .{ .enabled = session.states.Audits.enabled };
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    session.states.Audits.enabled = kept.enabled;
}
