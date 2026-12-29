//! What the browser has to say of a page's faults to a client that asks for them: Audits.issueAdded (GitHub #49; Blink's AuditsIssue and
//! InspectorIssueStorage). Four kinds, each from where Crane knows it:
//! - ContentSecurityPolicyIssue, as a policy finds a violation (dom.console_messages `Listener.violated`);
//! - BlockedByResponseIssue, as a response's Cross-Origin-Resource-Policy, or its document's embedder policy where it has none, refuses it
//!   (fetch_observer.zig);
//! - QuirksModeIssue, of each document in quirks or limited-quirks mode, once it is parsed;
//! - GenericIssue, of the fields and labels of its forms (form_issues.zig), once it has loaded.
//!
//! The first two are kept for a client that comes later, a thousand for a tab, until its next page. The others are the document's to say: a
//! client that comes later has them of the documents that are there. So a page that nobody audits is not walked through.
//!
//! The names of the kinds and of the reasons, and the form of each issue, follow Chromium's third_party/blink/renderer/core/inspector/
//! inspector_issue_conversion.cc and inspector_issue_storage.cc, and content/browser/devtools/protocol/network_handler.cc
//! (GetBlockedReasonFor), at Chrome 160.0.8195.19 (BSD-3-Clause; THIRD_PARTY_NOTICES.md).
//!
//! Chrome 160's other kinds need what Crane has no hold of yet: which cookies were refused and why, the place of a style sheet's `<link>`,
//! what is deprecated, the frame whose page an embedder policy refused. (Firefox and Safari do not speak this protocol.)

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const protocol = @import("protocol/root.zig");
const A = protocol.Audits;
const N = protocol.Network;
const PageSession = @import("page_session.zig").PageSession;
const BrowserSide = @import("browser_side.zig").BrowserSide;
const host_bridge = @import("host_bridge.zig");
const frames = @import("frames.zig");
const ids = @import("ids.zig");
const dom_domain = @import("domains/dom.zig");
const form_issues = @import("form_issues.zig");
const NodeIds = @import("node_ids.zig").NodeIds;

/// The kept issues of the Browser's tabs, on its thread.
pub const Storage = struct {
    kept: std.ArrayListUnmanaged(Kept) = .empty,

    /// Of one tab. (Blink's kMaxIssueCount.)
    pub const most = 1000;

    const Kept = struct {
        tab: u64,
        issue: A.InspectorIssue,
        memory: std.heap.ArenaAllocator.State,
    };

    pub fn deinit(self: *Storage, allocator: Allocator) void {
        for (self.kept.items) |one| one.memory.promote(allocator).deinit();
        self.kept.deinit(allocator);
        self.* = .{};
    }

    /// A copy of `issue`, all of it. A tab's oldest goes for one too many.
    fn add(self: *Storage, allocator: Allocator, tab: u64, issue: A.InspectorIssue) Allocator.Error!void {
        var arena_state: std.heap.ArenaAllocator = .init(allocator);
        errdefer arena_state.deinit();
        const copy = try copyOf(arena_state.allocator(), issue);
        try self.kept.append(allocator, .{ .tab = tab, .issue = copy, .memory = arena_state.state });
        var count: usize = 0;
        var oldest: usize = 0;
        for (self.kept.items, 0..) |one, i| if (one.tab == tab) {
            if (count == 0) oldest = i;
            count += 1;
        };
        if (count > most) self.kept.orderedRemove(oldest).memory.promote(allocator).deinit();
    }

    /// The tab shows another page, or is gone.
    pub fn forget(self: *Storage, allocator: Allocator, tab: u64) void {
        var left: usize = 0;
        for (self.kept.items) |one| if (one.tab == tab) one.memory.promote(allocator).deinit() else {
            self.kept.items[left] = one;
            left += 1;
        };
        self.kept.shrinkRetainingCapacity(left);
    }
};

/// `value` with everything that it points to in `arena`.
fn copyOf(arena: Allocator, value: anytype) Allocator.Error!@TypeOf(value) {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .optional => return if (value) |its| try copyOf(arena, its) else null,
        .@"struct" => |info| {
            var copy = value;
            inline for (info.field_names) |name| @field(copy, name) = try copyOf(arena, @field(value, name));
            return copy;
        },
        .pointer => |pointer| {
            if (pointer.size == .one) {
                const copy = try arena.create(pointer.child);
                copy.* = try copyOf(arena, value.*);
                return copy;
            }
            const copy = try arena.dupe(pointer.child, value);
            if (pointer.child != u8) for (copy) |*one| {
                one.* = try copyOf(arena, one.*);
            };
            return copy;
        },
        else => return value,
    }
}

