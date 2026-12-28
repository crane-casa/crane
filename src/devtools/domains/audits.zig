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
// Across a renderer's crash (GH #420; page_domains.Carried)
// ============================================================================

/// Whether the domain was enabled (the agent's state, restored).
pub const Carry = struct { enabled: bool = false };

pub fn carryOut(session: *PageSession, carry: *Carry) void {
    carry.enabled = session.states.Audits.enabled;
}

pub fn carryIn(session: *PageSession, carry: *Carry) void {
    session.states.Audits.enabled = carry.enabled;
}
