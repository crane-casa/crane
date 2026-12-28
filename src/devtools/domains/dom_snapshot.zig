//! The DOMSnapshot domain on page sessions (lane cdp2a, GitHub #503):
//! DOMSnapshot.enable, disable, captureSnapshot and the deprecated
//! getSnapshot, as Chrome 157.0.8103.78's renderer answers them - Blink's
//! InspectorDOMSnapshotAgent (third_party/blink/renderer/core/inspector/
//! inspector_dom_snapshot_agent.cc) and, for getSnapshot, its
//! LegacyDOMSnapshotAgent (legacy_dom_snapshot_agent.cc); Chromium's
//! BSD-licensed code, its algorithms reproduced here in Crane's own code,
//! each function naming the Blink function it follows.
//!
//! Node ids are the DOM domain's backendNodeIds (dom.zig `nodeIds`, the
//! Browser's NodeIds), frame ids the Page domain's.
//!
//! Geometry comes only from the layout protocol's reads (html.layout_reads:
//! `layoutBox`, `clientRects`, `textBoxes`): what has a layout box - an
//! element, a text, a pseudo-element and what it has written - gets a layout
//! tree entry, with its computed styles, and every other node answers as Blink
//! answers for a node with no LayoutObject - no layout tree entry, hence no
//! computed styles (Blink attaches styles only to layout tree entries:
//! BuildStylesForNode). The entries' code is compiled only for a platform with
//! the `layout` capability. CDP code never computes geometry itself.

const std = @import("std");
const json_reader = @import("../json_reader.zig");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const platform = @import("platform");
const dom = @import("dom");
const html = @import("html");
const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const frames = @import("../frames.zig");
const contexts = @import("../contexts.zig");
const NodeIds = @import("../node_ids.zig").NodeIds;
const dom_domain = @import("dom.zig");
const dom_events = @import("../dom_events.zig");

const S = protocol.DOMSnapshot;
const D = protocol.DOM;
const css = dom.style.css;

/// Per-session state of the domain (Blink's agent state: `enabled_`, and
/// the OriginUrlMap made by EnableAndReset).
pub const State = struct {
    enabled: bool = false,
    /// The URL of the script that inserted or changed each node while the
    /// agent was enabled, by the node's backendNodeId (Blink's
    /// origin_url_map_, keyed by DOMNodeId), each URL OWNED. The first URL
    /// recorded for a node stays (WTF::HashMap::insert keeps an existing
    /// key's value).
    origin_urls: std.AutoHashMapUnmanaged(i64, []u8) = .empty,
};

fn clearOrigins(session: *PageSession) void {
    const s = &session.states.DOMSnapshot;
    var it = s.origin_urls.valueIterator();
    while (it.next()) |url| session.allocator.free(url.*);
    s.origin_urls.clearAndFree(session.allocator);
}

/// The session ends: its map goes.
pub fn sessionEnded(session: *PageSession) void {
    const s = &session.states.DOMSnapshot;
    if (s.enabled) if (session.side) |side| dom_events.unregisterSnapshot(side, session);
    s.enabled = false;
    clearOrigins(session);
}

/// InspectorDOMSnapshotAgent::enable: EnableAndReset when not enabled - a
/// new, empty origin map.
pub fn enable(session: *PageSession, params: S.enable.Params) !S.enable.Result {
    _ = params;
    const s = &session.states.DOMSnapshot;
    if (s.enabled) return .{};
    clearOrigins(session);
    if (session.side) |side| try dom_events.registerSnapshot(side, session);
    s.enabled = true;
    return .{};
}

/// InspectorDOMSnapshotAgent::disable: Chrome's error when the agent is not
/// enabled; else the origin map goes.
pub fn disable(session: *PageSession, params: S.disable.Params) !S.disable.Result {
    _ = params;
    const s = &session.states.DOMSnapshot;
    if (!s.enabled) return session.fail("DOM snapshot agent hasn't been enabled.");
    if (session.side) |side| dom_events.unregisterSnapshot(side, session);
    s.enabled = false;
    clearOrigins(session);
    return .{};
}

/// InspectorDOMSnapshotAgent::DidInsertDOMNode: while enabled, the URL of
/// the script that inserted `node` (the DOM's insertion probe).
pub fn didInsertDOMNode(session: *PageSession, node: *runtime.Instance) void {
    recordOrigin(session, node);
}

/// InspectorDOMSnapshotAgent::CharacterDataModified: the same for a
/// character data node whose data a script changed.
pub fn characterDataModified(session: *PageSession, node: *runtime.Instance) void {
    recordOrigin(session, node);
}

fn recordOrigin(session: *PageSession, node: *runtime.Instance) void {
    const s = &session.states.DOMSnapshot;
    if (!s.enabled) return;
    const url = originUrlOf(session, node) orelse return;
    const ids = dom_domain.nodeIds(session) orelse return session.allocator.free(url);
    const id = ids.idOf(node) catch return session.allocator.free(url);
    const entry = s.origin_urls.getOrPut(session.allocator, id) catch return session.allocator.free(url);
    if (entry.found_existing) return session.allocator.free(url);
    entry.value_ptr.* = url;
}

/// Blink's GetOriginUrl (inspector_dom_snapshot_agent.cc): nothing when no
/// script runs (the isolate is not in a context); else the first non-empty
/// script URL of the running stack (CaptureCurrentScriptUrl, then the
/// inspector's captureStackTrace(true) firstNonEmptySourceURL), else the
/// node's document's URL. OWNED.
fn originUrlOf(session: *PageSession, node: *runtime.Instance) ?[]u8 {
    if (comptime !contexts.have_inspector) return null;
    const browser = session.browser orelse return null;
    const agent = browser.agent orelse return null;
    const json = (engine.inspectorStackTrace(agent, 0, session.allocator) catch return null) orelse return null;
    defer session.allocator.free(json);
    if (firstSourceUrl(session.allocator, json)) |url| return url;
    const document = nodeDocumentOf(node) orelse return null;
    const url = dom.document_internals.documentURL(document) orelse return null;
    return session.allocator.dupe(u8, url) catch null;
}

/// The first frame's non-empty `url` in a Runtime.StackTrace's JSON, OWNED
/// (V8StackTraceImpl::firstNonEmptySourceURL over the synchronous frames).
fn firstSourceUrl(allocator: Allocator, json: []const u8) ?[]u8 {
    const parsed = json_reader.parseOwned(allocator, json) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const call_frames = parsed.value.object.get("callFrames") orelse return null;
    if (call_frames != .array) return null;
    for (call_frames.array.items) |frame| {
        if (frame != .object) continue;
        const url = frame.object.get("url") orelse continue;
        if (url != .string or url.string.len == 0) continue;
        return allocator.dupe(u8, url.string) catch null;
    }
    return null;
}

// ============================================================================
// Reading the tree
// ============================================================================

const node_types = struct {
    const element = 1;
    const attribute = 2;
    const text = 3;
    const cdata_section = 4;
    const comment = 8;
    const document = 9;
    const document_type = 10;
    const document_fragment = 11;
};

fn nodeTypeOf(node: *runtime.Instance) i64 {
    return interfaces.Node.get_nodeType(node) catch 0;
}

