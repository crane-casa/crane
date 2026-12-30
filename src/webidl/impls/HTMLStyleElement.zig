//! Implementation for HTMLStyleElement interface
//!
//! Spec: HTML Standard § 4.2.6 The style element
//! https://html.spec.whatwg.org/multipage/semantics.html#the-style-element
//!
//! "Update a style block" itself is src/html/style_block.zig, which an SVG
//! style element runs too; what is here is the times it runs: when the
//! element becomes connected or disconnected, when its children change, and
//! - for an element the HTML parser made - when the parser pops it off the
//! stack of open elements, and not before (`dom.style_sheet_owners`). Each
//! update makes a new style sheet; its critical subresources (its @import
//! rules), the load or error event after them, and the delay they put on
//! the document's load event are `style_sheet_loading`'s.
//!
//! Step 5, Content Security Policy's inline check, is
//! dom.csp_violations.shouldBlockInline; a blocked block fires `error`.
//!
//! Step 6 creates the element's CSS style sheet (dom.style.SheetRecord,
//! which the element owns and the document's style engine applies - lane
//! style1); step 2 removes it. `disabled` reads and sets its disabled flag.
//!
//! `sheet` is the sheet's CSSStyleSheet object (dom.style.objects), which
//! the element keeps until the sheet is removed. A style element the parser
//! made, or one whose blocking attribute says `render`, blocks rendering
//! until its critical subresources are obtained (style_sheet_loading). Critical imports of parser-created stylesheets block scripts.
//! HTML names the XML parser
//! too, but Crane has none (DOMParser's XML types are a TODO): only the HTML
//! parser drivers make style elements. The fragment parser's (innerHTML)
//! elements are not marked, and update as they are inserted and filled.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLStyleElement = interfaces.HTMLStyleElement;

// Everything the element reads of its HTMLElement, Element and Node state,
// it reads through the generated interfaces: no impl is named here. The
// load of its style sheet is HTML's (src/html/style_sheet_loading.zig).
const style_sheet_loading = @import("html").style_sheet_loading;
// "Update a style block", which an SVG style element runs too.
const style_block = @import("html").style_block;

// The hooks the element installs its steps into: the insertion, removing
// and children changed steps (DOM 4.2.3), and dom.style_sheet_owners - the
// load delay its style sheets put on their document, and the parser's word
// that it made and popped the element.
const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;
const NodeBase = dom_module.NodeBase;

const log = std.log.scoped(.style);

pub const State = HTMLStyleElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// The element's own state: its style block (src/html/style_block.zig),
/// which an SVG style element has too, and this kind's DOM steps.
pub const InternalState = struct {
    block: style_block.StyleBlock = .{},

    /// Kept by value in the element's own State (runtime.OwnState), as the
    /// style block it holds was: made when the element comes to a document,
    /// or when the parser makes it (`blockOf`).
    pub const embedded_in_state = true;
    pub const plain_teardown: dom_module.plain_teardown.Level = .nothing_until_made;

    /// Its HTML element insertion, removing and children changed steps, this
    /// kind's own (dom.node_steps; lane ins653, [ruling ins653-8]): the block
    /// is shared with the SVG style element, so the steps are declared here,
    /// on the state only this kind has.
    pub const node_steps: dom_module.node_steps.Steps = .{
        .insertion = &insertionSteps,
        .removing = &removingSteps,
        .children_changed = &childrenChangedSteps,
        .children_changed_in_clone = .once,
        .attribute_changed = .of(Stepped, attributeChangeSteps),
    };

    pub fn deinit(self: *InternalState) void {
        self.block.deinit();
    }
};

/// In this interface's own State, by value (runtime.OwnState): no block of
/// its own to leave behind, and the final sweep releases its sheet record
/// for an element no deinit reached (`sweepRemaining`, GH #411).
const Own = runtime.OwnState(State, InternalState);

/// The element's style block, or null while it has none: it has no sheet, and no parser is at it.
fn getInternal(instance: *runtime.Instance) ?*style_block.StyleBlock {
    const own = Own.get(instance) orelse return null;
    return &own.block;
}

/// The element's style block, made now where it has none.
fn blockOf(instance: *runtime.Instance) ?*style_block.StyleBlock {
    if (getInternal(instance)) |block| return block;
    const own = Own.create(instance) catch return null;
    own.* = .{};
    return &own.block;
}

/// `dom.teardown_sweeps`: the sheet record of every style element of
/// `scope` no deinit reached.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Own.deinitAllAndClear(scope);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom_module.style_sheet_owners.installLoadDelay(.{ .delays = &style_sheet_loading.delaysLoadEvent, .blocks_scripts = &style_sheet_loading.blocksScripts });
    dom_module.style_sheet_owners.installParserSteps(.{ .created = &createdByParser, .popped = &poppedByParser });
    dom_module.style_sheet_owners.installSheetRecord(&sheetOf);
    dom_module.attribute_change_steps.install("style", InternalState.node_steps.attribute_changed.?);
    // The CSS style sheet the element owns, which the style engine applies.
    dom_module.style.hooks.install(.{ .style_sheet_of = &sheetOf });
    dom_module.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// HTMLStyleElement's own teardown: its style sheets' loads end with it. The generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (getInternal(instance)) |internal| {
        style_sheet_loading.elementGone(instance, internal.load);
        style_block.removeSheet(internal);
    }
    Own.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