/// `issue` of the page in `tab`, for the sessions that ask for them, and for those that come.
fn add(side: *BrowserSide, tab: u64, issue: A.InspectorIssue) void {
    for (side.sessions.items) |session| if (session.tab == tab) tell(session, issue);
    side.issues.add(side.allocator, tab, issue) catch {};
}

fn tell(session: *PageSession, issue: A.InspectorIssue) void {
    if (session.states.Audits.enabled) session.emit(A.issueAdded, .{ .issue = issue });
}

/// A session asks for the issues: what there is until now.
pub fn enabled(session: *PageSession) void {
    const side = session.side orelse return;
    for (side.issues.kept.items) |one| if (one.tab == session.tab) tell(session, one.issue);
    ofDocuments(session, frames.navigable(session, session.tab) orelse return);
}

fn ofDocuments(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (frames.documentOf(bc)) |document| {
        const ready = interfaces.Document.get_readyState(document) catch ._loading_;
        if (ready != ._loading_) tellMode(session, bc, document);
        if (ready == ._complete_) tellForms(session, bc, document);
    }
    for (bc.children.items) |child| if (!child.is_closed and child.active_window != null) ofDocuments(session, child);
}

/// Audits.checkFormsIssues: the forms are looked at once more, and what is found is told as events.
pub fn checkForms(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (frames.documentOf(bc)) |document| tellForms(session, bc, document);
    for (bc.children.items) |child| if (!child.is_closed and child.active_window != null) checkForms(session, child);
}

/// The Browser's navigables: another page in a tab has issues of its own (BrowserSide.fanOutNavigation).
pub fn onMilestone(side: *BrowserSide, milestone: *const host_bridge.Milestone) void {
    const commit = switch (milestone.event) {
        .committed => |c| c,
        else => return,
    };
    if (commit.kind != .regular and !commit.restored) return;
    const browser = side.browser orelse return;
    const navigables = dom.browser_state.existingNavigablesIn(browser.scope) orelse return;
    const bc = navigables.byId(milestone.navigable_id) orelse return;
    if (bc.parent == null) side.issues.forget(side.allocator, bc.id);
}

/// A document of the session's tab has come so far that its own issues can be told.
pub fn onNavigation(session: *PageSession, milestone: *const host_bridge.Milestone) void {
    if (!session.states.Audits.enabled) return;
    const parsed = switch (milestone.event) {
        .dom_content_loaded => true,
        .load => false,
        else => return,
    };
    if (!frames.inTab(session, milestone.navigable_id)) return;
    const bc = frames.navigable(session, milestone.navigable_id) orelse return;
    const document = frames.documentOf(bc) orelse return;
    if (parsed) tellMode(session, bc, document) else tellForms(session, bc, document);
}

fn tellMode(session: *PageSession, bc: *frames.BrowsingContext, document: *runtime.Instance) void {
    const mode = dom.document_internals.getMode(document) orelse return;
    if (mode == .no_quirks) return;
    // The about:blank that a tab begins with is nobody's to mend.
    if (dom.document_lifecycle.isInitialAboutBlank(document)) return;
    var arena_state: std.heap.ArenaAllocator = .init(session.allocator);
    defer arena_state.deinit();
    const url = frames.documentUrl(arena_state.allocator(), document) catch return;
    const frame_id = session.frameId(bc.id);
    const loader_id = frames.loaderToken(session, if (frames.of(session.browser.?)) |records| records.loaderOf(bc) else 0);
    tell(session, .{ .code = .QuirksModeIssue, .details = .{ .quirksModeIssueDetails = .{
        .isLimitedQuirksMode = mode == .limited_quirks,
        .documentNodeId = dom_domain.backendNodeIdFor(session, document) orelse return,
        .url = url,
        .frameId = frame_id.slice(),
        .loaderId = loader_id.slice(),
    } } });
}

fn tellForms(session: *PageSession, bc: *frames.BrowsingContext, document: *runtime.Instance) void {
    var arena_state: std.heap.ArenaAllocator = .init(session.allocator);
    defer arena_state.deinit();
    const frame_id = session.frameId(bc.id);
    for (form_issues.of(arena_state.allocator(), document) catch return) |found| tell(session, .{ .code = .GenericIssue, .details = .{ .genericIssueDetails = .{
        .errorType = found.kind,
        .frameId = frame_id.slice(),
        .violatingNodeId = dom_domain.backendNodeIdFor(session, found.element) orelse continue,
        .violatingNodeAttribute = found.attribute,
    } } });
}