/// A node's node document (a document's own).
fn nodeDocumentOf(node: *runtime.Instance) ?*runtime.Instance {
    if (nodeTypeOf(node) == node_types.document) return node;
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// The string VisitNode reports as a node's value: nodeValue for a text,
/// attribute, comment, CDATA section or document fragment node, nothing
/// for any other (a processing instruction's data included).
fn nodeValueOf(node: *runtime.Instance, node_type: i64) []const u8 {
    return switch (node_type) {
        node_types.text, node_types.cdata_section, node_types.comment => dom.character_data.dataOf(node) orelse "",
        else => "",
    };
}

/// Node::ContainingShadowRoot: the shadow root `node`'s tree is in, if any
/// (Node::IsInShadowTree).
fn containingShadowRoot(node: *runtime.Instance) ?*runtime.Instance {
    var current = node;
    while (interfaces.Node.get_parentNode(current) catch null) |parent| current = parent;
    if (current == node) return null;
    if (!current.implements(interfaces.ShadowRoot.State)) return null;
    return current;
}

/// InspectorDOMAgent::GetShadowRootType. Crane's one user-agent shadow root
/// (the SVG use element's, dom.svg_use_shadow) reads as the closed root it
/// is attached as, as the DOM domain reads it.
fn shadowRootTypeOf(root: *runtime.Instance) D.ShadowRootType {
    return switch (interfaces.ShadowRoot.get_mode(root) catch ._closed_) {
        ._open_ => .open,
        ._closed_ => .closed,
    };
}

/// An element in the HTML namespace with local name `name`, read in place.
fn isHtml(node: *runtime.Instance, comptime name: []const u8) bool {
    if (nodeTypeOf(node) != node_types.element) return false;
    const data = dom.element_data.of(node) orelse return false;
    const namespace = data.namespaceSlice() orelse return false;
    return std.mem.eql(u8, namespace, "http://www.w3.org/1999/xhtml") and std.mem.eql(u8, data.localName(), name);
}

/// FlatTreeTraversal's children of `node`, in order, onto `out` (CSS
/// Scoping 2.1): a shadow host's shadow root's children; a slot's assigned
/// nodes, or its own children when none are assigned; any other node's
/// children. A template's contents and a frame's document are not children.
pub fn flatChildren(arena: Allocator, node: *runtime.Instance, out: *std.ArrayListUnmanaged(*runtime.Instance)) Allocator.Error!void {
    var parent = node;
    if (nodeTypeOf(node) == node_types.element) {
        if (dom.shadow_hosts.rootForHost(node)) |root| {
            parent = root;
        } else if (dom.instance_bridge.getNodeBase(node)) |base| {
            if (dom.slot_helpers.slotState(base)) |slot| if (slot.hasAssignedNodes()) {
                for (slot.assigned_nodes.items) |ref| {
                    const assigned = ref.get() orelse continue;
                    const instance = assigned.registeredInstance() orelse continue;
                    try out.append(arena, instance);
                }
                return;
            };
        }
    }
    var child = interfaces.Node.get_firstChild(parent) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) try out.append(arena, c);
}

/// The pseudo-elements a snapshot visits, in Blink's VisitPseudoElements
/// order (kPseudoIdFirstLetter, kPseudoIdCheckMark, kPseudoIdBefore,
/// kPseudoIdAfter, kPseudoIdExpandIcon, kPseudoIdPickerIcon,
/// kPseudoIdInterestButton, kPseudoIdMarker), of those Crane makes: before,
/// after, marker. getSnapshot's legacy visit stops before marker.
fn pseudoKindsOf(element: *runtime.Instance, include_marker: bool, out: *[3]dom_domain.PseudoKind) []const dom_domain.PseudoKind {
    const bits = dom.style.engine.generatedPseudos(element);
    var n: usize = 0;
    for (dom_domain.pseudo_kinds) |kind| {
        const has = switch (kind.pseudo_type) {
            .before => bits.before,
            .after => bits.after,
            .marker => include_marker and bits.marker,
            else => false,
        };
        if (!has) continue;
        out[n] = kind;
        n += 1;
    }
    return out[0..n];
}

/// Element::IsDisabledFormControl: a button, input, select, textarea or
/// form-associated custom element that is disabled, a disabled optgroup, an
/// option that is disabled itself or by its optgroup (HTMLFormControlElement,
/// HTMLElement for a form-associated custom element, HTMLOptGroupElement,
/// HTMLOptionElement; a fieldset never is: HTMLFieldSetElement).
fn isDisabledFormControl(element: *runtime.Instance) bool {
    const forms = html.form_associated;
    if (forms.isButton(element) or forms.isInput(element) or forms.isSelect(element) or forms.isTextArea(element) or forms.isFormAssociatedCustom(element)) {
        return forms.isDisabled(element);
    }
    if (isHtml(element, "optgroup")) return forms.hasAttribute(element, "disabled");
    if (isHtml(element, "option")) return html.forms.options.isDisabled(element);
    return false;
}

/// Node::WillRespondToMouseClickEvents and its element overrides (Chromium
/// 157: node.cc, html_anchor_element.cc HTMLAnchorElementBase - an area
/// too, svg_a_element.cc, html_input_element.cc, html_button_element.cc,
/// html_label_element.cc, html_summary_element.cc, html_plugin_element.cc):
/// a link; an input that is not disabled; a submit or reset button with a
/// form owner; a label whose control responds; a details element's summary;
/// else - not a disabled form control - an editable node or one with a
/// click, mousedown, mouseup or DOMActivate listener
/// (event_util::MouseButtonEventTypes). An embed or object responds only
/// with a layout object, which no node has here.
fn willRespondToMouseClickEvents(node: *runtime.Instance, depth: u8) bool {
    if (nodeTypeOf(node) == node_types.element) {
        const forms = html.form_associated;
        if ((isHtml(node, "a") or isHtml(node, "area")) and forms.hasAttribute(node, "href")) return true;
        if (isSvgLink(node)) return true;
        if (forms.isInput(node) and !forms.isDisabled(node)) return true;
        if (forms.isButton(node) and !forms.isDisabled(node)) {
            const kind = forms.buttonType(node);
            if ((kind == .submit or kind == .reset or kind == .auto) and forms.formOwner(node) != null) return true;
        }
        if (isHtml(node, "label") and depth == 0) {
            if (interfaces.HTMLLabelElement.get_control(node) catch null) |control| {
                if (willRespondToMouseClickEvents(control, depth + 1)) return true;
            }
        }
        if (isHtml(node, "summary") and isMainSummary(node)) return true;
        if (isHtml(node, "embed") or isHtml(node, "object")) return false;
        if (isDisabledFormControl(node)) return false;
    }
    // IsEditable: an editing host or an editable node.
    if (html.execcommand.common.editingHostOf(node) catch null) |_| return true;
    for ([_][]const u8{ "click", "mousedown", "mouseup", "DOMActivate" }) |event_type| {
        if (dom.event_listener_types.hasListenersOfType(node, event_type)) return true;
    }
    return false;
}

