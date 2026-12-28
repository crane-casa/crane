//! The DOM agents' sink (lane cdpd1; design tmp/plans/cdpd1-design.md 1-2):
//! what a Browser's DOM-enabled page sessions do with the DOM's probes
//! (dom.inspector_probes). One sink per Browser - its scope's
//! `.inspector_probes` table, set while this remote end has adopted the
//! Browser (BrowserSide.install / uninstall) - and every probe goes to each
//! DOM-enabled session in the order their agents were enabled, as Blink's
//! probes go to each InspectorDOMAgent of the local root's
//! InstrumentingAgents (third_party/blink/renderer/build/scripts/templates/
//! instrumenting_probes_impl.cc.tmpl, the AgentRegistry's order).
//!
//! Everything here runs on the Browser's thread, inside the DOM algorithm
//! that called the probe: an agent reads the tree and sends events, and
//! never runs script or changes the tree.

const std = @import("std");
const runtime = @import("runtime");
const inspector_probes = @import("dom").inspector_probes;
const BrowserSide = @import("browser_side.zig").BrowserSide;
const PageSession = @import("page_session.zig").PageSession;
const WalkedList = @import("walked_list.zig").WalkedList;
const dom_domain = @import("domains/dom.zig");
const accessibility_domain = @import("domains/accessibility.zig");
const css_domain = @import("domains/css.zig");
const dom_snapshot_domain = @import("domains/dom_snapshot.zig");
const document_watch = @import("domains/document_watch.zig");

/// How many DOM agents are enabled in the process (the probes' gate).
pub fn enabledAgentCount() u32 {
    return inspector_probes.enabledAgentCount();
}

/// The Browser's DOM agents: the sessions whose DOM domain is enabled, in
/// the order it was enabled. Browser thread only.
pub const Agents = struct {
    sessions: WalkedList(*PageSession) = .{},

    pub fn deinit(self: *Agents, allocator: std.mem.Allocator) void {
        std.debug.assert(self.sessions.items.len == 0);
        self.sessions.deinit(allocator);
    }
};

/// `session`'s DOM agent was enabled: it hears the probes from now on
/// (Blink: InspectorDOMAgent::EnableAndReset -> AddInspectorDOMAgent).
pub fn register(side: *BrowserSide, session: *PageSession) std.mem.Allocator.Error!void {
    try side.dom_agents.sessions.append(side.allocator, session);
    inspector_probes.agentEnabled();
}

/// `session`'s DOM agent was disabled, or its session is ending
/// (RemoveInspectorDOMAgent).
pub fn unregister(side: *BrowserSide, session: *PageSession) void {
    if (side.dom_agents.sessions.remove(session)) inspector_probes.agentDisabled();
}

/// `session`'s Accessibility agent was enabled: it hears the same probes
/// (Blink: InspectorAccessibilityAgent::EnableAndReset adds the agent to the
/// AXObjectCache, which hears the document's changes), behind the same gate
/// (lane a11y1).
pub fn registerAccessibility(side: *BrowserSide, session: *PageSession) std.mem.Allocator.Error!void {
    try side.ax_agents.sessions.append(side.allocator, session);
    inspector_probes.agentEnabled();
}

/// `session`'s Accessibility agent was disabled, or its session is ending.
pub fn unregisterAccessibility(side: *BrowserSide, session: *PageSession) void {
    if (side.ax_agents.sessions.remove(session)) inspector_probes.agentDisabled();
}

/// `session`'s DOMSnapshot agent was enabled: it hears the insertion and
/// character data probes (Blink: InspectorDOMSnapshotAgent::EnableAndReset
/// -> AddInspectorDOMSnapshotAgent), behind the same gate (lane cdp2a,
/// GitHub #503).
pub fn registerSnapshot(side: *BrowserSide, session: *PageSession) std.mem.Allocator.Error!void {
    try side.snapshot_agents.sessions.append(side.allocator, session);
    inspector_probes.agentEnabled();
}

/// `session`'s DOMSnapshot agent was disabled, or its session is ending
/// (RemoveInspectorDOMSnapshotAgent).
pub fn unregisterSnapshot(side: *BrowserSide, session: *PageSession) void {
    if (side.snapshot_agents.sessions.remove(session)) inspector_probes.agentDisabled();
}