/// dom.console_messages: a policy of `window`'s document found `violation`, `place` being where its script or its element is (from 1; 0 and ""
/// for what is not known).
pub fn violated(context: *anyopaque, window: *runtime.Instance, violation: *const dom.console_messages.Violation, place: dom.console_messages.Place) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const browser = side.browser orelse return;
    const tab = (dom.browser_state.browsingContextOf(window) orelse return).getTop().id;
    var arena_state: std.heap.ArenaAllocator = .init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const element: ?*runtime.Instance = if (violation.element) |its| @ptrCast(@alignCast(its)) else null;
    add(side, tab, .{ .code = .ContentSecurityPolicyIssue, .details = .{ .contentSecurityPolicyIssueDetails = .{
        .blockedURL = dom.console_messages.blockedUrlOf(arena, violation) catch return,
        .violatedDirective = violation.effective_directive,
        .isReportOnly = violation.policy.disposition == .report,
        .contentSecurityPolicyViolationType = switch (violation.resource) {
            .url => .kURLViolation,
            .@"inline" => .kInlineViolation,
            .eval => .kEvalViolation,
            .wasm_eval => .kWasmEvalViolation,
            .trusted_types_policy => .kTrustedTypesPolicyViolation,
            .trusted_types_sink => .kTrustedTypesSinkViolation,
        },
        .sourceCodeLocation = if (place.url.len == 0) null else .{ .url = place.url, .lineNumber = place.line -| 1, .columnNumber = place.column -| 1 },
        .violatingNodeId = if (element) |node| (if (browser.scope.of(NodeIds)) |all| all.idOf(node) catch null else |_| null) else null,
    } } });
}

/// fetch_observer.zig: the request `request_id` for `url`, made in `frame` of `tab`, was `blocked`.
pub fn blockedByResponse(side: *BrowserSide, tab: u64, frame: u64, request_id: []const u8, url: []const u8, blocked: N.BlockedReason) void {
    const reason: A.BlockedByResponseReason = switch (blocked) {
        .@"corp-not-same-origin" => .CorpNotSameOrigin,
        .@"corp-not-same-origin-after-defaulted-to-same-origin-by-coep" => .CorpNotSameOriginAfterDefaultedToSameOriginByCoep,
        .@"corp-not-same-site" => .CorpNotSameSite,
        else => return,
    };
    const parent = ids.frameId(side.token, frame);
    add(side, tab, .{ .code = .BlockedByResponseIssue, .details = .{ .blockedByResponseIssueDetails = .{
        .request = .{ .requestId = request_id, .url = url },
        .parentFrame = .{ .frameId = parent.slice() },
        .reason = reason,
    } } });
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn testIssue(url: []const u8) A.InspectorIssue {
    return .{ .code = .ContentSecurityPolicyIssue, .details = .{ .contentSecurityPolicyIssueDetails = .{ .violatedDirective = "img-src", .isReportOnly = false, .contentSecurityPolicyViolationType = .kURLViolation, .blockedURL = url } } };
}

fn testUrlOf(issue: A.InspectorIssue) []const u8 {
    return issue.details.contentSecurityPolicyIssueDetails.?.blockedURL.?;
}

test "a tab's issues are copies, no more than a thousand, and go with its page" {
    var storage: Storage = .{};
    defer storage.deinit(testing.allocator);
    var url = "http://a.test/0000".*;
    try storage.add(testing.allocator, 2, testIssue("http://b.test/"));
    for (0..Storage.most + 2) |i| {
        _ = try std.fmt.bufPrint(url[14..], "{d:0>4}", .{i});
        try storage.add(testing.allocator, 1, testIssue(&url));
    }
    try testing.expectEqual(Storage.most + 1, storage.kept.items.len);
    try testing.expectEqualStrings("http://b.test/", testUrlOf(storage.kept.items[0].issue));
    try testing.expectEqualStrings("http://a.test/0002", testUrlOf(storage.kept.items[1].issue));
    storage.forget(testing.allocator, 1);
    try testing.expectEqual(1, storage.kept.items.len);
    try testing.expectEqualStrings("http://b.test/", testUrlOf(storage.kept.items[0].issue));
}