/// SVGAElement::IsLink: an SVG a element with an href (or xlink:href).
fn isSvgLink(element: *runtime.Instance) bool {
    var ns = (interfaces.Element.get_namespaceURI(element) catch null) orelse return false;
    defer ns.deinit(element.ctx.allocator);
    if (!std.mem.eql(u8, ns.asSlice(), "http://www.w3.org/2000/svg")) return false;
    var local = interfaces.Element.get_localName(element) catch return false;
    defer local.deinit(element.ctx.allocator);
    if (!std.mem.eql(u8, local.asSlice(), "a")) return false;
    const count = dom.element_attributes.count(element);
    for (0..count) |i| {
        const attribute = dom.element_attributes.at(element, i) orelse continue;
        if (!std.mem.eql(u8, attribute.local_name, "href")) continue;
        const namespace = attribute.namespace orelse return true;
        if (std.mem.eql(u8, namespace, "http://www.w3.org/1999/xlink")) return true;
    }
    return false;
}

/// HTMLSummaryElement::IsMainSummary: the first summary child of its parent
/// details element.
fn isMainSummary(summary: *runtime.Instance) bool {
    const parent = (interfaces.Node.get_parentNode(summary) catch null) orelse return false;
    if (nodeTypeOf(parent) != node_types.element or !isHtml(parent, "details")) return false;
    var child = interfaces.Node.get_firstChild(parent) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) {
        if (nodeTypeOf(c) == node_types.element and isHtml(c, "summary")) return c == summary;
    }
    return false;
}

/// The input element's type is checkbox or radio (FormControlType).
fn isCheckable(input: *runtime.Instance) bool {
    var kind = interfaces.HTMLInputElement.get_type(input) catch return false;
    defer kind.deinit(input.ctx.allocator);
    return std.mem.eql(u8, kind.asSlice(), "checkbox") or std.mem.eql(u8, kind.asSlice(), "radio");
}

/// The frames a snapshot covers, in Blink's InspectedFrames order (the
/// local root, then Tree().TraverseNext within it: a pre-order walk of its
/// frame tree), each with its active document.
const Inspected = struct { bc: *frames.BrowsingContext, document: *runtime.Instance };

fn inspectedFrames(session: *PageSession, arena: Allocator) ![]const Inspected {
    var out: std.ArrayListUnmanaged(Inspected) = .empty;
    const top = frames.navigable(session, session.tab) orelse return out.items;
    try appendInspected(arena, top, &out);
    return out.items;
}

fn appendInspected(arena: Allocator, bc: *frames.BrowsingContext, out: *std.ArrayListUnmanaged(Inspected)) Allocator.Error!void {
    if (frames.documentOf(bc)) |document| try out.append(arena, .{ .bc = bc, .document = document });
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null) continue;
        try appendInspected(arena, child, out);
    }
}

/// InspectorDOMAgent::DocumentURLString: the document's URL.
fn documentUrlOf(document: *runtime.Instance) []const u8 {
    return dom.document_internals.documentURL(document) orelse "";
}

/// InspectorDOMAgent::DocumentBaseURLString: its base URL.
fn documentBaseUrlOf(document: *runtime.Instance) []const u8 {
    return dom.document_internals.documentBaseURL(document) orelse "";
}

/// A DOMString read through its getter, copied into `arena`.
fn dupeString(arena: Allocator, node: *runtime.Instance, value: anyerror!runtime.DOMString) Allocator.Error![]const u8 {
    var v = value catch return "";
    defer v.deinit(node.ctx.allocator);
    return arena.dupe(u8, v.asSlice());
}

/// A USVString read through its getter (the realm's copy), copied into
/// `arena`.
fn dupeUsv(arena: Allocator, node: *runtime.Instance, value: anyerror!runtime.USVString) Allocator.Error![]const u8 {
    const v = value catch return "";
    defer node.ctx.allocator.free(v);
    return arena.dupe(u8, v);
}

/// The node's nodeName, in `arena`.
fn nodeNameOf(arena: Allocator, node: *runtime.Instance) Allocator.Error![]const u8 {
    return dupeString(arena, node, interfaces.Node.get_nodeName(node));
}

/// The computed style properties a snapshot was asked for, checked as
/// captureSnapshot checks them: UnresolvedCSSPropertyID - an unknown name,
/// or a custom property (CSSPropertyID::kVariable), is InvalidParams.
fn propertiesOf(session: *PageSession, arena: Allocator, names: []const []const u8) ![]const css.properties.Property {
    const out = try arena.alloc(css.properties.Property, names.len);
    for (names, out) |name, *property| {
        property.* = css.properties.lookup(name) orelse return session.failWithCode(.invalid_params, "invalid CSS property");
    }
    return out;
}

/// `property`'s resolved value for `element`, or its `pseudo`, whose computed style is `style`
/// (CSSValueFromComputedStyle, kResolvedValue, then CssText); null where Blink
/// has no value.
fn resolvedValue(arena: Allocator, element: *runtime.Instance, pseudo: ?[]const u8, style: *const css.computed_style.ComputedStyle, property: css.properties.Property) !?[]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    if (try dom.style.used_values.serializeTracks(element, pseudo, style, property, &buf, arena, arena)) return buf.items;
    const used = dom.style.used_values.boxFor(element, pseudo, style, property);
    const box = if (used) |*b| b else null;
    switch (property) {
        .longhand => try style.serializeResolvedProperty(property, box, &buf, arena, arena),
        .shorthand => |s| if (!try style.serializeResolvedShorthand(s, box, &buf, arena)) return null,
    }
    return buf.items;
}

// ============================================================================
// captureSnapshot
// ============================================================================

const RareStrings = struct {
    index: std.ArrayListUnmanaged(i64) = .empty,
    value: std.ArrayListUnmanaged(i64) = .empty,

    fn data(self: *const RareStrings) S.RareStringData {
        return .{ .index = self.index.items, .value = self.value.items };
    }
};
const RareIntegers = struct {
    index: std.ArrayListUnmanaged(i64) = .empty,
    value: std.ArrayListUnmanaged(i64) = .empty,

    fn data(self: *const RareIntegers) S.RareIntegerData {
        return .{ .index = self.index.items, .value = self.value.items };
    }
};
const RareBooleans = struct {
    index: std.ArrayListUnmanaged(i64) = .empty,

    fn data(self: *const RareBooleans) S.RareBooleanData {
        return .{ .index = self.index.items };
    }
};

/// One document's tables while it is visited.
const Tables = struct {
    parent_index: std.ArrayListUnmanaged(i64) = .empty,
    node_type: std.ArrayListUnmanaged(i64) = .empty,
    node_name: std.ArrayListUnmanaged(i64) = .empty,
    node_value: std.ArrayListUnmanaged(i64) = .empty,
    backend_node_id: std.ArrayListUnmanaged(i64) = .empty,
    attributes: std.ArrayListUnmanaged([]const i64) = .empty,
    shadow_root_type: RareStrings = .{},
    text_value: RareStrings = .{},
    input_value: RareStrings = .{},
    input_checked: RareBooleans = .{},
    option_selected: RareBooleans = .{},
    content_document_index: RareIntegers = .{},
    pseudo_type: RareStrings = .{},
    pseudo_identifier: RareStrings = .{},
    is_clickable: RareBooleans = .{},
    current_source_url: RareStrings = .{},
    origin_url: RareStrings = .{},
    // The layout tree (LayoutTreeSnapshot) and the text boxes.
    layout_node_index: std.ArrayListUnmanaged(i64) = .empty,
    layout_styles: std.ArrayListUnmanaged([]const i64) = .empty,
    layout_bounds: std.ArrayListUnmanaged([]const f64) = .empty,
    layout_text: std.ArrayListUnmanaged(i64) = .empty,
    stacking_contexts: RareBooleans = .{},
    paint_orders: std.ArrayListUnmanaged(i64) = .empty,
    offset_rects: std.ArrayListUnmanaged([]const f64) = .empty,
    client_rects: std.ArrayListUnmanaged([]const f64) = .empty,
    scroll_rects: std.ArrayListUnmanaged([]const f64) = .empty,
    blended_background_colors: std.ArrayListUnmanaged(i64) = .empty,
    text_color_opacities: std.ArrayListUnmanaged(f64) = .empty,
    box_layout_index: std.ArrayListUnmanaged(i64) = .empty,
    box_bounds: std.ArrayListUnmanaged([]const f64) = .empty,
    box_start: std.ArrayListUnmanaged(i64) = .empty,
    box_length: std.ArrayListUnmanaged(i64) = .empty,
};