// ============================================================================
// Update a style block
// ============================================================================

/// dom.style's `style_sheet_of`.
fn sheetOf(element: *runtime.Instance) ?*dom_module.style.SheetRecord {
    const internal = getInternal(element) orelse return null;
    return internal.sheet;
}

/// The style element `node` is, if it is one: a brand check on its instance,
/// not its node name (which is "" for most elements).
fn styleOf(node: *NodeBase) ?*runtime.Instance {
    const ptr = instance_bridge.getInstance(node) orelse return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(ptr));
    return if (instance.stateAs(State) != null) instance else null;
}

/// "The element is not on the stack of open elements of an HTML parser or
/// XML parser, and it becomes connected". Called for every node inserted.
fn insertionSteps(node: *NodeBase) bool {
    if (node.node_type != 1 or !node.is_connected) return false;
    const instance = styleOf(node) orelse return false;
    const internal = blockOf(instance) orelse return false;
    if (internal.parser_inserting) return false;
    style_block.update(instance, internal);
    return true;
}

/// "... or disconnected". Called for every node removed.
fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    _ = old_parent;
    if (node.node_type != 1) return false;
    const instance = styleOf(node) orelse return false;
    const internal = getInternal(instance) orelse return false;
    if (internal.parser_inserting) return false;
    style_block.update(instance, internal);
    return true;
}

/// "The element's children changed steps run." Called for every parent
/// whose children change. In no document it has no sheet, and gets none.
fn childrenChangedSteps(parent: *NodeBase, _: dom_module.mutation.ChildrenChange) bool {
    if (parent.node_type != 1) return false;
    const instance = styleOf(parent) orelse return false;
    const internal = (if (parent.is_connected) blockOf(instance) else getInternal(instance)) orelse return false;
    if (internal.parser_inserting) return false;
    style_block.update(instance, internal);
    return true;
}

/// dom.style_sheet_owners: the HTML parser made `element`, whose text starts
/// at `start` in its document.
fn createdByParser(element: *runtime.Instance, start: ?dom_module.style_sheet_owners.Position) void {
    if (element.stateAs(State) == null) return;
    const internal = blockOf(element) orelse return;
    internal.parser_inserting = true;
    internal.start = start;
    internal.parser_document = interfaces.Node.get_ownerDocument(element) catch null;
    internal.parser_document_generation = if (internal.parser_document) |document| runtime.SlabAllocator.generationOf(document) else 0;
}

/// dom.style_sheet_owners: the parser has the element whole and takes it off
/// its stack (HTML 4.2.6, "update a style block").
fn poppedByParser(element: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    internal.parser_inserting = false;
    style_block.update(element, internal);
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { blocking, type, media };

fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, _: ?[]const u8, value: ?[]const u8) void {
    if (element.stateAs(State) == null) return;
    const none: style_block.StyleBlock = .{};
    const internal: *const style_block.StyleBlock = getInternal(element) orelse &none;
    // HTML 3.1.6: a render-blocking element whose blocking attribute no
    // longer makes it potentially render-blocking is unblocked.
    if (name == .blocking) {
        const parser_made = if (internal.parser_document) |d| (interfaces.Node.get_ownerDocument(element) catch null) == d else false;
        if (!style_sheet_loading.potentiallyRenderBlocking(element, parser_made)) dom_module.document_rendering.unblock(element);
        return;
    }
    // HTML lists no type change among the times "update a style block"
    // runs, but the browsers update the block when the type changes - Blink's
    // HTMLStyleElement::ParseAttribute, Gecko's HTMLStyleElement::AfterSetAttr
    // (UpdateStyleSheetInternal) - so a block whose type becomes text/css
    // gets its sheet and one whose type stops being it loses it
    // (html/semantics/document-metadata/the-style-element/style_type_change
    // .html; Chrome 157, Firefox 160 and Safari 27.2 pass). Golden rule 2.
    if (name == .type) {
        if (getInternal(element)) |block| if (!block.parser_inserting) style_block.update(element, block);
        return;
    }
    // The associated CSS style sheet's media follows the attribute.
    if (internal.sheet) |record| {
        record.setMedia(value orelse "") catch {};
        if (internal.sheet_document) |document| dom_module.style.sheetFlagsChanged(document, record);
    }
    if (interfaces.Node.get_ownerDocument(element) catch null) |document| style_sheet_loading.queueBlockingMayHaveEnded(document);
}

// ============================================================================
// Attributes
// ============================================================================

/// Getter for disabled: "If this does not have an associated CSS style
/// sheet, return false. If this's associated CSS style sheet's disabled flag
/// is set, return true. Return false."
pub fn get_disabled(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return false;
    const record = internal.sheet orelse return false;
    return record.disabled;
}

/// Setter for disabled: "If this does not have an associated CSS style
/// sheet, return. If the given value is true, set this's associated CSS
/// style sheet's disabled flag. Otherwise, unset this's associated CSS style
/// sheet's disabled flag."
pub fn set_disabled(instance: *runtime.Instance, value: bool) anyerror!void {
    const internal = getInternal(instance) orelse return;
    const record = internal.sheet orelse return;
    if (record.disabled == value) return;
    record.disabled = value;
    if (internal.sheet_document) |document| dom_module.style.sheetFlagsChanged(document, record);
}