/// `session` watches its page's documents (domains/document_watch.zig), behind
/// the same gate.
pub fn registerWatch(side: *BrowserSide, session: *PageSession) std.mem.Allocator.Error!void {
    try side.watching.sessions.append(side.allocator, session);
    inspector_probes.agentEnabled();
}

/// It watches no more, or ends.
pub fn unregisterWatch(side: *BrowserSide, session: *PageSession) void {
    if (side.watching.sessions.remove(session)) inspector_probes.agentDisabled();
}

/// One of the Browser's documents is no longer what it was.
fn changed(context: *anyopaque) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    for (side.watching.sessions.items) |session| document_watch.changed(session);
}

/// Install the Browser's sink (BrowserSide.install).
pub fn install(side: *BrowserSide, scope: *runtime.BrowserScope) std.mem.Allocator.Error!void {
    const sink = try scope.table(.inspector_probes, inspector_probes.Sink);
    sink.set(side, &vtable);
    // The title probe reports to targets, which need no DOM agent: its gate
    // opens with the Browser's adoption.
    inspector_probes.browserAdopted();
}

/// Remove it (BrowserSide.uninstall, after every session detached).
pub fn uninstall(scope: *runtime.BrowserScope) void {
    const sink = scope.existingTable(.inspector_probes, inspector_probes.Sink) orelse return;
    if (sink.vtable == null) return;
    sink.set(null, null);
    inspector_probes.browserReleased();
}

const vtable: inspector_probes.VTable = .{
    .did_insert_dom_node = didInsertDOMNode,
    .will_remove_dom_node = willRemoveDOMNode,
    .did_modify_dom_attr = didModifyDOMAttr,
    .character_data_modified = characterDataModified,
    .did_invalidate_style_attr = didInvalidateStyleAttr,
    .did_push_shadow_root = didPushShadowRoot,
    .top_layer_elements_changed = topLayerElementsChanged,
    .node_created = nodeCreated,
    .records_new_nodes = recordsNewNodes,
    .slot_assignment_changed = slotAssignmentChanged,
    .flush_slot_distribution = flushSlotDistribution,
    .rendering_updated = renderingUpdated,
    .did_modify_adopted_style_sheets = didModifyAdoptedStyleSheets,
    .title_may_have_changed = titleMayHaveChanged,
    .focused_area_changed = focusedAreaChanged,
    .control_value_changed = controlValueChanged,
    .style_element_created = styleElementCreated,
    .force_pseudo_state = forcePseudoState,
    .force_starting_style = forceStartingStyle,
};

/// Whether a CSS agent of the Browser forces `which` on `element`.
fn forcePseudoState(context: *anyopaque, element: *runtime.Instance, which: inspector_probes.ForcedPseudo) bool {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    for (side.dom_agents.sessions.items) |session| if (css_domain.forcesPseudoState(session, element, which)) return true;
    return false;
}

/// Whether a CSS agent of the Browser keeps `element` in its starting style.
fn forceStartingStyle(context: *anyopaque, element: *runtime.Instance) bool {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    for (side.dom_agents.sessions.items) |session| if (css_domain.forcesStartingStyle(session, element)) return true;
    return false;
}

fn styleElementCreated(context: *anyopaque, element: *runtime.Instance, start_line: u32, start_col: u32) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    side.recordStyleStart(element, start_line, start_col);
}

/// A document's title may have changed: the Browser's side reports a
/// top-level document's to its target (not the DOM agents': Target info).
fn titleMayHaveChanged(context: *anyopaque, document: *runtime.Instance) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    side.documentTitleMayHaveChanged(document);
}

/// `tell`, with `arguments` behind the session, for each of the agents `which` of the Browser whose sink's `context` this is. An agent's handler may change the list
/// (none does today).
inline fn tellEach(context: *anyopaque, comptime which: []const u8, comptime tell: anytype, arguments: anytype) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const agents = &@field(side, which).sessions;
    if (agents.items.len == 0) return;
    var walk: WalkedList(*PageSession).Walk = undefined;
    agents.begin(&walk);
    defer walk.over();
    while (walk.next()) |session| @call(.auto, tell, .{session} ++ arguments);
}