/// A row of the layout tree (LayoutTreeSnapshot).
const LayoutRow = struct {
    node: i64,
    styles: []const i64,
    /// In the viewport.
    bounds: platform.Rect,
    /// The string of a text.
    text: i64 = -1,
    /// Those of an element, or of a pseudo-element: a text has none.
    metrics: ?platform.BoxMetrics = null,
    scrolled: platform.Point = .{},
};

const Capture = struct {
    session: *PageSession,
    arena: Allocator,
    ids: *NodeIds,
    properties: []const css.properties.Property,
    include_paint_order: bool,
    include_dom_rects: bool,
    include_blended_background_colors: bool,
    include_text_color_opacities: bool,
    strings: std.ArrayListUnmanaged([]const u8) = .empty,
    string_table: std.StringHashMapUnmanaged(i64) = .empty,
    /// document_order_map_: each inspected document's index in `documents`.
    document_order: std.AutoHashMapUnmanaged(usize, i64) = .empty,
    documents: std.ArrayListUnmanaged(S.DocumentSnapshot) = .empty,
    /// The Window of the document that is visited, and how far that is scrolled:
    /// from the viewport's coordinates to its own.
    window: ?*runtime.Instance = null,
    scrolled: platform.Point = .{},
    /// The element whose `scrollLeft` and `scrollTop` are the viewport's (CSSOM
    /// View 4.1, scrollingElement).
    scroller: ?*runtime.Instance = null,

    /// InspectorDOMSnapshotAgent::AddString: the string's index in the
    /// shared table, added on first sight; -1 for the empty string.
    fn addString(self: *Capture, string: []const u8) Allocator.Error!i64 {
        if (string.len == 0) return -1;
        if (self.string_table.get(string)) |index| return index;
        const copy = try self.arena.dupe(u8, string);
        const index: i64 = @intCast(self.strings.items.len);
        try self.strings.append(self.arena, copy);
        try self.string_table.put(self.arena, copy, index);
        return index;
    }

    /// SetRare for string data.
    fn rareString(self: *Capture, data: *RareStrings, index: i64, value: []const u8) Allocator.Error!void {
        try data.index.append(self.arena, index);
        try data.value.append(self.arena, try self.addString(value));
    }

    /// InspectorDOMSnapshotAgent::VisitDocument: the document's own fields,
    /// then every node of its flat tree in DOMTreeIterator's order - a node,
    /// its pseudo-elements, then its flat-tree children - each node's
    /// parent index the row of its flat-tree parent.
    fn visitDocument(self: *Capture, inspected: Inspected) !void {
        const arena = self.arena;
        const document = inspected.document;
        // GitHub #597: every style the document's capture reads (each
        // node's computed styles, its pseudo-elements, its layout's), through
        // one reader.
        var styles = dom.style.engine.TreeStyleReader.init(self.session.allocator);
        defer styles.deinit();
        const styles_scope = styles.open(document);
        defer styles_scope.close();
        self.window = frames.windowOf(inspected.bc);
        self.scroller = interfaces.Document.get_scrollingElement(document) catch null;
        self.scrolled = if (self.window) |w| .{ .x = interfaces.Window.get_scrollX(w) catch 0, .y = interfaces.Window.get_scrollY(w) catch 0 } else .{};
        var t: Tables = .{};
        const doctype = interfaces.Document.get_doctype(document) catch null;
        var snapshot: S.DocumentSnapshot = .{
            .documentURL = try self.addString(documentUrlOf(document)),
            .baseURL = try self.addString(documentBaseUrlOf(document)),
            .title = try self.addString(try dupeString(arena, document, interfaces.Document.get_title(document))),
            .contentLanguage = try self.addString(dom.document_language.get(document) orelse ""),
            .encodingName = try self.addString(try dupeString(arena, document, interfaces.Document.get_characterSet(document))),
            .frameId = try self.addString(self.session.frameId(inspected.bc.id).slice()),
            .publicId = try self.addString(if (doctype) |d| try dupeString(arena, d, interfaces.DocumentType.get_publicId(d)) else ""),
            .systemId = try self.addString(if (doctype) |d| try dupeString(arena, d, interfaces.DocumentType.get_systemId(d)) else ""),
            .nodes = .{},
            .layout = .{ .nodeIndex = &.{}, .styles = &.{}, .bounds = &.{}, .text = &.{}, .stackingContexts = .{ .index = &.{} } },
            .textBoxes = .{ .layoutIndex = &.{}, .bounds = &.{}, .start = &.{}, .length = &.{} },
        };
        // The layout viewport's (document->View()->LayoutViewport()), left out
        // for a document with no view.
        if (platform.capabilities.layout != .unsupported) if (interfaces.Document.get_documentElement(document) catch null) |root| if (html.layout_reads.layoutBox(root)) |box| {
            snapshot.scrollOffsetX = self.scrolled.x;
            snapshot.scrollOffsetY = self.scrolled.y;
            snapshot.contentWidth = @round(box.scroll_width);
            snapshot.contentHeight = @round(box.scroll_height);
        };

        var stack: std.ArrayListUnmanaged(struct { node: *runtime.Instance, parent: i64, around: ?*runtime.Instance }) = .empty;
        var children: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        try stack.append(arena, .{ .node = document, .parent = -1, .around = null });
        while (stack.pop()) |pending| {
            const index = try self.visitNode(&t, pending.node, pending.parent, pending.around);
            children.clearRetainingCapacity();
            try flatChildren(arena, pending.node, &children);
            var i = children.items.len;
            while (i > 0) {
                i -= 1;
                try stack.append(arena, .{ .node = children.items[i], .parent = index, .around = pending.node });
            }
        }

        snapshot.nodes = .{
            .parentIndex = t.parent_index.items,
            .nodeType = t.node_type.items,
            .shadowRootType = t.shadow_root_type.data(),
            .nodeName = t.node_name.items,
            .nodeValue = t.node_value.items,
            .backendNodeId = t.backend_node_id.items,
            .attributes = t.attributes.items,
            .textValue = t.text_value.data(),
            .inputValue = t.input_value.data(),
            .inputChecked = t.input_checked.data(),
            .optionSelected = t.option_selected.data(),
            .contentDocumentIndex = t.content_document_index.data(),
            .pseudoType = t.pseudo_type.data(),
            .pseudoIdentifier = t.pseudo_identifier.data(),
            .isClickable = t.is_clickable.data(),
            .currentSourceURL = t.current_source_url.data(),
            .originURL = t.origin_url.data(),
        };
        snapshot.layout = .{
            .nodeIndex = t.layout_node_index.items,
            .styles = t.layout_styles.items,
            .bounds = t.layout_bounds.items,
            .text = t.layout_text.items,
            .stackingContexts = t.stacking_contexts.data(),
            .paintOrders = if (self.include_paint_order) t.paint_orders.items else null,
            .offsetRects = if (self.include_dom_rects) t.offset_rects.items else null,
            .clientRects = if (self.include_dom_rects) t.client_rects.items else null,
            .scrollRects = if (self.include_dom_rects) t.scroll_rects.items else null,
            .blendedBackgroundColors = if (self.include_blended_background_colors) t.blended_background_colors.items else null,
            .textColorOpacities = if (self.include_text_color_opacities) t.text_color_opacities.items else null,
        };
        snapshot.textBoxes = .{
            .layoutIndex = t.box_layout_index.items,
            .bounds = t.box_bounds.items,
            .start = t.box_start.items,
            .length = t.box_length.items,
        };
        try self.documents.append(arena, snapshot);
    }

    /// InspectorDOMSnapshotAgent::VisitNode: the node's row (made before
    /// its children's, so parents come first), its layout tree entry, its
    /// rare data, then its pseudo-elements' rows. Returns its row. `around` is
    /// what it is in in the flat tree.
    fn visitNode(self: *Capture, t: *Tables, node: *runtime.Instance, parent_index: i64, around: ?*runtime.Instance) !i64 {
        const arena = self.arena;
        const node_type = nodeTypeOf(node);
        const index: i64 = @intCast(t.node_name.items.len);
        try t.parent_index.append(arena, parent_index);
        try t.node_type.append(arena, node_type);
        try t.node_name.append(arena, try self.addString(try nodeNameOf(arena, node)));
        try t.node_value.append(arena, try self.addString(nodeValueOf(node, node_type)));
        if (containingShadowRoot(node)) |root| try self.rareString(&t.shadow_root_type, index, @tagName(shadowRootTypeOf(root)));
        const backend_id = try self.ids.idOf(node);
        try t.backend_node_id.append(arena, backend_id);
        try t.attributes.append(arena, try self.attributeIndexes(node));
        try self.buildLayoutTreeNode(t, node, index, around);

        // "In common cases, it is implicit that a child node would have the
        // same origin url as its parent, so no need to mark twice."
        if (originToMark(self.session, node, backend_id)) |url| try self.rareString(&t.origin_url, index, url);

        if (willRespondToMouseClickEvents(node, 0)) try t.is_clickable.index.append(arena, index);

        if (node_type != node_types.element) return index;
        if (dom_domain.contentNavigableOf(self.session, node)) |bc| {
            if (frames.documentOf(bc)) |content| {
                if (self.document_order.get(@intFromPtr(content))) |order| {
                    try t.content_document_index.index.append(arena, index);
                    try t.content_document_index.value.append(arena, order);
                }
            }
        }
        const forms = html.form_associated;
        if (forms.isTextArea(node)) {
            try self.rareString(&t.text_value, index, try dupeString(arena, node, interfaces.HTMLTextAreaElement.get_value(node)));
        }
        if (forms.isInput(node)) {
            try self.rareString(&t.input_value, index, try dupeString(arena, node, interfaces.HTMLInputElement.get_value(node)));
            if (isCheckable(node) and (interfaces.HTMLInputElement.get_checked(node) catch false)) {
                try t.input_checked.index.append(arena, index);
            }
        }
        if (isHtml(node, "option") and (interfaces.HTMLOptionElement.get_selected(node) catch false)) {
            try t.option_selected.index.append(arena, index);
        }
        try self.visitPseudoElements(t, node, index);
        if (isHtml(node, "img")) {
            try self.rareString(&t.current_source_url, index, try dupeUsv(arena, node, interfaces.HTMLImageElement.get_currentSrc(node)));
        }
        return index;
    }

    /// InspectorDOMSnapshotAgent::VisitPseudoElements: each pseudo-element
    /// of `element` that exists, as a row of its own whose parent is the
    /// element's - an element named "::before" and the like, with no
    /// attributes, its pseudoType set (VisitNode for a PseudoElement), and its
    /// layout tree entries. None has an origin, or listeners; it is never
    /// editable (HasEditableLevel), so it never responds to clicks.
    fn visitPseudoElements(self: *Capture, t: *Tables, element: *runtime.Instance, parent_index: i64) !void {
        const arena = self.arena;
        var buffer: [3]dom_domain.PseudoKind = undefined;
        const shadow_root = containingShadowRoot(element);
        for (pseudoKindsOf(element, true, &buffer)) |kind| {
            const index: i64 = @intCast(t.node_name.items.len);
            try t.parent_index.append(arena, parent_index);
            try t.node_type.append(arena, node_types.element);
            try t.node_name.append(arena, try self.addString(kind.name));
            try t.node_value.append(arena, -1);
            if (shadow_root) |root| try self.rareString(&t.shadow_root_type, index, @tagName(shadowRootTypeOf(root)));
            try t.backend_node_id.append(arena, try self.ids.idOfPseudo(element, kind.kind));
            try t.attributes.append(arena, &.{});
            try self.rareString(&t.pseudo_type, index, @tagName(kind.pseudo_type));
            if (platform.capabilities.layout != .unsupported) try self.pseudoRows(t, element, kind, index);
        }
    }

    /// BuildArrayForElementAttributes: [name, value, ...] as string indexes
    /// (QualifiedName::ToString and the value); empty for a non-element.
    fn attributeIndexes(self: *Capture, node: *runtime.Instance) Allocator.Error![]const i64 {
        const names = (try dom_domain.attributesOf(self.arena, node)) orelse return &.{};
        const out = try self.arena.alloc(i64, names.len);
        for (names, out) |name, *index| index.* = try self.addString(name);
        return out;
    }

    /// InspectorDOMSnapshotAgent::BuildLayoutTreeNode for a node with a
    /// layout box: its entry, and a text's boxes. Read only through
    /// html.layout_reads, and kept to what those reads give: no stacking
    /// contexts, paint orders or blended colors (no read; Blink's values for
    /// a layer it did not find: paint order 0, no color, opacity 1).
    fn buildLayoutTreeNode(self: *Capture, t: *Tables, node: *runtime.Instance, node_index: i64, around: ?*runtime.Instance) !void {
        if (platform.capabilities.layout == .unsupported) return;
        const arena = self.arena;
        switch (nodeTypeOf(node)) {
            node_types.element => {
                if (!html.layout_reads.isShown(node)) return;
                const metrics = html.layout_reads.layoutBox(node) orelse return;
                const rects = try html.layout_reads.clientRects(node, arena);
                // A line break is a text of its own in Blink (LayoutBR).
                const is_break = rects.len != 0 and isHtml(node, "br");
                const row = try self.addRow(t, .{
                    .node = node_index,
                    .styles = try self.stylesFor(node, null),
                    .bounds = unionOf(rects),
                    .text = if (is_break) try self.addString("\n") else -1,
                    .metrics = metrics,
                    // As `scrollLeft` and `scrollTop` say, which would ask for the style again.
                    .scrolled = if (node == self.scroller) self.scrolled else html.layout_reads.scrollPosition(node),
                });
                if (is_break) try self.addTextBoxes(t, row, "\n", &.{.{ .rect = rects[0], .first = 0, .last = 1 }});
            },
            node_types.text, node_types.cdata_section => {
                const holder = around orelse return;
                if (nodeTypeOf(holder) != node_types.element) return;
                const data = dom.character_data.dataOf(node) orelse return;
                const boxes = try html.layout_reads.textBoxes(node, .none, arena);
                // (A drawing knows of a text only where its letters are.)
                if (boxes.len == 0 and !html.layout_reads.isShown(node)) return;
                const row = try self.addRow(t, .{
                    .node = node_index,
                    .styles = try self.stylesFor(holder, null),
                    // With the hyphens that its lines end with, which are in no box.
                    .bounds = unionOf(try html.layout_reads.textRects(node, 0, data.len, arena)),
                    .text = try self.textIn(holder, null, node, data),
                });
                try self.addTextBoxes(t, row, data, boxes);
            },
            // The viewport's own (LayoutView).
            node_types.document => {
                const window = self.window orelse return;
                _ = try self.addRow(t, .{ .node = node_index, .styles = &.{}, .bounds = .{
                    .x = -self.scrolled.x,
                    .y = -self.scrolled.y,
                    .width = @floatFromInt(interfaces.Window.get_innerWidth(window) catch return),
                    .height = @floatFromInt(interfaces.Window.get_innerHeight(window) catch return),
                } });
            },
            else => {},
        }
    }

    /// The layout tree entries of a pseudo-element that has a box: its own, and
    /// that of the text that it generates.
    fn pseudoRows(self: *Capture, t: *Tables, element: *runtime.Instance, kind: dom_domain.PseudoKind, node_index: i64) !void {
        const arena = self.arena;
        const pseudo: dom.layout_source.Pseudo = @fromBackingInt(kind.kind);
        const metrics, const rects = (try html.layout_reads.pseudoBox(element, pseudo, arena)) orelse return;
        const styles = try self.stylesFor(element, kind.name);
        var row: LayoutRow = .{ .node = node_index, .styles = styles, .bounds = unionOf(rects), .metrics = metrics };
        _ = try self.addRow(t, row);
        const boxes = try html.layout_reads.textBoxes(element, pseudo, arena);
        if (boxes.len == 0) return;
        const data = try arena.dupe(u8, html.layout_reads.generatedText(element, pseudo));
        if (boxes[boxes.len - 1].last > data.len) return;
        row.bounds = boxes[0].rect;
        for (boxes[1..]) |box| row.bounds = joined(row.bounds, box.rect);
        row.text = try self.textIn(element, kind.name, element, data);
        try self.addTextBoxes(t, try self.addRow(t, row), data, boxes);
    }

    /// A row of the layout tree, its bounds in document coordinates
    /// (RectInDocument), and the rects and colors that were asked for. Returns
    /// its place.
    fn addRow(self: *Capture, t: *Tables, row: LayoutRow) !i64 {
        const arena = self.arena;
        const index: i64 = @intCast(t.layout_node_index.items.len);
        try t.layout_node_index.append(arena, row.node);
        try t.layout_styles.append(arena, row.styles);
        try t.layout_bounds.append(arena, try self.inDocument(row.bounds));
        try t.layout_text.append(arena, row.text);
        if (self.include_dom_rects) {
            // What the element's own members say, whole pixels: offsetLeft and the like.
            const metrics = row.metrics;
            try t.offset_rects.append(arena, if (metrics) |m| try wholeArray(arena, m.offset) else &.{});
            try t.client_rects.append(arena, if (metrics) |m| try wholeArray(arena, m.client) else &.{});
            // (An inline box scrolls nothing, and is said to have no such area.)
            const scrolls = if (metrics) |m| !m.flags.inline_box else false;
            const area: [2]f64 = if (scrolls) .{ @round(metrics.?.scroll_width), @round(metrics.?.scroll_height) } else .{ 0, 0 };
            try t.scroll_rects.append(arena, if (metrics != null) try rectArray(arena, row.scrolled.x, row.scrolled.y, area[0], area[1]) else &.{});
        }
        if (self.include_blended_background_colors) try t.blended_background_colors.append(arena, -1);
        if (self.include_text_color_opacities) try t.text_color_opacities.append(arena, 1);
        if (self.include_paint_order) try t.paint_orders.append(arena, 0);
        return index;
    }

    /// The boxes of the text `data` in row `row` (TextBoxSnapshot): each with
    /// where it begins and how long it is, in UTF-16 code units.
    fn addTextBoxes(self: *Capture, t: *Tables, row: i64, data: []const u8, boxes: []const platform.TextBox) !void {
        const arena = self.arena;
        const units = html.form_associated.utf16Length;
        var at: usize = 0;
        var start: i64 = 0;
        for (boxes) |box| {
            const length: i64 = units(data[box.first..box.last]);
            start += units(data[at..box.first]);
            try t.box_layout_index.append(arena, row);
            try t.box_bounds.append(arena, try self.inDocument(box.rect));
            try t.box_start.append(arena, start);
            try t.box_length.append(arena, length);
            start += length;
            at = box.last;
        }
    }

    /// The string of a text as the style of what it is in has it
    /// (LayoutText::TransformedText); `node` is where its language is found.
    fn textIn(self: *Capture, element: *runtime.Instance, pseudo: ?[]const u8, node: *runtime.Instance, data: []const u8) !i64 {
        const held = (try dom.style.engine.computedStyle(element, pseudo)) orelse return self.addString(data);
        defer held.release();
        return self.addString(try html.inner_text.transformedText(self.arena, data, held.style, node));
    }

    /// `rect` of the viewport in document coordinates.
    fn inDocument(self: *const Capture, rect: platform.Rect) Allocator.Error![]const f64 {
        return rectArray(self.arena, rect.x + self.scrolled.x, rect.y + self.scrolled.y, rect.width, rect.height);
    }

    /// BuildStylesForNode: the requested properties' resolved values, as
    /// string indexes (-1 where there is none), for an element or its
    /// pseudo-element. A text has those of the element that it is in.
    fn stylesFor(self: *Capture, element: *runtime.Instance, pseudo: ?[]const u8) ![]const i64 {
        const out = try self.arena.alloc(i64, self.properties.len);
        @memset(out, -1);
        const held = (try dom.style.engine.computedStyle(element, pseudo)) orelse return out;
        defer held.release();
        for (self.properties, out) |property, *index| {
            const value = (try resolvedValue(self.arena, element, pseudo, held.style, property)) orelse continue;
            index.* = try self.addString(value);
        }
        return out;
    }
};

fn rectArray(arena: Allocator, x: f64, y: f64, width: f64, height: f64) Allocator.Error![]const f64 {
    const out = try arena.alloc(f64, 4);
    out[0..4].* = .{ x, y, width, height };
    return out;
}

/// `rectArray` of whole pixels, as offsetWidth and clientWidth are.
fn wholeArray(arena: Allocator, rect: platform.Rect) Allocator.Error![]const f64 {
    return rectArray(arena, @round(rect.x), @round(rect.y), @round(rect.width), @round(rect.height));
}

/// The smallest rectangle around `rects`; one of no size at 0, 0 around none.
fn unionOf(rects: []const platform.Rect) platform.Rect {
    if (rects.len == 0) return .{};
    var out = rects[0];
    for (rects[1..]) |rect| out = joined(out, rect);
    return out;
}

fn joined(a: platform.Rect, b: platform.Rect) platform.Rect {
    const left = @min(a.x, b.x);
    const top = @min(a.y, b.y);
    return .{ .x = left, .y = top, .width = @max(a.x + a.width, b.x + b.width) - left, .height = @max(a.y + a.height, b.y + b.height) - top };
}

/// The origin URL a snapshot marks on `node` (VisitNode): its recorded URL,
/// unless its parent's recorded URL is the same.
fn originToMark(session: *PageSession, node: *runtime.Instance, backend_id: i64) ?[]const u8 {
    const s = &session.states.DOMSnapshot;
    if (s.origin_urls.count() == 0) return null;
    const url = s.origin_urls.get(backend_id) orelse return null;
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return url;
    const ids = dom_domain.nodeIds(session) orelse return url;
    const parent_id = ids.idOf(parent) catch return url;
    const parent_url = s.origin_urls.get(parent_id) orelse return url;
    return if (std.mem.eql(u8, parent_url, url)) null else url;
}