fn didInsertDOMNode(context: *anyopaque, node: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.didInsertDOMNode, .{node});
    tellEach(context, "ax_agents", accessibility_domain.didInsertDOMNode, .{node});
    tellEach(context, "snapshot_agents", dom_snapshot_domain.didInsertDOMNode, .{node});
    changed(context);
}

fn willRemoveDOMNode(context: *anyopaque, node: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.willRemoveDOMNode, .{node});
    tellEach(context, "ax_agents", accessibility_domain.willRemoveDOMNode, .{node});
    changed(context);
}

fn didModifyDOMAttr(context: *anyopaque, element: *runtime.Instance, name: inspector_probes.AttributeName, value: ?[]const u8) void {
    tellEach(context, "dom_agents", dom_domain.didModifyDOMAttr, .{ element, name, value });
    tellEach(context, "ax_agents", accessibility_domain.didModifyDOMAttr, .{ element, name, value });
    changed(context);
}

fn characterDataModified(context: *anyopaque, node: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.characterDataModified, .{node});
    tellEach(context, "ax_agents", accessibility_domain.characterDataModified, .{node});
    tellEach(context, "snapshot_agents", dom_snapshot_domain.characterDataModified, .{node});
    changed(context);
}

fn didInvalidateStyleAttr(context: *anyopaque, element: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.didInvalidateStyleAttr, .{element});
    tellEach(context, "ax_agents", accessibility_domain.didInvalidateStyleAttr, .{element});
    tellEach(context, "dom_agents", css_domain.inlineStyleMayHaveChanged, .{element});
    changed(context);
}

/// Inside "attach a shadow root": what it pushes resolves no style.
fn pushShadowRoot(session: *PageSession, host: *runtime.Instance, root: *runtime.Instance) void {
    session.states.DOM.in_probe = true;
    defer session.states.DOM.in_probe = false;
    dom_domain.didPushShadowRoot(session, host, root);
}

fn didPushShadowRoot(context: *anyopaque, host: *runtime.Instance, root: *runtime.Instance) void {
    tellEach(context, "dom_agents", pushShadowRoot, .{ host, root });
    tellEach(context, "ax_agents", accessibility_domain.didPushShadowRoot, .{ host, root });
    changed(context);
}

fn topLayerElementsChanged(context: *anyopaque, document: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.topLayerElementsChanged, .{document});
    tellEach(context, "ax_agents", accessibility_domain.topLayerElementsChanged, .{document});
}

fn nodeCreated(context: *anyopaque, node: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.nodeCreated, .{node});
}

fn recordsNewNodes(context: *anyopaque) bool {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    if (side.snapshot_agents.sessions.items.len != 0) return true;
    for (side.dom_agents.sessions.items) |session| if (session.states.DOM.capture_node_stack_traces) return true;
    return false;
}

fn slotAssignmentChanged(context: *anyopaque, slot: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.slotAssignmentChanged, .{slot});
    tellEach(context, "ax_agents", accessibility_domain.slotAssignmentChanged, .{slot});
}

fn flushSlotDistribution(context: *anyopaque, node: *runtime.Instance, flatten: bool) void {
    tellEach(context, "dom_agents", dom_domain.flushSlotDistribution, .{ node, flatten });
}

fn updateRendering(session: *PageSession, document: *runtime.Instance) void {
    dom_domain.renderingUpdated(session, document);
    // The CSS agent's pending notifications (it needs the DOM agent).
    css_domain.renderingUpdated(session, document);
}

fn renderingUpdated(context: *anyopaque, document: *runtime.Instance) void {
    tellEach(context, "dom_agents", updateRendering, .{document});
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    for (side.watching.sessions.items) |session| document_watch.renderingUpdated(session);
}

/// A focused area or a control's value changed: the Accessibility agents'
/// only (the DOM domain has no event for either).
fn focusedAreaChanged(context: *anyopaque, document: *runtime.Instance) void {
    tellEach(context, "ax_agents", accessibility_domain.focusedAreaChanged, .{document});
}

fn controlValueChanged(context: *anyopaque, element: *runtime.Instance) void {
    tellEach(context, "ax_agents", accessibility_domain.controlValueChanged, .{element});
    changed(context);
}

fn didModifyAdoptedStyleSheets(context: *anyopaque, owner: *runtime.Instance) void {
    tellEach(context, "dom_agents", dom_domain.didModifyAdoptedStyleSheets, .{owner});
}