/// InspectorDOMSnapshotAgent::captureSnapshot: the names of the computed
/// styles checked, then each inspected frame's document - their order
/// recorded first, for frame owners' contentDocumentIndex - visited into one
/// string table.
pub fn captureSnapshot(session: *PageSession, params: S.captureSnapshot.Params) !S.captureSnapshot.Result {
    const arena = session.arena.?;
    if (frames.navigable(session, session.tab) == null) return session.fail("Document is not available");
    const inspected = try inspectedFrames(session, arena);
    if (inspected.len == 0) return session.fail("Document is not available");
    const ids = dom_domain.nodeIds(session) orelse return error.OutOfMemory;
    var capture: Capture = .{
        .session = session,
        .arena = arena,
        .ids = ids,
        .properties = try propertiesOf(session, arena, params.computedStyles),
        .include_paint_order = params.includePaintOrder orelse false,
        .include_dom_rects = params.includeDOMRects orelse false,
        .include_blended_background_colors = params.includeBlendedBackgroundColors orelse false,
        .include_text_color_opacities = params.includeTextColorOpacities orelse false,
    };
    for (inspected) |frame| {
        try capture.document_order.put(arena, @intFromPtr(frame.document), @intCast(capture.document_order.count()));
    }
    // "Update layout and pre-paint before traversal of document so that we
    // inspect a current and consistent state of all trees" (Blink a6e8c3b5f839,
    // the same place): an update enters the document's realm, and a walk holds
    // back the teardowns there (GitHub #1571).
    for (inspected) |frame| if (interfaces.Document.get_documentElement(frame.document) catch null) |root| dom.style.engine.updateStyleForRead(root);
    for (inspected) |frame| try capture.visitDocument(frame);
    return .{ .documents = capture.documents.items, .strings = capture.strings.items };
}

// ============================================================================
// getSnapshot (LegacyDOMSnapshotAgent)
// ============================================================================

const Legacy = struct {
    session: *PageSession,
    arena: Allocator,
    ids: *NodeIds,
    include_event_listeners: bool,
    nodes: std.ArrayListUnmanaged(S.DOMNode) = .empty,
    /// Each node's childNodeIndexes and pseudoElementIndexes as they fill.
    children: std.ArrayListUnmanaged(std.ArrayListUnmanaged(i64)) = .empty,
    pseudos: std.ArrayListUnmanaged(std.ArrayListUnmanaged(i64)) = .empty,
    has_children: std.ArrayListUnmanaged(bool) = .empty,

    const Role = enum { root, child, pseudo, content_document };
    const Item = struct {
        node: *runtime.Instance,
        /// The pseudo-element of `node` this item is, if it is one.
        pseudo: ?dom_domain.PseudoKind = null,
        parent: i64 = -1,
        role: Role = .root,
    };

    /// LegacyDOMSnapshotAgent::VisitNode over the whole tree from
    /// `document`, in its recursion's order - a node; its frame's document,
    /// whole; its pseudo-elements; its flat-tree children - with a stack
    /// of its own: each node's index is its place in that order.
    fn visitTree(self: *Legacy, document: *runtime.Instance) !void {
        const arena = self.arena;
        // GitHub #597: the pseudo-elements each element generates are read
        // from its style, through one reader for the walk.
        var styles = dom.style.engine.TreeStyleReader.init(self.session.allocator);
        defer styles.deinit();
        const styles_scope = styles.open(document);
        defer styles_scope.close();
        var stack: std.ArrayListUnmanaged(Item) = .empty;
        var children: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        try stack.append(arena, .{ .node = document });
        while (stack.pop()) |item| {
            const index: i64 = @intCast(self.nodes.items.len);
            switch (item.role) {
                .root => {},
                .child => try self.children.items[@intCast(item.parent)].append(arena, index),
                .pseudo => try self.pseudos.items[@intCast(item.parent)].append(arena, index),
                .content_document => self.nodes.items[@intCast(item.parent)].contentDocumentIndex = index,
            }
            if (item.pseudo) |kind| {
                try self.visitPseudo(item.node, kind);
                continue;
            }
            const content = try self.visitNode(item.node);
            // What it visits next, pushed last-first.
            children.clearRetainingCapacity();
            try flatChildren(arena, item.node, &children);
            self.has_children.items[@intCast(index)] = children.items.len != 0;
            var i = children.items.len;
            while (i > 0) {
                i -= 1;
                try stack.append(arena, .{ .node = children.items[i], .parent = index, .role = .child });
            }
            if (nodeTypeOf(item.node) == node_types.element) {
                var buffer: [3]dom_domain.PseudoKind = undefined;
                const kinds = pseudoKindsOf(item.node, false, &buffer);
                var k = kinds.len;
                while (k > 0) {
                    k -= 1;
                    try stack.append(arena, .{ .node = item.node, .pseudo = kinds[k], .parent = index, .role = .pseudo });
                }
            }
            if (content) |doc| try stack.append(arena, .{ .node = doc, .parent = index, .role = .content_document });
        }
        for (self.nodes.items, 0..) |*node, i| {
            if (self.has_children.items[i]) node.childNodeIndexes = self.children.items[i].items;
            if (self.pseudos.items[i].items.len != 0) node.pseudoElementIndexes = self.pseudos.items[i].items;
        }
    }

    fn append(self: *Legacy, value: S.DOMNode) !void {
        try self.nodes.append(self.arena, value);
        try self.children.append(self.arena, .empty);
        try self.pseudos.append(self.arena, .empty);
        try self.has_children.append(self.arena, false);
    }

    /// LegacyDOMSnapshotAgent::VisitNode's own fields for `node`; returns a
    /// frame owner's content document, which it visits next.
    fn visitNode(self: *Legacy, node: *runtime.Instance) !?*runtime.Instance {
        const arena = self.arena;
        const session = self.session;
        const node_type = nodeTypeOf(node);
        const backend_id = try self.ids.idOf(node);
        var value: S.DOMNode = .{
            .nodeType = node_type,
            .nodeName = try nodeNameOf(arena, node),
            .nodeValue = try arena.dupe(u8, nodeValueOf(node, node_type)),
            .backendNodeId = backend_id,
        };
        if (originToMark(session, node, backend_id)) |url| value.originURL = url;
        // VisitLayoutTreeNode: no layout tree entry without a layout box.
        if (willRespondToMouseClickEvents(node, 0)) value.isClickable = true;
        if (self.include_event_listeners) value.eventListeners = try eventListenersOf(session, arena, node, backend_id);

        var content_document: ?*runtime.Instance = null;
        switch (node_type) {
            node_types.element => {
                const attributes = (try dom_domain.attributesOf(arena, node)) orelse &.{};
                if (attributes.len != 0) {
                    const pairs = try arena.alloc(S.NameValue, attributes.len / 2);
                    for (pairs, 0..) |*pair, i| pair.* = .{ .name = attributes[2 * i], .value = attributes[2 * i + 1] };
                    value.attributes = pairs;
                }
                if (dom_domain.contentNavigableOf(session, node)) |bc| {
                    value.frameId = try arena.dupe(u8, session.frameId(bc.id).slice());
                    content_document = frames.documentOf(bc);
                }
                if (interfaces.Node.get_parentNode(node) catch null) |parent| {
                    if (nodeTypeOf(parent) == node_types.document) {
                        if (dom_domain.frameOfDocument(session, parent)) |bc| value.frameId = try arena.dupe(u8, session.frameId(bc.id).slice());
                    }
                }
                const forms = html.form_associated;
                if (forms.isTextArea(node)) value.textValue = try dupeString(arena, node, interfaces.HTMLTextAreaElement.get_value(node));
                if (forms.isInput(node)) {
                    value.inputValue = try dupeString(arena, node, interfaces.HTMLInputElement.get_value(node));
                    if (isCheckable(node)) value.inputChecked = interfaces.HTMLInputElement.get_checked(node) catch false;
                }
                if (isHtml(node, "option")) value.optionSelected = interfaces.HTMLOptionElement.get_selected(node) catch false;
                if (isHtml(node, "img")) value.currentSourceURL = try dupeUsv(arena, node, interfaces.HTMLImageElement.get_currentSrc(node));
            },
            node_types.document => {
                value.documentURL = try arena.dupe(u8, documentUrlOf(node));
                value.baseURL = try arena.dupe(u8, documentBaseUrlOf(node));
                if (dom.document_language.get(node)) |language| value.contentLanguage = try arena.dupe(u8, language);
                value.documentEncoding = try dupeString(arena, node, interfaces.Document.get_characterSet(node));
                if (dom_domain.frameOfDocument(session, node)) |bc| value.frameId = try arena.dupe(u8, session.frameId(bc.id).slice());
                // TODO(#53): scrollOffsetX/Y, the layout viewport's.
            },
            node_types.document_type => {
                value.publicId = try dupeString(arena, node, interfaces.DocumentType.get_publicId(node));
                value.systemId = try dupeString(arena, node, interfaces.DocumentType.get_systemId(node));
            },
            else => {},
        }
        if (containingShadowRoot(node)) |root| value.shadowRootType = shadowRootTypeOf(root);
        try self.append(value);
        return content_document;
    }

    /// VisitNode for a pseudo-element: "::before" or "::after", its
    /// pseudoType, no attributes, children or listeners.
    fn visitPseudo(self: *Legacy, element: *runtime.Instance, kind: dom_domain.PseudoKind) !void {
        var value: S.DOMNode = .{
            .nodeType = node_types.element,
            .nodeName = kind.name,
            .nodeValue = "",
            .backendNodeId = try self.ids.idOfPseudo(element, kind.kind),
            .pseudoType = kind.pseudo_type,
        };
        if (containingShadowRoot(element)) |root| value.shadowRootType = shadowRootTypeOf(root);
        try self.append(value);
    }
};

/// The listeners getSnapshot reports for `node`: Blink's
/// InspectorDOMDebuggerAgent::CollectEventListeners for the node itself,
/// reported for all contexts, then BuildObjectsForEventListeners with no
/// object group - capture listeners first, no handler objects, each naming
/// the node. Null when it has none, or when its document has no frame.
fn eventListenersOf(session: *PageSession, arena: Allocator, node: *runtime.Instance, backend_id: i64) !?[]const protocol.DOMDebugger.EventListener {
    if (comptime !(contexts.have_inspector and @hasDecl(engine, "inspectorFunctionLocation"))) return null;
    const document = nodeDocumentOf(node) orelse return null;
    if (dom_domain.frameOfDocument(session, document) == null) return null;
    const snap = try dom.event_listener_types.snapshotListeners(node, session.allocator);
    defer dom.event_listener_types.deinitSnapshot(session.allocator, snap);
    var out: std.ArrayListUnmanaged(protocol.DOMDebugger.EventListener) = .empty;
    for ([_]bool{ true, false }) |want_capture| {
        for (snap) |entry| {
            if (entry.capture != want_capture) continue;
            const realm = entry.context orelse node.ctx;
            const location = (engine.inspectorFunctionLocation(realm, entry.handler.borrow()) catch null) orelse continue;
            defer location.deinit();
            try out.append(arena, .{
                .type = try arena.dupe(u8, entry.event_type),
                .useCapture = entry.capture,
                .passive = entry.passive,
                .once = entry.once,
                .scriptId = try std.fmt.allocPrint(arena, "{d}", .{location.script_id}),
                .lineNumber = location.line_number,
                .columnNumber = location.column_number,
                .backendNodeId = backend_id,
            });
        }
    }
    if (out.items.len == 0) return null;
    return out.items;
}

/// InspectorDOMSnapshotAgent::getSnapshot -> LegacyDOMSnapshotAgent::
/// GetSnapshot: the main frame's document, its frames' documents within it,
/// as one flat list. The style filter keeps the names it knows (no error);
/// styles hang off layout tree nodes, which only a node with a layout box
/// has (none here: no layout read). Paint orders are layout's too.
/// includeUserAgentShadowTree changes nothing here: Crane's form controls
/// have no user-agent shadow trees.
pub fn getSnapshot(session: *PageSession, params: S.getSnapshot.Params) !S.getSnapshot.Result {
    const arena = session.arena.?;
    const document = dom_domain.topDocument(session) orelse return session.fail("Document is not available");
    const ids = dom_domain.nodeIds(session) orelse return error.OutOfMemory;
    var legacy: Legacy = .{
        .session = session,
        .arena = arena,
        .ids = ids,
        .include_event_listeners = params.includeEventListeners orelse false,
    };
    try legacy.visitTree(document);
    return .{ .domNodes = legacy.nodes.items, .layoutTreeNodes = &.{}, .computedStyles = &.{} };
}

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// InspectorDOMSnapshotAgent::Restore: an enabled agent is enabled again
/// (EnableAndReset: a new, empty origin map).
pub const Kept = struct { enabled: bool = false };

pub fn keep(session: *PageSession, _: Allocator) Allocator.Error!Kept {
    return .{ .enabled = session.states.DOMSnapshot.enabled };
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    if (kept.enabled) _ = enable(session, .{}) catch {};
}
