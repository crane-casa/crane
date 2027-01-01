//! HTML 6.6 Focus: focusable areas, the focus chain, the focusing,
//! unfocusing and focus update steps, sequential focus navigation, and the
//! activeElement getter's steps.
//!
//! A document's focused area is Document's state, designated through the
//! hook Document installs (dom.focused_area). Designation reads use
//! `designatedAreaOf`, without requesting style or performing fixup.
//! `focusedAreaOf` is the separate rendering-time focus fixup.
//! Elements are reached
//! through their interfaces; the navigables through their Browser's list of
//! browsing contexts (dom.browser_state).
//!
//! A top-level traversable's system focus (6.6.2) is its tab's
//! (runtime.TabScope.system_focus): every tab has it unless its Browser's
//! host narrows focus to its active tab (the user's ruling, 2026-11-19:
//! "Host decides, headless default"). A tab without it has no currently
//! focused area, so nothing in it matches :focus and hasFocus() is false;
//! the browsers still let script move the focus there - the focusing steps
//! designate the new area, firing nothing - and fire the events when the
//! tab gains or loses system focus (`SystemFocusTask`).
//!
//! Stated deviations:
//!   * "Being rendered" has no layout to answer it: computed display and
//!     flat-tree membership answer whether rendering exists or is delegated.
//!
//! Spec: https://html.spec.whatwg.org/multipage/interaction.html#focus

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const form_associated = @import("form_associated.zig");
const scrolling = @import("scrolling.zig");

const Instance = runtime.Instance;
const log = std.log.scoped(.focus);

/// The focusing steps' focus trigger.
pub const Trigger = enum { other, click, keyboard };

// ============================================================================
// Nodes, documents and navigables
// ============================================================================

fn isElement(node: *Instance) bool {
    return form_associated.isElement(node);
}

fn isDocument(node: *Instance) bool {
    const node_type = interfaces.Node.get_nodeType(node) catch return false;
    return node_type == interfaces.Node.get_DOCUMENT_NODE();
}

/// `node`'s node document (a Document is its own), read from the node's own
/// document word (lane ins653 D7): the nodeType and ownerDocument getters
/// through the generated interface cost about 150 instructions a removal from
/// a connected parent. A document freed under the node reads as none, as the
/// getter's InvalidStateError did through `catch null`.
fn nodeDocument(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (base.node_type == dom.NodeBase.DOCUMENT_NODE) return node;
    const document = base.documentInstance() orelse return null;
    if (!base.documentIsLive()) return null;
    return document;
}

fn windowOf(document: *Instance) ?*Instance {
    return interfaces.Document.get_defaultView(document) catch null;
}

/// The navigable container (an iframe) whose content navigable's active
/// document is `document`, or null for a top-level document.
pub fn containerOf(document: *Instance) ?*Instance {
    const window = windowOf(document) orelse return null;
    return dom.navigable_container.of(window);
}

/// The active document of `container`'s content navigable, or null.
pub fn contentDocumentOf(container: *Instance) ?*Instance {
    // The container's Browser's list, which its content navigable is on.
    const navigables = dom.browser_state.navigablesOf(container.ctx) orelse return null;
    for (navigables.contexts()) |context| {
        if (context.orphaned) continue;
        const owner = context.container orelse continue;
        if (@as(*Instance, @ptrCast(@alignCast(owner))) != container) continue;
        const document = context.getActiveDocument() orelse return null;
        return @ptrCast(@alignCast(document));
    }
    return null;
}

/// The active document of the top-level traversable `document` is in.
pub fn topLevelDocumentOf(document: *Instance) *Instance {
    var current = document;
    var depth: usize = 0;
    while (containerOf(current)) |container| : (depth += 1) {
        if (depth == 64) break;
        current = nodeDocument(container) orelse break;
    }
    return current;
}

// ============================================================================
// Focusable areas (6.6.2, 6.6.3)
// ============================================================================

/// HTML integer parsing with the tabindex IDL-long range. The existing
/// reflection parser owns the syntax, including which whitespace to skip.
fn parseInteger(input: []const u8) ?i32 {
    const parsed = dom.reflection.parseInteger(input) orelse return null;
    if (parsed < std.math.minInt(i32) or parsed > std.math.maxInt(i32)) return null;
    return @intCast(parsed);
}

/// The "tabindex value" of `element`: its tabindex attribute parsed with the
/// rules for parsing integers, or null.
pub fn tabindexValue(element: *Instance) ?i32 {
    if (!form_associated.hasAttribute(element, "tabindex")) return null;
    var value = (interfaces.Element.call_getAttribute(element, runtime.DOMString.initInterned("tabindex")) catch null) orelse return null;
    defer value.deinit(element.ctx.allocator);
    return parseInteger(value.asSlice());
}

fn named(element: *Instance, comptime name: []const u8) bool {
    return form_associated.isElementNamed(element, name);
}

/// The focused element of `document`, if the user may write a text in it: an editing host, or a text control that is mutable.
pub fn editedArea(document: *Instance) ?*Instance {
    const element = designatedAreaOf(document) orelse return null;
    return if (isEditingHost(element) or @import("user_input.zig").isMutableTextControl(element)) element else null;
}

/// Whether `element` is an editing host: contenteditable in the true or
/// plaintext-only state.
fn isEditingHost(element: *Instance) bool {
    if (!form_associated.hasAttribute(element, "contenteditable")) return false;
    var value = (interfaces.Element.call_getAttribute(element, runtime.DOMString.initInterned("contenteditable")) catch null) orelse return false;
    defer value.deinit(element.ctx.allocator);
    const v = value.asSlice();
    return v.len == 0 or std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "plaintext-only");
}

/// A summary element that is its parent details element's first summary
/// child.
fn isSummaryForParentDetails(element: *Instance) bool {
    if (!named(element, "summary")) return false;
    const parent = form_associated.parentOf(element) orelse return false;
    if (!named(parent, "details")) return false;
    var child = interfaces.Node.get_firstChild(parent) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) {
        if (named(c, "summary")) return c == element;
    }
    return false;
}

/// HTML navigable containers (7.3.1.3): iframe and frame, and an object
/// element - when it has a content navigable, which an object presenting a
/// document has (HTML 4.8.7: the object's "nested navigable" case). An
/// object showing an image, a plugin or its fallback has none and is no
/// container: neither focusable by default nor a tab stop.
fn isNavigableContainer(element: *Instance) bool {
    if (named(element, "iframe") or named(element, "frame")) return true;
    return named(element, "object") and contentDocumentOf(element) != null;
}

/// The elements "should be considered as focusable areas and be sequentially
/// focusable" when their tabindex value is null (6.6.3).
fn isFocusableByDefault(element: *Instance) bool {
    // An SVG a too, by its href or its xlink:href: SVG 2 15.7, "all a elements
    // that are valid links are focusable" (Chrome 157.0.8103.78, Firefox
    // 159.0.1 and Safari 27.2 focus such a link with no tabindex: WebDriver
    // probe, 2026-11-24, lane a11y1; crane/a11y1-svg-link-focus.html).
    if (named(element, "a")) {
        if (!dom.element_data.isHyperlink(dom.element_data.of(element) orelse return false)) return false;
        // One that the user edits is text: a press on it leaves the focus with the editor, and Tab goes past it (Chrome, Firefox and Safari).
        return isEditingHost(element) or (@import("execcommand/common.zig").editingHostOf(element) catch null) == null;
    }
    if (element.stateAs(interfaces.HTMLOptionElement.State) != null) return @import("forms/select_picker.zig").optionFocusable(element);
    if (form_associated.isSelect(element)) return !(@import("forms/select_picker.zig").isListbox(element) and @import("forms/select_picker.zig").baseAppearance(element));
    if (form_associated.isButton(element) or form_associated.isTextArea(element)) return true;
    if (form_associated.isInput(element)) {
        var buffer: [16]u8 = undefined;
        return !std.mem.eql(u8, form_associated.inputType(element, &buffer), "hidden");
    }
    // Golden rule 2 / row85 Q12: dialog focusing step 6's note leaves this
    // to the UA; no newer spec mandates exclusion from sequential focus.
    // wpt.fyi revision 23b0b89b1a, dialog-focusability.html: Chrome 155 PASS,
    // Firefox 158 and Safari 27 FAIL at step 2/11 by tabbing to dialog1.
    // https://wpt.fyi/results/html/semantics/interactive-elements/the-dialog-element/dialog-focusability.html?sha=23b0b89b1a&label=stable
    // Gecko HTMLDialogElement::TabIndexDefault returns 0:
    // https://searchfox.org/mozilla-central/source/dom/html/HTMLDialogElement.cpp
    // WebKit HTMLDialogElement::supportsFocus returns true:
    // https://github.com/WebKit/WebKit/blob/main/Source/WebCore/html/HTMLDialogElement.cpp
    if (named(element, "dialog")) return true;
    // Not in the text either: a video or an audio that shows its controls (Blink's HTMLMediaElement::SupportsFocus; Firefox 162 too),
    // which the keyboard could not come to otherwise.
    if (named(element, "video") or named(element, "audio")) return form_associated.hasAttribute(element, "controls");
    // (The line of a details element that has no summary is the element's: a press on the rest of it is none for it, `isClickFocusable`.)
    return isSummaryForParentDetails(element) or @import("details.zig").hasOwnLegend(element) or isNavigableContainer(element) or isEditingHost(element);
}

/// HTML "actually disabled" (4.15), including custom form controls (4.10.19.5).
fn isActuallyDisabled(element: *Instance) bool {
    if (form_associated.isButton(element) or form_associated.isInput(element) or
        form_associated.isSelect(element) or form_associated.isTextArea(element) or named(element, "fieldset") or
        form_associated.isFormAssociatedCustom(element))
    {
        return form_associated.isDisabled(element);
    }
    if (named(element, "optgroup")) return form_associated.hasAttribute(element, "disabled");
    if (named(element, "option")) {
        // HTML option disabledness (cached 2026-10-17) crosses ordinary
        // wrappers and stops at the nearest optgroup or ownership barrier.
        return @import("forms/options.zig").isDisabled(element);
    }
    return false;
}

/// HTML "inert": an inclusive ancestor in the flat tree (6.3.2) has the inert
/// attribute or is a select's own button (4.10.6), whose whole subtree is
/// inert.
pub fn isHostInert(node: *Instance) bool {
    if (dom.dialog.inertness(node)) |inert| return inert;
    var current: ?*Instance = node;
    while (current) |n| : (current = form_associated.flatParentOf(n)) {
        // HTML 6.3.2: inert is an HTML global attribute, not a foreign one.
        const inert_attribute = form_associated.hasAttribute(n, "inert") and html_namespace: {
            var namespace = (interfaces.Element.get_namespaceURI(n) catch null) orelse break :html_namespace false;
            defer namespace.deinit(n.ctx.allocator);
            break :html_namespace std.mem.eql(u8, namespace.asSlice(), "http://www.w3.org/1999/xhtml");
        };
        if (isElement(n) and (inert_attribute or
            @import("forms/select_picker.zig").isSelectButton(n))) return true;
    }
    return false;
}

/// Whether `node` is inert (HTML 6.3, with CSS UI 4's interactivity): what
/// a command's Disabled State reads (html.access_keys).
pub fn isInertNode(node: *Instance) bool {
    return isInert(node);
}

/// CSS UI 4 §6.3 adds target computed inertness after HTML's own rule, and CSS
/// Display 4 §2.9 that of an element which only an effect shows any more.
/// A modal's authoritative host escape does not bypass its own CSS value.
fn isInert(node: *Instance) bool {
    if (isHostInert(node)) return true;
    if (!isElement(node)) return false;
    const style_hold = (dom.style.engine.computedStyle(node, null) catch null) orelse return false;
    defer style_hold.release();
    return dom.style.engine.isInertByStyle(node, style_hold.style);
}

/// Which of the elements at one point are inert, asked one after the other from
/// the topmost: most are around the one before, so the way up is gone once.
pub const InertWalk = struct {
    /// Not inert, and so nothing around it makes what is in it inert.
    clear: ?*Instance = null,

    pub fn isInert(self: *InertWalk, element: *Instance) bool {
        // A modal dialog's contents escape what is around it, which says
        // nothing of the elements there.
        const known = self.reached(element) and dom.dialog.inertness(element) == null;
        if (!known and isHostInert(element)) return true;
        self.clear = element;
        const style_hold = (dom.style.engine.computedStyle(element, null) catch null) orelse return false;
        defer style_hold.release();
        return dom.style.engine.isInertByStyle(element, style_hold.style);
    }

    fn reached(self: *const InertWalk, element: *Instance) bool {
        var current = self.clear;
        while (current) |n| : (current = form_associated.flatParentOf(n)) if (n == element) return true;
        return false;
    }
};

/// HTML 6.6.2 accepts rendered elements and those delegating rendering to
/// their children. The style owner checks flat-tree membership and display
/// on the element and its ancestors, including display:contents (Q35/Q37).
fn isBeingRendered(element: *Instance) bool {
    if (!(interfaces.Node.get_isConnected(element) catch false)) return false;
    // A document with no browsing context (`new Document()`) renders nothing.
    const document = nodeDocument(element) orelse return false;
    if (windowOf(document) == null) return false;
    if (!(dom.style.engine.isRenderedForFocus(element) catch false)) return false;
    // SVG 2 15.7: "A non-rendered element can never receive focus, regardless of the value of the 'tabindex' attribute" (GitHub #1198). An element of SVG
    // that is `display: contents` has no box to show the focus with, and neither Chrome nor Firefox gives it.
    if ((dom.element_data.of(element) orelse return false).name.namespace == .svg and !dom.style.engine.generatesPrincipalBox(element)) return false;
    // Of an element that is in no drawing this is a look at its document.
    return dom.svg_geometry.isDrawable(dom.instance_bridge.getNodeBase(element) orelse return false);
}

/// Whether `element` is a focusable area: one of 6.6.2's first row
/// (`isFocusableElement`), or the DOM anchor of its scrollable region.
pub fn isFocusableArea(element: *Instance) bool {
    return isFocusableElement(element) or isScrollRegion(element);
}

/// 6.6.2, "the scrollable regions of elements that are being rendered and are
/// not inert": a box that its user may scroll and that has more than it shows, so
/// that the keyboard can (GitHub #1278). It is the element that has the focus and
/// that the keys scroll.
///
/// Chrome 160 and Firefox 162 have the same regions but two: a disabled fieldset is
/// none in Chrome, and none here (wpt-results/lanes/parse2/evidence/
/// focusable-scrollers-chrome-firefox-linux1.txt). Safari has none.
fn isScrollRegion(element: *Instance) bool {
    if (!isElement(element) or !@import("user_scroll.zig").scrolls(element)) return false;
    return delegatingShadowRoot(element) == null and !isActuallyDisabled(element) and !isHostInert(element) and isBeingRendered(element);
}

/// 6.6.2's first row: its tabindex value is non-null or it is focusable by
/// default, it is not actually disabled, not inert, and being rendered.
fn isFocusableElement(element: *Instance) bool {
    if (!isElement(element)) return false;
    if (element.stateAs(interfaces.HTMLAreaElement.State) != null) return isImageMapAreaFocusable(element);
    if (tabindexValue(element) == null and !isFocusableByDefault(element)) return false;
    // HTML 6.6.2: a slot without a box owns a navigation scope but is not
    // itself a focusable area. A styled slot that generates a box can be.
    if (element.vtable == &interfaces.HTMLSlotElement.vtable) {
        const style_hold = (dom.style.engine.computedStyle(element, null) catch null) orelse return false;
        defer style_hold.release();
        const style = style_hold.style;
        if (style.display().box == .contents) return false;
    }
    // HTML 6.6.2, first row: a host that delegates focus is not itself a
    // focusable area, even with a tabindex. Focusing step 1 finds its delegate.
    if (delegatingShadowRoot(element) != null) return false;
    if (isActuallyDisabled(element)) return false;
    if (isHostInert(element)) return false;
    return isBeingRendered(element);
}

/// Whether `element` is click focusable: every focusable area (as in Blink
/// and Gecko on non-Mac platforms) but a scrollable region, which a press
/// scrolls and does not focus, as in both.
pub fn isClickFocusable(element: *Instance) bool {
    return isFocusableElement(element);
}

/// Whether `element` is sequentially focusable: a focusable area whose
/// tabindex value is not negative.
///
/// A scrollable region is one where nothing in it is, as in Chrome (Blink's
/// Element::IsKeyboardFocusableScroller): what is in it brings the region along.
/// (Firefox stops at the region first.)
pub fn isSequentiallyFocusable(element: *Instance) bool {
    if (!isFocusableElement(element)) return isScrollRegion(element) and !hasFocusableInside(element);
    if (element.stateAs(interfaces.HTMLOptionElement.State) != null) {
        const picker = @import("forms/select_picker.zig");
        if (picker.ownerSelect(element)) |select| {
            if (picker.isListbox(select) and picker.baseOptions(select)) return picker.firstFocusable(select, true) == element;
        }
    }
    if ((tabindexValue(element) orelse 0) < 0) return false;
    return @import("forms/radio_focus.zig").isSequentialRepresentative(element);
}

/// Whether Tab stops at anything that `region` shows, in the shadow trees and behind the slots in it too. (Another region in it is a stop, or
/// has one.)
fn hasFocusableInside(region: *Instance) bool {
    const allocator = region.ctx.allocator;
    var trees: std.ArrayList(*Instance) = .empty;
    defer trees.deinit(allocator);
    trees.append(allocator, region) catch return false;
    while (trees.pop()) |tree| {
        var at = following(tree, tree);
        while (at) |node| : (at = following(node, tree)) {
            if (!isElement(node)) continue;
            if (stopsTab(node)) return true;
            if (dom.shadow_hosts.rootForHost(node)) |shadow| trees.append(allocator, shadow) catch return false;
            if (node.stateAs(interfaces.HTMLSlotElement.State) == null) continue;
            const assigned = dom.shadow_dom_algorithms.assignedNodes(allocator, node, false, true) catch return false;
            defer allocator.free(assigned);
            for (assigned) |child| {
                if (stopsTab(child)) return true;
                trees.append(allocator, child) catch return false;
                if (dom.shadow_hosts.rootForHost(child)) |shadow| trees.append(allocator, shadow) catch return false;
            }
        }
    }
    return false;
}

fn stopsTab(element: *Instance) bool {
    return if (isFocusableElement(element)) isSequentiallyFocusable(element) else isScrollRegion(element);
}

// ============================================================================
// The focused area of a document, and of a top-level traversable (6.6.2)
// ============================================================================

/// The DOM anchor designated in this document, or null for its viewport.
/// HTML 6.6.2's designation and 6.6.6's activeElement step 1 are reads, not
/// focusability checks. The generation, connection and document checks
/// observe synchronous removing steps without style or state writes.
pub fn designatedAreaOf(document: *Instance) ?*Instance {
    const designation = dom.focused_area.get(document) orelse return null;
    if (!designation.isLive()) return null;
    const element = designation.element;
    if (!(interfaces.Node.get_isConnected(element) catch false) or nodeDocument(element) != document) return null;
    return element;
}

/// HTML removing steps, step 2 (Document's installHooks registers it), for
/// each removed node: "If document's focused area is removedNode, then set
/// document's focused area to document's viewport, and set document's
/// relevant global object's navigation API's focus changed during ongoing
/// navigation to false." No unfocusing, focusing or focus update steps run,
/// so no blur or focusout fires. At the removal, not at the next read: an
/// element removed and inserted again before any read must not still be
/// focused (dom/nodes/moveBefore/fire-focusin-focusout.html, whose cleanups
/// re-insert the focused button). DOM "move" runs no removing steps, so a
/// moved element keeps the focus.
///
/// The steps run for every shadow-including inclusive descendant of the
/// removed subtree; they are answered once, at its root, for the one element
/// that can match - the designated one, when it is in the subtree - so a
/// large removal pays one designation read (as pointer_states.removingSteps).
pub fn removingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    // The removal's root alone: its descendants still have their parents.
    if (node.parent_node != null) return false;
    // Removed from a connected tree (the step's filter, dom.node_steps).
    const parent = old_parent orelse return false;
    if (!parent.is_connected and parent.node_type != dom.NodeBase.DOCUMENT_NODE) return false;
    // A document whose focused area never named an element has nothing to fix
    // up ([ruling ins653-16]: dom.focused_area.set sets the bit).
    if (!dom.pointer_states.designationsSeen(parent)) return false;
    const parent_instance: *Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(parent) orelse return false));
    // 1. "Let document be removedNode's node document" - the old parent's.
    const document = nodeDocument(parent_instance) orelse return false;
    // 2.
    const designation = dom.focused_area.get(document) orelse return false;
    if (!designation.isLive()) return false;
    const designated = dom.instance_bridge.getNodeBase(designation.element) orelse return false;
    if (!dom.pointer_states.isShadowIncludingInclusiveDescendant(designated, node)) return false;
    dom.focused_area.set(document, null);
    dom.style.designations.focusedLeft(document, parent);
    if (windowOf(document)) |window| dom.navigation_api.setFocusChanged(window, false);
    return true;
}

/// Apply rendering-time focus fixup and return the document's focused area.
///
/// HTML update-the-rendering step 17 focuses the viewport when its focused
/// area stops being focusable, then clears the navigation focus flag.
/// Designation reads never repair focus. Blink Document's
/// ClearFocusedElementIfNeeded/TimerFired at 8d5ba1795f0c50b90072399d0403389df6eebbd6
/// defers an element.blur() until style has updated. Use this existing
/// rendering opportunity and focus update steps, without a new timer.
pub fn focusedAreaOf(document: *Instance) ?*Instance {
    if (dom.focused_area.get(document) == null) return null;
    if (designatedAreaOf(document)) |element| {
        if (isFocusableArea(element)) return element;
        const generation = runtime.SlabAllocator.generationOf(document);
        focusUpdateSteps(focusChain(element), focusChain(document), document, .other, hasSystemFocus(document), null);
        // A blur listener can navigate or choose a new focus target. The
        // existing update steps preserve that target; do not clear it here.
        if (runtime.SlabAllocator.generationOf(document) != generation) return null;
        // The element that lost the focus stays the sequential focus
        // navigation starting point (HTML 6.6.5): the document's range still
        // selects it (dom.focused_area.set keeps the point when the viewport
        // takes the focus), so Tab after a focused button is disabled goes to
        // the control after it (html/interaction/focus/sequential-focus-
        // navigation-after-disabled.html, selection/selection-focused-element-
        // becomes-nonfocusable.html's disabled case: Chrome 157, Firefox 160
        // and Safari 27.2 pass the first, Chrome and Firefox the second).
        if (windowOf(document)) |window| dom.navigation_api.setFocusChanged(window, false);
        return designatedAreaOf(document);
    }
    dom.focused_area.set(document, null);
    // The net under removingSteps: a designation whose element is gone
    // (freed, or in another document) reads as the viewport, as the
    // removing steps would have left it - the navigation flag cleared, not a
    // focus update.
    if (windowOf(document)) |window| dom.navigation_api.setFocusChanged(window, false);
    return null;
}

/// Debug: whether `focusedAreaOf` would take the focus from `document`'s focused element, by its own test, which may resolve a
/// style.
pub fn fixupActs(document: *Instance) bool {
    return !isFocusableArea(designatedAreaOf(document) orelse return dom.focused_area.get(document) != null);
}

/// Whether the next rendering opportunity's fixup (`focusedAreaOf`) may have something to do for `document`: its focused
/// element is no focusable area any more, or nobody can say so without resolving a style. Asked at the end of a task that
/// changed the document (dom.update_the_rendering, `look`), for `isFocusableArea`'s parts in its order.
pub fn fixupWaits(document: *Instance) bool {
    if (dom.focused_area.get(document) == null) return false;
    const element = designatedAreaOf(document) orelse return true;
    // Kinds that read a style beside the one that renders them: an area its image's, a slot its own display, an option and a
    // list box their appearance (`isFocusableByDefault`).
    if (element.stateAs(interfaces.HTMLAreaElement.State) != null or element.stateAs(interfaces.HTMLOptionElement.State) != null) return true;
    if (element.vtable == &interfaces.HTMLSlotElement.vtable) return true;
    if (form_associated.isSelect(element) and @import("forms/select_picker.zig").isListbox(element)) return true;
    if (tabindexValue(element) == null and !isFocusableByDefault(element)) return true;
    if (delegatingShadowRoot(element) != null or isActuallyDisabled(element) or isHostInert(element)) return true;
    if (!dom.style.engine.isKnownRenderedForFocus(element)) return true;
    return !dom.svg_geometry.isDrawable(dom.instance_bridge.getNodeBase(element) orelse return true);
}

/// `fixupWaits` of what takes the focus from an element while no style of its document moves: a frame around the document is
/// not shown any more, or may not be (GitHub #787), and a scroll container has the focus for as long as there is more in its
/// box than it shows (`isScrollRegion`), which only a layout can say.
pub fn fixupWaitsForBoxes(document: *Instance) bool {
    const element = designatedAreaOf(document) orelse return dom.focused_area.get(document) != null;
    if (!dom.style.engine.isKnownShown(document)) return true;
    return tabindexValue(element) == null and !isFocusableByDefault(element) and !@import("layout_reads.zig").isCurrent(document);
}

/// Whether the top-level traversable `document` is in has system focus
/// (HTML 6.6.2) - its tab's answer, or a DevTools session's focus emulation
/// (runtime.TabScope.hasSystemFocus). A document of no tab - a realm no
/// Browser tab made - answers true, as every tab did before the host could
/// narrow it.
pub fn hasSystemFocus(document: *Instance) bool {
    const tab = dom.browser_state.tabOf(document.ctx) orelse return true;
    return tab.hasSystemFocus();
}

/// HTML "currently focused area of a top-level traversable", for the one
/// `document` is in: an element, or a Document standing for its viewport -
/// null when the traversable has no system focus (step 1).
pub fn currentlyFocusedArea(document: *Instance) ?*Instance {
    // Step 1: "If traversable does not have system focus, then return null."
    if (!hasSystemFocus(document)) return null;
    return designatedFocusedArea(document);
}

/// The currently focused area steps 2-5 for the top-level traversable
/// `document` is in, whether or not it has system focus: the area its
/// documents designate - what it focuses when it has system focus, and what
/// the browsers move while it has none (the focusing steps designate without
/// firing events: Blink Document::SetFocusedElement dispatches blur and focus
/// only while its page's FocusController IsFocused(), WebKit
/// Document::setFocusedElement only while focusController().isFocused(), and
/// Gecko nsFocusManager::SetFocusInner only "if the element is in the active
/// window" - golden rule 2, all three; the input a host sends to the tab is
/// routed to it too, user_input.keyTarget).
pub fn designatedFocusedArea(document: *Instance) *Instance {
    // Step 2: "Let candidate be traversable's active document."
    var candidate = topLevelDocumentOf(document);
    // Step 3: while its focused area is a navigable container with a content
    // navigable, descend into that navigable's active document.
    var depth: usize = 0;
    while (designatedAreaOf(candidate)) |area| : (depth += 1) {
        if (depth == 64 or !isNavigableContainer(area)) break;
        candidate = contentDocumentOf(area) orelse break;
    }
    // Steps 4-5.
    return designatedAreaOf(candidate) orelse candidate;
}

/// HTML 6.6.2: the user agent decided that `traversable` - a top-level
/// traversable, its tab's record - gains (`focused`) or loses system focus:
/// its Browser's host narrowed focus to its active tab (Browser.activateTab;
/// the user's ruling, 2026-11-19). The tab answers from now on (hasFocus(),
/// :focus); its pages hear the change from a task (`systemFocusMayHaveChanged`).
pub fn setSystemFocus(traversable: *dom.browser_state.BrowsingContext, focused: bool) void {
    const tab = traversable.tabScope() orelse return;
    tab.system_focus = focused;
    systemFocusMayHaveChanged(traversable, tab);
}

/// A DevTools session emulates focus for `traversable`'s tab (`enabled`), or
/// stops (CDP Emulation.setFocusEmulationEnabled): while one does, the tab
/// answers as focused whatever its system focus - Blink's
/// FocusController::IsFocused() is `is_focused_ || is_emulating_focus_`, and
/// SetFocusEmulationEnabled fires the change it makes (FocusHasChanged).
/// Nothing changes for a tab that has system focus: every tab, until a host
/// narrows it.
pub fn setFocusEmulation(traversable: *dom.browser_state.BrowsingContext, enabled: bool) void {
    const tab = traversable.tabScope() orelse return;
    if (enabled) tab.focus_emulation +|= 1 else tab.focus_emulation -|= 1;
    systemFocusMayHaveChanged(traversable, tab);
}

/// The tab's answer may have moved: its styles read :focus afresh at once,
/// and, when its pages have not heard of the answer it gives now, one task
/// tells them (`SystemFocusTask`) - a change undone before the task runs is
/// never heard.
fn systemFocusMayHaveChanged(traversable: *dom.browser_state.BrowsingContext, tab: *dom.browser_state.TabScope) void {
    const document: *Instance = @ptrCast(@alignCast(traversable.getActiveDocument() orelse return));
    // :focus and :focus-within read the currently focused area, which the
    // answer decides: every cached style of the tab is stale, and a layout is
    // told of the elements that have them by it.
    focusVisibleInputsChanged(document);
    const area = designatedFocusedArea(document);
    if (isElement(area)) if (nodeDocument(area)) |its| dom.style.designations.focused(its, area, null);
    if (tab.hasSystemFocus() == tab.focus_reported or tab.focus_task_queued) return;
    const loop = document.ctx.getOptionalEventLoop() orelse {
        tab.focus_reported = tab.hasSystemFocus();
        return;
    };
    const task = document.ctx.allocator.create(SystemFocusTask) catch return;
    task.* = .{ .allocator = document.ctx.allocator, .tab = tab.retain(), .document = document, .generation = runtime.SlabAllocator.generationOf(document) };
    tab.focus_task_queued = true;
    // The user interaction task source, as the platform's focus change is
    // input (Blink's FocusController::SetFocused runs from the browser's
    // SetFocus IPC, a task of its own).
    loop.queueTask(.{ .callback = SystemFocusTask.run, .context = task, .drop = SystemFocusTask.drop, .document = @ptrCast(document), .document_generation = task.generation, .source = .user_interaction });
}

/// The task that tells a tab's pages its system focus changed: the browsers'
/// events for a page that gains or loses the focus (Blink and WebKit
/// FocusController DispatchEventsOnWindowAndFocusedElement, Gecko
/// nsFocusManager WindowRaised / WindowLowered), at the document of the area
/// the tab designates - its focused frame's. Losing it: blur (and focusout)
/// at the focused element, then blur at its Window. Gaining it: focus at the
/// Window, then focus (and focusin) at the element.
const SystemFocusTask = struct {
    allocator: std.mem.Allocator,
    /// COUNTED: the tab outlives the task.
    tab: *dom.browser_state.TabScope,
    document: *Instance,
    generation: u64,

    fn run(context: ?*anyopaque) void {
        const self: *SystemFocusTask = @ptrCast(@alignCast(context orelse return));
        defer self.end();
        const tab = self.tab;
        const focused = tab.hasSystemFocus();
        if (focused == tab.focus_reported) return;
        tab.focus_reported = focused;
        // A document gone meanwhile hears nothing; the next one started with
        // the answer.
        if (runtime.SlabAllocator.generationOf(self.document) != self.generation) return;
        const area = designatedFocusedArea(self.document);
        const document = if (isDocument(area)) area else nodeDocument(area) orelse return;
        const window = windowOf(document);
        if (!focused) {
            if (isElement(area)) fireFocusEvent(area, "blur", null);
            if (window) |w| fireWindowFocusEvent(w, "blur");
        } else {
            if (window) |w| fireWindowFocusEvent(w, "focus");
            if (isElement(area) and designatedFocusedArea(self.document) == area) fireFocusEvent(area, "focus", null);
        }
    }

    fn drop(context: ?*anyopaque) void {
        const self: *SystemFocusTask = @ptrCast(@alignCast(context orelse return));
        self.end();
    }

    fn end(self: *SystemFocusTask) void {
        self.tab.focus_task_queued = false;
        self.tab.release();
        self.allocator.destroy(self);
    }
};

/// A plain Event named `event_type` at `window`, not bubbling: what Blink and
/// WebKit fire at a window whose page gains or loses the focus
/// (Event::Create(kFocus / kBlur) in FocusController's
/// DispatchEventsOnWindowAndFocusedElement); Gecko fires a FocusEvent -
/// golden rule 2, the majority's.
fn fireWindowFocusEvent(window: *Instance, comptime event_type: []const u8) void {
    const event = interfaces.Event.call_constructor(
        window.ctx,
        runtime.DOMString.initInterned(event_type),
        webidl.Opt(dictionaries.EventInit).notPassed(),
    ) catch |err| {
        log.debug("{s} not fired at the window: {}", .{ event_type, err });
        return;
    };
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    _ = dom.fire_event.dispatchTrusted(window, event) catch {};
}

/// HTML "has focus steps" for `document`.
pub fn hasFocus(document: *Instance) bool {
    // Step 2: "If target's node navigable's top-level traversable does not
    // have system focus, then return false."
    if (!hasSystemFocus(document)) return false;
    var candidate = topLevelDocumentOf(document);
    var depth: usize = 0;
    while (depth < 64) : (depth += 1) {
        if (candidate == document) return true;
        // Has-focus steps 3.2–3.3 read the designation, without fixup.
        const area = designatedAreaOf(candidate) orelse return false;
        if (!isNavigableContainer(area)) return false;
        candidate = contentDocumentOf(area) orelse return false;
    }
    return false;
}

// ============================================================================
// The focus chain and the focus update steps (6.6.4)
// ============================================================================

/// A focus chain: elements and Documents (a Document stands for its
/// viewport), each with its slab generation, since the dispatches between
/// entries run script.
const Chain = struct {
    const capacity = 32;
    items: [capacity]*Instance = undefined,
    generations: [capacity]u64 = undefined,
    len: usize = 0,

    fn append(self: *Chain, object: *Instance) void {
        if (self.len == capacity) return;
        self.items[self.len] = object;
        self.generations[self.len] = runtime.SlabAllocator.generationOf(object);
        self.len += 1;
    }

    fn last(self: *const Chain) ?*Instance {
        return if (self.len == 0) null else self.items[self.len - 1];
    }

    fn holds(self: *const Chain, object: *Instance) bool {
        return std.mem.indexOfScalar(*Instance, self.items[0..self.len], object) != null;
    }

    fn isLive(self: *const Chain, index: usize) bool {
        return runtime.SlabAllocator.generationOf(self.items[index]) == self.generations[index];
    }
};

/// HTML "focus chain" of `subject`, an element or a Document: the subject,
/// then up through the documents and navigable containers to the top-level
/// traversable's document.
fn focusChain(subject: *Instance) Chain {
    var chain: Chain = .{};
    var current: ?*Instance = subject;
    while (current) |object| {
        chain.append(object);
        if (chain.len == Chain.capacity) break;
        // Step 3.3: a focusable area continues at its DOM anchor's node
        // document; a Document whose navigable has a parent, at that
        // navigable's container (the object that stands for it in its
        // parent document).
        current = if (isElement(object)) nodeDocument(object) else if (isDocument(object)) containerOf(object) else null;
    }
    return chain;
}

/// HTML "fire a focus event" named `event_type` at `target` with related
/// target `related`, then the UI Events focusin/focusout companion when the
/// target is an element (browsers fire it right after, as Blink's
/// Element::DispatchFocusInEvent does).
fn fireFocusEvent(target: *Instance, comptime event_type: []const u8, related: ?*Instance) void {
    const view: ?*Instance = if (isElement(target)) (if (nodeDocument(target)) |d| windowOf(d) else null) else target;
    fireFocusEventNamed(target, event_type, related, view, false);
    if (!isElement(target)) return;
    const companion = comptime if (std.mem.eql(u8, event_type, "focus")) "focusin" else "focusout";
    fireFocusEventNamed(target, companion, related, view, true);
}

fn fireFocusEventNamed(target: *Instance, comptime event_type: []const u8, related: ?*Instance, view: ?*Instance, bubbles: bool) void {
    const init: dictionaries.FocusEventInit = .{
        .base = .{ .base = .{ .bubbles = bubbles, .composed = true }, .view = view },
        .relatedTarget = related,
    };
    const event = interfaces.FocusEvent.call_constructor(
        target.ctx,
        runtime.DOMString.initInterned(event_type),
        webidl.Opt(dictionaries.FocusEventInit).passed(init),
    ) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return;
    };
    // A listener can keep the event; otherwise it is done after dispatch.
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    _ = dom.fire_event.dispatchTrusted(target, event) catch {};
}

/// The relevant global object of `document`, for a Document chain entry.
fn globalOf(document: *Instance) ?*Instance {
    return windowOf(document);
}

/// Service Workers matchAll() step 2.6.4 sorts window clients by when their
/// browsing context was last focused. A focus update that moves the focus
/// into another document focuses that document's browsing context and - by
/// this new chain, which holds every ancestor document - each ancestor's
/// (the integrator's ruling of 2026-11-12 on the spec's reading; Gecko
/// nsFocusManager::SetFocusedWindowInternal sets the focused window's and
/// every in-process ancestor document's last focus time likewise): one clock
/// read for all of them, so they tie and keep creation order
/// (w3c/ServiceWorker#1080). A move within one document focuses no other
/// browsing context (Gecko: the focused window is unchanged).
fn reportFocusedDocuments(old_chain: Chain, new_chain: Chain) void {
    const new_document = firstDocument(new_chain) orelse return;
    if (firstDocument(old_chain) == new_document) return;
    const at_ns: u64 = @intCast(@import("platform").monotonicNow().ns);
    for (0..new_chain.len) |i| {
        if (!new_chain.isLive(i)) continue;
        const entry = new_chain.items[i];
        if (isDocument(entry)) dom.service_worker_clients.focused(entry.ctx, at_ns);
    }
}

/// The innermost Document of a focus chain: the focused area's document.
fn firstDocument(chain: Chain) ?*Instance {
    for (0..chain.len) |i| {
        if (chain.isLive(i) and isDocument(chain.items[i])) return chain.items[i];
    }
    return null;
}

/// A page, for as long as its document is there.
const Kept = struct {
    instance: *Instance,
    generation: u64,

    fn of(document: ?*Instance) ?Kept {
        const page = document orelse return null;
        return .{ .instance = page, .generation = runtime.SlabAllocator.generationOf(page) };
    }

    fn window(self: Kept) ?*Instance {
        return if (runtime.SlabAllocator.generationOf(self.instance) == self.generation) globalOf(self.instance) else null;
    }
};

/// Tell the window of `page` that the focus has come to it. False where its
/// listener gave the focus to an element of `document`, the page's: that stands.
fn windowHasFocus(page: ?Kept, document: ?*Instance) bool {
    const its = page orelse return true;
    const before = if (document) |d| dom.focused_area.get(d) else null;
    fireFocusEvent(its.window() orelse return true, "focus", null);
    return its.window() != null and std.meta.eql(before, if (document) |d| dom.focused_area.get(d) else null);
}

/// HTML "focus update steps". `fire_events`: the top-level traversable has
/// system focus - without it the steps designate, and fire nothing (no blur,
/// no focus, no change, no client focus time): the browsers'
/// (`designatedFocusedArea`).
///
/// Who hears of a focus that goes from one page to another is Chrome 160's and
/// Firefox 162's, not the letter's, which fires at the elements of the frames
/// between them and at no window that both chains have (GitHub #1078;
/// docs/deviations.md): `blur` at the element that had the focus, then at the
/// window of its page, `focus` at the window of the page that gets it, then at
/// the element. A page that asks at its window whether a click went into a
/// frame hears of it, and a frame's element hears of nothing. For frame.focus()
/// Chrome fires at the element besides; here it is as every other way in.
/// Neither page is told the other's element.
fn focusUpdateSteps(old_chain_in: Chain, new_chain_in: Chain, new_focus_target: ?*Instance, trigger: Trigger, fire_events: bool, reveal: ?scrolling.Reveal) void {
    if (fire_events) reportFocusedDocuments(old_chain_in, new_chain_in);
    const left: ?Kept = .of(firstDocument(old_chain_in));
    const entered: ?Kept = .of(firstDocument(new_chain_in));
    const crosses = (if (left) |page| page.instance else null) != (if (entered) |page| page.instance else null);
    var old_chain = old_chain_in;
    var new_chain = new_chain_in;
    // Step 1: "If the last entry in old chain and the last entry in new chain
    // are the same, pop the last entry from old chain and the last entry from
    // new chain and redo this step."
    while (old_chain.len > 0 and new_chain.len > 0 and old_chain.last().? == new_chain.last().?) {
        old_chain.len -= 1;
        new_chain.len -= 1;
    }
    const old_last: ?*Instance = old_chain.last();
    const new_last: ?*Instance = new_chain.last();
    const target_document = if (new_focus_target) |target| nodeDocument(target) else null;
    const target_document_generation = if (target_document) |document| runtime.SlabAllocator.generationOf(document) else 0;
    var expected_target_focus: ?dom.focused_area.Designation = if (target_document) |document| designation: {
        break :designation if (designatedAreaOf(document) != null) dom.focused_area.get(document) else null;
    } else null;
    const target_had_focus = expected_target_focus != null;
    // Step 2: for each entry in old chain, in order.
    for (0..old_chain.len) |i| {
        if (!old_chain.isLive(i)) continue;
        const entry = old_chain.items[i];
        // Step 2.1: a user edit not committed while the control was focused
        // fires change first.
        if (fire_events and isElement(entry)) commitUserEdit(entry);
        if (!old_chain.isLive(i)) continue;
        const document = nodeDocument(entry);
        // What is typed into it from here on is another step of the history.
        if (document) |d| if (isElement(entry)) @import("execcommand/undo.zig").focusLeft(d, entry);
        const document_generation = if (document) |d| runtime.SlabAllocator.generationOf(d) else 0;
        // Browsers over the spec's later designation in step 4.1:
        // Blink Document::SetFocusedElement, WebKit Document::setFocusedElement,
        // and Gecko nsFocusManager::SetFocusInner/BlurImpl clear focus before
        // blur and preserve a handler's new focus, even the original element.
        if (document) |d| {
            if (isElement(entry) and designatedAreaOf(d) == entry) {
                dom.focused_area.set(d, null);
                if (d == target_document) expected_target_focus = null;
            }
        }
        // Steps 2.2-2.4: the first entry's, for the others are the frames around
        // it. The related blur target: "the last entry in new chain", an element
        // of the same page.
        if (fire_events and i == 0 and isElement(entry)) {
            fireFocusEvent(entry, "blur", if (!crosses and new_last != null and isElement(new_last.?)) new_last else null);
        }
        if (document) |d| {
            if (runtime.SlabAllocator.generationOf(d) == document_generation and designatedAreaOf(d) != null) return;
        }
    }
    if (fire_events and crosses) if (left) |page| if (page.window()) |window| fireFocusEvent(window, "blur", null);
    if (target_document) |document| {
        if (runtime.SlabAllocator.generationOf(document) != target_document_generation) return;
        const current = if (designatedAreaOf(document) != null) dom.focused_area.get(document) else null;
        if (!std.meta.eql(current, expected_target_focus)) return;
    }
    // Step 3: no platform conventions.
    // Step 4: for each entry in new chain, in reverse order.
    var i = new_chain.len;
    while (i > 0) {
        i -= 1;
        if (!new_chain.isLive(i)) continue;
        const entry = new_chain.items[i];
        if (fire_events and crosses and i == 0 and isElement(entry)) {
            if (!windowHasFocus(entered, target_document) or !new_chain.isLive(i)) return;
        }
        // Step 4.1: designate a focusable area as its document's focused area.
        if (isElement(entry)) {
            if (nodeDocument(entry)) |document| {
                if (designatedAreaOf(document) != entry) {
                    if (windowOf(document)) |window| dom.navigation_api.setFocusChanged(window, true);
                    dom.focused_area.set(document, entry);
                    // The selection goes with the focus into a text field. The listeners of
                    // `focus` find it there; those of `blur` have run, and one may have written
                    // the field.
                    if (entry == new_focus_target) @import("selection_focus.zig").intoTextControl(entry, trigger == .keyboard);
                    if (entry == new_focus_target) @import("forms/date_parts.zig").enter(entry);
                }
            }
        } else if (isDocument(entry)) {
            if (designatedAreaOf(entry) != null or (entry == target_document and target_had_focus)) {
                if (windowOf(entry)) |window| dom.navigation_api.setFocusChanged(window, true);
                dom.focused_area.set(entry, null);
            }
        }
        // focus() step 4, here (`focusInView`).
        if (reveal) |how| if (entry == new_focus_target) {
            // (Of an editor its caret: one that is higher than the window is at its caret when its user begins to write, and where that is seen nothing moves.)
            const seen: scrolling.Revealed = if (@import("caret_view.zig").revealIn(entry, how)) .whole else scrolling.reveal(entry, how);
            @import("field_caret.zig").focused(entry, if (seen == .in_part) how else null);
        };
        // Steps 4.2-4.4, as 2.2-2.4.
        if (fire_events and i == 0) {
            if (isElement(entry)) {
                fireFocusEvent(entry, "focus", if (!crosses and old_last != null and isElement(old_last.?)) old_last else null);
            } else if (crosses) _ = windowHasFocus(entered, target_document);
        }
    }
    // It went to a page around the one that had it, and to no element there.
    if (fire_events and crosses and new_chain.len == 0) _ = windowHasFocus(entered, target_document);
    // The viewport of a document whose chain entry step 1 popped (the
    // unfocusing steps focus the top document's viewport, which is always
    // in both chains): designate it all the same, or the element that lost
    // the focus would stay the document's focused area.
    if (new_focus_target) |target| {
        if (target == target_document and runtime.SlabAllocator.generationOf(target) == target_document_generation and isDocument(target) and
            (designatedAreaOf(target) != null or target_had_focus))
        {
            if (windowOf(target)) |window| dom.navigation_api.setFocusChanged(window, true);
            dom.focused_area.set(target, null);
        }
    }
}

/// HTML 4.8.14 and 2.3.9: resolve usemap against the first map in the image's
/// own tree whose name OR id matches the suffix after the first '#'. An id
/// reference is nonconforming authoring, but still participates in parsing.
fn imageMapOf(image: *Instance) ?*Instance {
    const name = dom.image_maps.hashName(dom.image_maps.attribute(image, "usemap") orelse return null) orelse return null;
    const root = rootOf(image);
    if (root.stateAs(interfaces.Document.State) != null) {
        // The document's image maps at this tree version (GitHub #624).
        if (dom.tree_ordered_map.imageMaps(root)) |index| return index.mapNamed(name);
        dom.tree_ordered_map.noteImageMapWalk(root);
    }
    var current: ?*Instance = root;
    while (current) |node| : (current = form_associated.nextInTree(node, root, false)) {
        if (node.stateAs(interfaces.HTMLMapElement.State) == null) continue;
        for ([_][]const u8{ "name", "id" }) |attribute| {
            if (std.mem.eql(u8, dom.image_maps.attribute(node, attribute) orelse continue, name)) return node;
        }
    }
    return null;
}

/// HTML 6.6.2/6.6.4, represented by the area itself as browsers expose it.
/// Blink HTMLAreaElement::IsFocusableStyle and WebKit's isFocusable use the
/// associated image's rendering: areas have no box. All three pass WPT's
/// autofocus-area.html with the AREA as activeElement (5d23b743bb), despite
/// the spec's shape table naming IMG as DOM anchor. No shape geometry here.
///
/// The images whose map holds the area come from the document's image maps
/// at this tree version (dom.image_maps, GitHub #624: one walk for every
/// area's question, as Blink's cached images() collection and WebKit's
/// TreeScope usemap index answer it); an area in a shadow tree or a detached
/// tree, or with no memory for the index, walks its tree as before. The
/// index is read with no script run meanwhile: the checks below read style
/// and inertness only.
fn isImageMapAreaFocusable(area: *Instance) bool {
    if (!(interfaces.Node.get_isConnected(area) catch false)) return false;
    if (isInert(area) or isActuallyDisabled(area)) return false;
    const tabindex = tabindexValue(area);
    // Chrome/Safari reject negative area tabindex even for programmatic
    // focus. Blink/Gecko accept explicit nonnegative tabindex without href;
    // Gecko: nsFocusManager::IsAreaElementFocusable -> IsFocusableWithoutStyle.
    if (tabindex) |value| if (value < 0) return false;
    if (tabindex == null and !form_associated.hasAttribute(area, "href")) return false;
    const root = rootOf(area);
    if (root.stateAs(interfaces.Document.State) != null) {
        if (dom.tree_ordered_map.imageMaps(root)) |index| {
            for (index.images) |image| {
                const map = image.map orelse continue;
                if (imageShowsArea(area, image.element, map)) return true;
            }
            return false;
        }
        dom.tree_ordered_map.noteImageMapWalk(root);
    }
    var current: ?*Instance = root;
    while (current) |image| : (current = form_associated.nextInTree(image, root, false)) {
        if (image.stateAs(interfaces.HTMLImageElement.State) == null) continue;
        const map = imageMapOf(image) orelse continue;
        if (imageShowsArea(area, image, map)) return true;
    }
    return false;
}

/// Whether `image`, whose map is `map`, makes `area` focusable: the map
/// holds the area, and the image is not inert, is being rendered and is
/// visible.
fn imageShowsArea(area: *Instance, image: *Instance, map: *Instance) bool {
    // Image-map processing collects all descendant areas, not only
    // direct children. Association cannot cross a tree/shadow boundary.
    var ancestor = form_associated.parentOf(area);
    const contains = while (ancestor) |node| : (ancestor = form_associated.parentOf(node)) {
        if (node == map) break true;
    } else false;
    if (!contains or isHostInert(image)) return false;
    if (!(dom.style.engine.isBeingRendered(image) catch false)) return false;
    const style_hold = (dom.style.engine.computedStyle(image, null) catch null) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    return style.keyword(.visibility) == .visible and !dom.style.engine.isInertByStyle(image, style);
}

/// HTML "get the focusable area" for `focus_target`, an element that is not
/// a focusable area.
pub fn getFocusableArea(focus_target: *Instance, trigger: Trigger) ?*Instance {
    // "If focus target is the document element of its Document": its viewport.
    if (nodeDocument(focus_target)) |document| {
        if ((interfaces.Document.get_documentElement(document) catch null) == focus_target) return document;
    }
    // "If focus target is a navigable container with a non-null content
    // navigable": that navigable's active document.
    if (isNavigableContainer(focus_target)) return contentDocumentOf(focus_target);
    // Shadow-host case, steps 1–2: keep its already focused descendant.
    // Read the existing designation; do not run rendering-time fixup here.
    if (delegatingShadowRoot(focus_target) != null) {
        if (nodeDocument(focus_target)) |document| {
            const focused = designatedFocusedArea(document);
            if (isShadowIncludingInclusiveAncestor(focus_target, focused)) return focused;
        }
        // Step 3.
        return focusDelegate(focus_target, trigger);
    }
    // Area focusability is handled by isFocusableArea, and an element's own
    // scrollable region too. (The first one in it, step 2, is no browser's.)
    return null;
}

/// A host's delegating root, including closed roots. The public shadowRoot
/// attribute is intentionally not the internal tree algorithm's lookup.
fn delegatingShadowRoot(element: *Instance) ?*Instance {
    const root = dom.shadow_hosts.rootForHost(element) orelse return null;
    return if (interfaces.ShadowRoot.get_delegatesFocus(root) catch false) root else null;
}

/// HTML "focus delegate", steps 1–7. WebKit's Element::focusDelegate uses
/// ordinary descendants and recurses only through delegating shadow hosts.
pub fn focusDelegate(focus_target: *Instance, trigger: Trigger) ?*Instance {
    // Steps 1–3.
    var where_to_look = focus_target;
    if (dom.shadow_hosts.rootForHost(focus_target)) |root| {
        if (!(interfaces.ShadowRoot.get_delegatesFocus(root) catch false)) return null;
        where_to_look = root;
    }
    // Steps 4–5.
    if (autofocusDelegate(where_to_look, trigger)) |area| return area;
    // Step 6: ordinary tree order, not shadow-including or flattened order.
    const is_dialog = focus_target.stateAs(interfaces.HTMLDialogElement.State) != null;
    var descendant = following(where_to_look, where_to_look);
    while (descendant) |element| : (descendant = following(element, where_to_look)) {
        if (!isElement(element)) continue;
        // Steps 6.1–6.3.
        if (if (is_dialog) isSequentiallyFocusable(element) else isFocusableArea(element)) return element;
        // Steps 6.4–6.5: getFocusableArea recurses for a delegating host.
        if (getFocusableArea(element, trigger)) |area| return area;
    }
    // Step 7.
    return null;
}

/// HTML "autofocus delegate": the first suitable autofocus descendant in
/// tree order. Query the existing focusability rules without new state.
pub fn autofocusDelegate(focus_target: *Instance, trigger: Trigger) ?*Instance {
    var descendant = following(focus_target, focus_target);
    while (descendant) |element| : (descendant = following(element, focus_target)) {
        // Step 1.1.
        if (!isElement(element) or !form_associated.hasAttribute(element, "autofocus")) continue;
        // Steps 1.2-1.3.
        const area = if (isFocusableArea(element)) element else getFocusableArea(element, trigger) orelse continue;
        // Steps 1.4-1.5.
        if (trigger == .click and !isClickFocusable(area)) continue;
        return area;
    }
    // Step 2.
    return null;
}

/// HTML "focusing steps" for `new_focus_target`, an element or a Document
/// (its viewport). They scroll nothing: what a pointer pressed is in view, and
/// what gets the focus back, or takes a selection, stays where it is.
pub fn focusingSteps(new_focus_target_in: *Instance, fallback_target: ?*Instance, trigger: Trigger) void {
    takeFocus(new_focus_target_in, fallback_target, trigger, false);
}

/// The same with the element that gets the focus brought into view: focus()'s
/// step 4, "scroll a target into view given this, "auto", "center", and
/// "center"", and what the browsers do for the keyboard's focus, a label's,
/// `autofocus`, a dialog's or a popover's focusing steps and a form's first
/// invalid field (Blink's Element::Focus, which each of them calls).
///
/// DEPARTURE from that text (docs/deviations.md) [ruling bugs808-14]. It centers
/// the element wherever it is, once its focus events are fired, and for one that
/// has the focus already. Here, as in Chrome (Blink's
/// Element::UpdateSelectionOnFocus, from Document::SetFocusedElement):
/// - Nothing moves on an axis where the element is in view, across where any part
///   of it is; one that is in view by a part goes as far as shows the rest, any
///   other to the middle (`scrolling.Align.if_needed`). That is the least that a
///   page moves under its user, and a menu whose entries stand out of it at the
///   side does not swing as they take the focus in turn. (Firefox centers what is
///   in view by a small part; Safari does not scroll before focus() returns.)
/// - The page has moved when the focus event is fired, after the blur event: a
///   listener that puts something beside the element finds where it stays.
///   (Firefox as well.)
/// - A page that calls focus() each time it draws does not take its user back.
///   (Firefox as well.)
pub fn focusInView(new_focus_target: *Instance, fallback_target: ?*Instance, trigger: Trigger) void {
    takeFocus(new_focus_target, fallback_target, trigger, true);
}

fn takeFocus(new_focus_target_in: *Instance, fallback_target: ?*Instance, trigger: Trigger, in_view: bool) void {
    var new_focus_target: ?*Instance = new_focus_target_in;
    var verified_not_inert = false;
    // Step 1: "If new focus target is not a focusable area, then set it to
    // the result of getting the focusable area for it."
    if (isElement(new_focus_target_in)) {
        if (isFocusableArea(new_focus_target_in)) {
            // isFocusableArea already verified !isHostInert and
            // isRenderedForFocus (interactivity != inert) — or isInert for <area>.
            verified_not_inert = true;
        } else {
            new_focus_target = getFocusableArea(new_focus_target_in, trigger);
        }
    }
    // Step 2: fall back, or return.
    const target = new_focus_target orelse fallback_target orelse return;
    // Step 3: a navigable container focuses its content navigable's document.
    var resolved = target;
    if (isElement(target) and isNavigableContainer(target)) {
        if (contentDocumentOf(target)) |document| resolved = areaIn(document);
    }
    // Step 4: "If new focus target is a focusable area and its DOM anchor is
    // inert, then return."
    if (!(verified_not_inert and resolved == new_focus_target_in) and isElement(resolved) and isInert(resolved)) return;
    const document = nodeDocument(resolved) orelse return;
    // Steps 5-6 read the area the traversable focuses - or, without system
    // focus, the one it designates, which the browsers move all the same
    // (`designatedFocusedArea`).
    const focused = designatedFocusedArea(document);
    if (trigger == .click and isElement(resolved)) notePressFocused(document);
    // Step 5: already the currently focused area.
    if (focused == resolved) return;
    // Step 6: "Let old chain be the current focus chain of the top-level
    // traversable in which new focus target finds itself."
    const old_chain = focusChain(focused);
    // Step 7: "Let new chain be the focus chain of new focus target."
    const new_chain = focusChain(resolved);
    // Step 8.
    // A frame of another origin may move the page around it for its user alone.
    const reveal: ?scrolling.Reveal = if (in_view and isElement(resolved)) .{ .x = .if_needed, .y = .if_needed, .enough_across = 0, .across_origins = trigger == .keyboard, .behavior = .auto } else null;
    focusUpdateSteps(old_chain, new_chain, resolved, trigger, hasSystemFocus(document), reveal);
}

/// What gets the focus where `document`, a navigable's, does: the element in it that has the focus keeps it, and else its viewport does. (By HTML the
/// viewport takes it from that: who calls window.focus() so that the page has the focus, would take it out of the field that its user is in. Chrome 159,
/// Firefox 161 and Safari 27.3 leave it there: docs/deviations.md.)
pub fn areaIn(document: *Instance) *Instance {
    const area = designatedAreaOf(document) orelse return document;
    return if (isNavigableContainer(area) or !isFocusableArea(area)) document else area;
}

/// HTML "unfocusing steps" for `old_focus_target`.
pub fn unfocusingSteps(old_focus_target_in: *Instance) void {
    var old_focus_target = old_focus_target_in;
    const document = nodeDocument(old_focus_target) orelse return;
    // Step 1: a delegating host unfocuses the currently focused area only
    // when its shadow root is that area's shadow-including ancestor.
    // Steps 1 and 4 read the area the traversable focuses - or, without
    // system focus, the one it designates: blur() then clears that
    // designation, firing nothing (Blink Element::blur ->
    // Document::ClearFocusedElement, `designatedFocusedArea`).
    const focused = designatedFocusedArea(document);
    if (delegatingShadowRoot(old_focus_target)) |root| {
        if (isShadowIncludingInclusiveAncestor(root, focused)) old_focus_target = focused;
    }
    // Step 2: "If old focus target is inert, then return."
    if (isInert(old_focus_target)) return;
    // Step 3: area shapes and scrollable regions need layout-backed areas.
    // Step 4: "Let old chain be the current focus chain of the top-level
    // traversable in which old focus target finds itself."
    const old_chain = focusChain(focused);
    // Step 5: "If old focus target is not one of the entries in old chain,
    // then return."
    const in_chain = for (old_chain.items[0..old_chain.len]) |entry| {
        if (entry == old_focus_target) break true;
    } else false;
    if (!in_chain) return;
    // Not asked: whether it is a focusable area still. An explicit blur
    // unfocuses a designated element whose tabindex was just removed. All
    // three pass 15/15 in
    // shadow-dom/focus/focus-method-delegatesFocus.html at WPT ffc4686d11.
    // Blink Element::blur (8d5ba1795f0c50b90072399d0403389df6eebbd6) checks
    // AdjustedFocusedElementInTreeScope, without checking IsFocusable.
    // Step 5 above already established membership in the current chain.
    // Step 6: "Let topDocument be old chain's last entry."
    // Step 7: "If topDocument's node navigable has system focus, then run the focusing steps for
    // topDocument's viewport." No browser gives the focus to the page around a frame because an
    // element in the frame lost it, and here too it goes to the viewport of old focus target's own
    // document: the page in the frame keeps the keys, its shortcuts among them (GitHub #1031;
    // docs/deviations.md). Blink's Element::blur and WebKit's clear the focused element of the
    // frame that the element is in, which stays the focused frame; Gecko's nsFocusManager::
    // ClearFocus, the element of its window.
    if (hasSystemFocus(document)) return focusingSteps(document, null, .other);
    // "Otherwise, ... run the focus update steps given old chain, an empty list, and null" - which
    // fire nothing in a traversable without system focus - given what is in that document.
    var leaving = old_chain;
    leaving.len = for (old_chain.items[0..old_chain.len], 0..) |entry, i| {
        if (entry == document) break i;
    } else old_chain.len;
    focusUpdateSteps(leaving, .{}, null, .other, false, null);
}

/// Selection's editing-host focus side effect uses the supplied boundary
/// position without rewriting its Range.
pub const focusSelectionPosition = @import("selection_focus.zig").focusPosition;
pub const focusSelectionRange = @import("selection_focus.zig").focusRange;
pub const firstCaretPosition = @import("selection_focus.zig").firstCaretPosition;

/// The HTMLOrSVGElement focus(options) method steps (6.6.6), for every
/// element type that includes the mixin.
pub fn focusMethod(element: *Instance, focus_visible: ?bool, prevent_scroll: bool) void {
    // Step 1: "If the allow focus steps given this's node document return
    // false, then return."
    const document = nodeDocument(element) orelse return;
    if (!allowFocusSteps(document)) return;
    focusMethodSteps(element, document, focus_visible, prevent_scroll);
}

/// The focus() method steps for a user's gesture - CDP's DOM.focus: Blink's
/// InspectorDOMAgent::focus calls Element::Focus with
/// FocusTrigger::kUserGesture, which only exempts it from the
/// focus-without-user-activation check (Document::IsFocusAllowed) - so every
/// step but "allow focus steps", with no focusVisible option.
pub fn focusForUserGesture(element: *Instance) void {
    const document = nodeDocument(element) orelse return;
    focusMethodSteps(element, document, null, false);
}

/// Whom focus() on `element` focuses: for a label that cannot have the focus, its
/// labeled control. HTML 4.10.4 leaves what a label does to the platform; Blink's and
/// WebKit's HTMLLabelElement::focus do this, and all three browsers pass
/// forward-focus-to-associated-element.html (6/6, wpt.fyi 23b0b89b1a), a hidden label
/// among its cases. It is a rule of focus() and of nothing else: a press, autofocus and
/// a host that delegates its focus take a label for any element that cannot have it
/// (GitHub #998; Chrome 160 and Firefox 162).
fn focusedInPlaceOf(element: *Instance) *Instance {
    if (element.stateAs(interfaces.HTMLLabelElement.State) == null or isFocusableArea(element)) return element;
    return (interfaces.HTMLLabelElement.get_control(element) catch null) orelse element;
}

/// The focus() method steps after step 1.
fn focusMethodSteps(this: *Instance, document: *Instance, focus_visible: ?bool, prevent_scroll: bool) void {
    const element = focusedInPlaceOf(this);
    // (A details element has the focus for the line in the place of its summary, which its user can come to and a script not: Chrome 159, Firefox 161.)
    if (tabindexValue(element) == null and @import("details.zig").hasOwnLegend(element) and !isEditingHost(element)) return;
    // The browsers' selection side of focus(), BEFORE the focus events: a
    // root editable element about to take the focus gets the caret at its
    // start unless the selection is already in it, so its focus listeners
    // see the selection they will have afterwards (Blink and WebKit
    // Element::UpdateSelectionOnFocus with kRestore, Gecko
    // HTMLEditor::OnFocus -> InitializeSelection; no spec text, golden rule
    // 2 - see selection_focus.caretOnFocus; selection/contenteditable/
    // initial-selection-during-focus-event-propagation.html, Chrome 157 and
    // Firefox 160 3/3). Selection.collapse's own editable focus step
    // focuses it; step 2 then finds it focused.
    @import("selection_focus.zig").caretOnFocus(element);
    decideFocusVisible(element, document, focus_visible);
    // Step 2: "Run the focusing steps for this", with step 4, "If
    // options["preventScroll"] is false, then scroll a target into view given
    // this" (`focusInView`).
    takeFocus(element, null, .other, !prevent_scroll);
}

/// The focus() method's step 3: "If options["focusVisible"] is true, or does
/// not exist but in an implementation-defined way the user agent determines it
/// would be best to do so, then indicate focus." Nothing is drawn, but
/// :focus-visible matches where focus is indicated (Selectors 4 9.4), so a given
/// focusVisible decides it for the element - until the next focus() or user
/// input - over the heuristic (matchesFocusVisible; Chrome, Firefox and Safari:
/// html/interaction/focus/processing-model/focusVisible.html). Before the focus
/// moves, whose listeners see it.
fn decideFocusVisible(element: *Instance, document: *Instance, given: ?bool) void {
    const traversable = traversableOf(document) orelse return;
    var decided: @TypeOf(traversable.focus_visible) = null;
    if (given orelse if (goesOnShown(document, traversable)) true else null) |visible| {
        // One that cannot have the focus leaves it where it is.
        const area = if (isFocusableArea(element)) element else getFocusableArea(element, .other) orelse return;
        decided = .{ .element = area, .generation = runtime.SlabAllocator.generationOf(area), .visible = visible };
    }
    if (!sameDecision(traversable.focus_visible, decided)) focusVisibleMoved(document, traversable);
    traversable.focus_visible = decided;
}

/// Whether what a script focuses is shown although a pointer was pressed last: "if the previously-focused element indicated focus, and a script causes focus to move elsewhere, indicate focus
/// on the newly focused element" and the other way round (Selectors 4 9.4), after a press that gave the focus to nothing. Where nothing has it, a script begins anew and is shown; so it
/// is in Chrome 159, Firefox 162 and Safari 27.3 (css/selectors/focus-visible-script-focus-002, -003, -006, -007, -016 and -017). What a press focused is not shown, and a
/// script that goes on from there is not either, whether that was a field or lost the focus in between (-008 to -011 and -018 to -020).
fn goesOnShown(document: *Instance, traversable: *dom.browser_state.BrowsingContext) bool {
    const modality = traversable.input_modality orelse return false;
    if (!modality.pointer or modality.focused) return false;
    const area = designatedFocusedArea(document);
    return !isElement(area) or matchesFocusVisible(area);
}

/// The press that was noted last (`noteInputModality`) gives the focus to an element of `document`.
fn notePressFocused(document: *Instance) void {
    const traversable = traversableOf(topLevelDocumentOf(document)) orelse return;
    if (traversable.input_modality) |*modality| modality.focused = modality.pointer;
}

fn sameDecision(a: anytype, b: @TypeOf(a)) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return x.element == y.element and x.generation == y.generation and x.visible == y.visible;
}

/// The revision of what the focus' pseudo-classes read besides the element
/// that a document designates, for `document`'s top-level traversable
/// (`BrowsingContext.focus_visible_revision`), 0 with none: it is in the key
/// of a style that asked for the focus (dom.focus_matching.focusVisibleRevision).
pub fn focusVisibleRevision(document: *Instance) u64 {
    const traversable = traversableOf(topLevelDocumentOf(document)) orelse return 0;
    return traversable.focus_visible_revision;
}

/// An input of :focus-visible that is no tree mutation changed for
/// `document` (its designMode: an editing host takes text input,
/// `takesTextInput`): cached styles that asked for the focus are stale.
pub fn focusVisibleInputsChanged(document: *Instance) void {
    focusVisibleMoved(document, traversableOf(topLevelDocumentOf(document)) orelse return);
}

/// Who matches :focus-visible may be another now in `traversable`, which `document` is in:
/// the cached styles that asked for the focus are stale by the revision, and the layout and
/// who waits for a change of the page are told of the element that has the focus, the only one
/// that can match (GitHub #1053).
fn focusVisibleMoved(document: *Instance, traversable: *dom.browser_state.BrowsingContext) void {
    traversable.focus_visible_revision +%= 1;
    const area = designatedFocusedArea(document);
    if (!isElement(area)) return;
    const its = nodeDocument(area) orelse return;
    dom.style.designations.focusVisibleMoved(its, area);
    dom.update_the_rendering.stateChanged(its);
}

/// dom.style.designations: the focus has left the frame that shows `document`, or has come to it.
/// The styles there that asked for the focus have the same element in their key: they are stale by
/// the revision (GitHub #1090).
pub fn focusCrossed(document: *Instance) void {
    const traversable = traversableOf(topLevelDocumentOf(document)) orelse return;
    traversable.focus_visible_revision +%= 1;
    dom.update_the_rendering.stateChanged(document);
}

/// HTML "allow focus steps", for what a script asks of `document`: whether it may move the focus there.
///
/// The default allowlist of "focus-without-user-activation" is 'self' (HTML 2.2), as in Safari: a frame of another site takes the focus from nobody
/// who types, where the page has not given it leave (Chrome 159 and Firefox 161 let it).
///
/// Two departures, as in Chrome 160 (docs/deviations.md): it is the document that asks whose leave counts, and not `document`; and one that the focus is in
/// already, for its user or for the page that called focus() at its frame, moves it there as it likes.
pub fn allowFocusSteps(document: *Instance) bool {
    const asker = askerOf() orelse document;
    // Step 1: "If target is allowed to use the "focus-without-user-activation" feature, then return true."
    if (dom.policy_containers.allowedToUseWith(asker, .focus_without_user_activation, .{ .report = false }) catch false) return true;
    // Step 2: "If target's relevant global object has transient activation, then return true." It is observed, not consumed.
    if (windowOf(asker)) |window| if (@import("user_activation.zig").hasTransientActivation(window)) return true;
    if (holdsFocus(asker)) return true;
    // Step 3. (The use that the policy has refused is reported.)
    return dom.policy_containers.allowedToUse(asker, .focus_without_user_activation) catch false;
}

/// The document whose script runs; null where none does.
fn askerOf() ?*Instance {
    const realm = engine.incumbentRealm() orelse return null;
    const window = dom.global_settings.liveGlobalOf(realm) orelse return null;
    if (window.stateAs(interfaces.Window.State) == null) return null;
    return interfaces.Window.get_document(window) catch null;
}

/// Whether the focus is in `document`, or in a frame that is in it.
fn holdsFocus(document: *Instance) bool {
    return focusChain(designatedFocusedArea(document)).holds(document);
}

/// The HTMLOrSVGElement blur() method steps (6.6.6): "The user agent should
/// run the unfocusing steps given this."
pub fn blurMethod(element: *Instance) void {
    unfocusingSteps(element);
}

/// The activeElement getter steps (6.6.6) for `this`, a Document or a
/// ShadowRoot.
pub fn activeElement(this: *Instance) ?*Instance {
    const document = nodeDocument(this) orelse return null;
    // Step 1: "Let candidate be this's node document's focused area's DOM
    // anchor." (The viewport's DOM anchor is the Document.)
    // This step does not run rendering-time fixup (Q42's Q16 reversal).
    var candidate: *Instance = designatedAreaOf(document) orelse document;
    // Step 2: "Set candidate to the result of retargeting candidate against
    // this."
    candidate = retarget(candidate, this);
    // Step 3: "If candidate's root is not this, then return null."
    if (rootOf(candidate) != this) return null;
    // Step 4: "If candidate is not a Document object, then return candidate."
    if (!isDocument(candidate)) return candidate;
    // Step 5: "If candidate has a body element, then return that body element."
    if (interfaces.Document.get_body(candidate) catch null) |body| return body;
    // Step 6: "If candidate's document element is non-null, then return that
    // document element."
    // An unfocused SVG document is a browser split: Chrome/Safari return
    // null, Firefox returns its root (5d23b743bb, autofocus-attribute.svg).
    // Keep this existing spec step, per row111 Q11(2)'s integrator ruling:
    // adopting null would deliberately lose a passing subtest.
    if (interfaces.Document.get_documentElement(candidate) catch null) |element| return element;
    // Step 7.
    return null;
}

fn rootOf(node: *Instance) *Instance {
    return interfaces.Node.call_getRootNode(node, webidl.Opt(dictionaries.GetRootNodeOptions).notPassed()) catch node;
}

fn isShadowRoot(node: *Instance) bool {
    return node.stateAs(interfaces.ShadowRoot.State) != null;
}

/// DOM "retarget A against B": while A's root is a shadow root that is not a
/// shadow-including inclusive ancestor of B, A becomes that root's host.
fn retarget(a_in: *Instance, b: *Instance) *Instance {
    var a = a_in;
    while (true) {
        const root = rootOf(a);
        if (!isShadowRoot(root)) return a;
        if (isShadowIncludingInclusiveAncestor(root, b)) return a;
        a = interfaces.ShadowRoot.get_host(root) catch return a;
    }
}

fn isShadowIncludingInclusiveAncestor(ancestor: *Instance, node_in: *Instance) bool {
    var node: ?*Instance = node_in;
    while (node) |n| {
        if (n == ancestor) return true;
        node = form_associated.parentOf(n) orelse (if (isShadowRoot(n)) (interfaces.ShadowRoot.get_host(n) catch null) else null);
    }
    return false;
}

// ============================================================================
// :focus, :focus-within, :focus-visible
// ============================================================================

/// HTML 4.16.3: "For the purposes of the CSS :focus pseudo-class, an element
/// has the focus when: it is not itself a navigable container; and any of
/// the following are true: it is one of the elements listed in the current
/// focus chain of the top-level traversable; or its shadow root shadowRoot
/// is not null and shadowRoot is the root of at least one element that has
/// the focus."
pub fn matchesFocus(element: *Instance) bool {
    if (!isElement(element) or isNavigableContainer(element)) return false;
    const document = nodeDocument(element) orelse return false;
    // No system focus: no current focus chain (an empty list).
    const chain = focusChain(currentlyFocusedArea(document) orelse return false);
    for (chain.items[0..chain.len]) |entry| {
        if (!isElement(entry)) continue;
        if (entry == element) return true;
        // A shadow host of the entry, at any depth.
        var node = entry;
        while (true) {
            const root = rootOf(node);
            if (!isShadowRoot(root)) break;
            const host = interfaces.ShadowRoot.get_host(root) catch break;
            if (host == element) return true;
            node = host;
        }
    }
    return false;
}

/// Selectors 4 :focus-within: the element matches :focus, or one of its
/// descendants in the flat tree does (the focused element's ancestors there,
/// and the containers of the frames it is in).
pub fn matchesFocusWithin(element: *Instance) bool {
    if (!isElement(element)) return false;
    const document = nodeDocument(element) orelse return false;
    const chain = focusChain(currentlyFocusedArea(document) orelse return false);
    for (chain.items[0..chain.len]) |entry| {
        if (!isElement(entry)) continue;
        // A focus chain crosses documents; take each entry's owner once
        // for this synchronous walk, not the queried element's document.
        const top_layer = dom.top_layer.ofElement(entry, false) catch null;
        var node: ?*Instance = entry;
        while (node) |n| : (node = dom.style.engine.flatTreeParentElement(n)) {
            if (n == element) return true;
            // Selectors 4 section 9: popover and modal boundaries are
            // inclusive. Non-modal dialogs remain ordinary ancestors. An open
            // customizable select's picker is a popover in the top layer
            // too (HTML's select picker; its entry is the select's), so its
            // options' focus stops at the select: Chrome 157 passes
            // css/selectors/user-action-pseudo-top-layer.html's
            // customizable-select case at "container should not have
            // :focus-within for top layer elements" (Firefox has no
            // base-select; Safari no showPicker on it).
            if (top_layer) |layer| if (layer.find(n) != null or layer.findKind(n, true) != null or layer.findModal(n) != null) break;
        }
    }
    return false;
}

/// The top-level traversable `document` is in: the browsing context of the
/// active window of its top-level document, which keeps the traversable's
/// focus state beside its session history (`BrowsingContext.input_modality`,
/// `pending_edits` - a tab's, as Selectors 4 :focus-visible and HTML's user
/// edits are per top-level traversable). Null for a document with no
/// browsing context.
fn traversableOf(document: *Instance) ?*dom.browser_state.BrowsingContext {
    const top = topLevelDocumentOf(document);
    const window = windowOf(top) orelse return null;
    var context = dom.browser_state.browsingContextOf(window) orelse return null;
    var depth: usize = 0;
    while (context.parent) |parent| : (depth += 1) {
        if (depth == 64) break;
        context = parent;
    }
    return context;
}

/// user_input: the user pressed a pointer button (`pointer`) or a key in the
/// top-level traversable `document` is in - the input modality of its last
/// user interaction, for :focus-visible, held with the top-level document it
/// happened in and its generation (a later page is a new document).
pub fn noteInputModality(document: *Instance, pointer: bool) void {
    const top = topLevelDocumentOf(document);
    const traversable = traversableOf(top) orelse return;
    const modality: std.meta.Child(@TypeOf(traversable.input_modality)) = .{ .document = top, .generation = runtime.SlabAllocator.generationOf(top), .pointer = pointer };
    // Only a change moves the revision: a key press after a key press keeps
    // every cached style.
    const same = if (traversable.input_modality) |old| old.document == modality.document and old.generation == modality.generation and old.pointer == modality.pointer else false;
    if (!same or traversable.focus_visible != null) focusVisibleMoved(document, traversable);
    traversable.input_modality = modality;
    // User input ends what a focus() call's focusVisible decided.
    traversable.focus_visible = null;
}

/// Whether `element` takes text input: a text control or an editing host.
fn takesTextInput(element: *Instance) bool {
    if (form_associated.isTextArea(element)) return true;
    if (isEditingHost(element)) return true;
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    const input_type = form_associated.inputType(element, &buffer);
    const not_text = [_][]const u8{ "checkbox", "radio", "submit", "reset", "button", "image", "file", "color", "range", "hidden" };
    for (not_text) |t| if (std.mem.eql(u8, input_type, t)) return false;
    return true;
}

fn isInFocusChain(element: *Instance, document: *Instance) bool {
    const chain = focusChain(currentlyFocusedArea(document) orelse return false);
    return std.mem.indexOfScalar(*Instance, chain.items[0..chain.len], element) != null;
}

/// Selectors 4 :focus-visible, with the heuristic Blink applies (a stated
/// heuristic, as the selector's definition allows): a focused element
/// matches when it takes text input, or when the last user interaction in
/// its top-level traversable was not a pointer press - keyboard focus, and
/// script focus with no pointer interaction before it. What a script focuses
/// after a press is `goesOnShown`'s.
pub fn matchesFocusVisible(element: *Instance) bool {
    if (!matchesFocus(element)) return false;
    const document = nodeDocument(element) orelse return true;
    // The host of a shadow tree has the focus of what is in that (`matchesFocus`), and there it is seen: the host has no ring of its own around it (Chrome 162, Firefox 164 and Safari 27.3: WPT
    // shadow-dom/focus/focus-pseudo-on-shadow-host-1.html).
    if (dom.instance_bridge.getNodeBase(element)) |node| if (node.is_shadow_host and !isInFocusChain(element, document)) return false;
    const top = topLevelDocumentOf(document);
    const traversable_or_null = traversableOf(top);
    // focus() with focusVisible given decided it for this element.
    if (traversable_or_null) |traversable| if (traversable.focus_visible) |decided| {
        if (@as(*Instance, @ptrCast(@alignCast(decided.element))) == element and runtime.SlabAllocator.generationOf(element) == decided.generation) return decided.visible;
    };
    if (takesTextInput(element)) return true;
    const traversable = traversable_or_null orelse return true;
    const modality = traversable.input_modality orelse return true;
    if (@as(*Instance, @ptrCast(@alignCast(modality.document))) != top or runtime.SlabAllocator.generationOf(top) != modality.generation) return true;
    return !modality.pointer;
}

// ============================================================================
// Sequential focus navigation (6.6.5)
// ============================================================================

pub const Direction = enum { forward, backward };

/// The next node after `node` in tree order within `root`.
fn following(node: *Instance, root: *Instance) ?*Instance {
    return form_associated.nextInTree(node, root, false);
}

/// HTML "sequential navigation search algorithm" for `starting_point` in
/// `document` (null: the document itself, the navigable row).
fn sequentialSearch(document: *Instance, starting_point: ?*Instance, direction: Direction) ?*Instance {
    const candidate = @import("focus_navigation.zig").search(document, starting_point, direction);
    // Step 2: a navigable container with a content navigable: search inside.
    if (candidate) |c| {
        if (isNavigableContainer(c)) {
            if (contentDocumentOf(c)) |inner| {
                if (sequentialSearch(inner, null, direction)) |found| return found;
                // Step 2.2 of the spec text continues past a container whose
                // document has no sequentially focusable area. The browsers
                // stop at it instead: the container is the candidate, whose
                // focusing steps focus its content navigable's document
                // (activeElement the container), and the next request leaves
                // that document for the area after the container.
                // html/interaction/focus/chrome-object-tab-focus-bug.html:
                // Chrome 157, Firefox 160 and Safari 27.2 pass 1/1 (aligned
                // runs at 2358bd4835) - golden rule 2, the browsers.
                return c;
            }
        }
    }
    return candidate;
}

/// The element sequential navigation starts from for `document`'s sequential
/// focus navigation starting point (HTML 6.6.5) - the live range
/// dom.focused_area keeps, selecting the contents of the element last
/// focused - or null when it has none in `document`'s tree. HTML leaves how
/// the point is kept to the user agent; this reads it as Blink's
/// Document::SequentialFocusNavigationStartingPoint does (the algorithm, in
/// Crane's own words, over the DOM tree where Blink walks the flat tree for a
/// removed point):
/// - the range still selects an element's contents: that element;
/// - it is collapsed in an element with no children (the element had none):
///   that element;
/// - otherwise what it selected was removed, and the range sits where it
///   was: the node after that point decides - forward, the last element
///   before it in tree order (else the first at or after it); backward, the
///   first element at or after it. A shadow root there stands for its host.
fn keptStartingPoint(document: *Instance, direction: Direction) ?*Instance {
    const range = dom.focused_area.startRange(document) orelse return null;
    const points = dom.range_boundaries.of(range) orelse return null;
    const container = points.start_container;
    // "Inside starting point": in the document's tree.
    if (!(interfaces.Node.get_isConnected(container) catch false) or nodeDocument(container) != document) return null;
    const container_base = dom.instance_bridge.getNodeBase(container) orelse return null;
    const collapsed = points.start_container == points.end_container and points.start_offset == points.end_offset;
    if (!collapsed) {
        if (container_base.node_type == ELEMENT_NODE) return container;
        const neighbour = if (direction == .forward) elementBefore(container_base) else elementFrom(nextInDocument(container_base));
        return neighbour orelse parentElementOf(container_base);
    }
    if (container_base.node_type == ELEMENT_NODE and container_base.firstChild() == null and points.start_offset == 0) return container;
    // The node at the point: a text container itself, the child at the
    // offset, the container at offset 0, else the node after the container's
    // subtree.
    const at: ?*dom.NodeBase = if (container_base.node_type == TEXT_NODE or container_base.node_type == COMMENT_NODE or container_base.node_type == PROCESSING_INSTRUCTION_NODE or container_base.node_type == CDATA_SECTION_NODE)
        container_base
    else if (container_base.childAt(points.start_offset)) |child|
        child
    else if (points.start_offset == 0)
        container_base
    else
        nextSkippingChildren(container_base);
    const node = at orelse return null;
    if (node.node_type == DOCUMENT_FRAGMENT_NODE) {
        const root = instanceOf(node) orelse return null;
        if (root.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_host(root) catch null;
    }
    if (direction == .forward) {
        if (elementBefore(node)) |before| return before;
    }
    return elementFrom(node);
}

const ELEMENT_NODE: u8 = 1;
const TEXT_NODE: u8 = 3;
const CDATA_SECTION_NODE: u8 = 4;
const PROCESSING_INSTRUCTION_NODE: u8 = 7;
const COMMENT_NODE: u8 = 8;
const DOCUMENT_FRAGMENT_NODE: u8 = 11;

fn instanceOf(base: *dom.NodeBase) ?*Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(base) orelse return null));
}

/// The node after `node` in tree order.
fn nextInDocument(node: *dom.NodeBase) ?*dom.NodeBase {
    if (node.firstChild()) |child| return child;
    return nextSkippingChildren(node);
}

/// The node after `node`'s subtree in tree order.
fn nextSkippingChildren(node: *dom.NodeBase) ?*dom.NodeBase {
    var at: ?*dom.NodeBase = node;
    while (at) |current| : (at = current.parent_node) {
        if (current.next_sibling) |sibling| return sibling;
    }
    return null;
}

/// The node before `node` in tree order.
fn previousInDocument(node: *dom.NodeBase) ?*dom.NodeBase {
    var previous = node.previousSibling() orelse return node.parent_node;
    while (previous.lastChild()) |child| previous = child;
    return previous;
}

/// The last element before `node` in tree order.
fn elementBefore(node: *dom.NodeBase) ?*Instance {
    var at = previousInDocument(node);
    while (at) |current| : (at = previousInDocument(current)) {
        if (current.node_type == ELEMENT_NODE) return instanceOf(current);
    }
    return null;
}

/// The first element at or after `node` in tree order.
fn elementFrom(node: ?*dom.NodeBase) ?*Instance {
    var at = node;
    while (at) |current| : (at = nextInDocument(current)) {
        if (current.node_type == ELEMENT_NODE) return instanceOf(current);
    }
    return null;
}

/// `node`'s parent element, or its shadow root's host.
fn parentElementOf(node: *dom.NodeBase) ?*Instance {
    const parent = node.parent_node orelse return null;
    if (parent.node_type == ELEMENT_NODE) return instanceOf(parent);
    const root = instanceOf(parent) orelse return null;
    if (root.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_host(root) catch null;
    return null;
}

/// HTML sequential focus navigation, when the user requests the next
/// (forward) or previous (backward) control from the currently focused area
/// of the top-level traversable `document` is in.
pub fn navigateSequentially(document: *Instance, direction: Direction) void {
    // Step 1: the starting point - the focused area, or the document. The
    // host sends the key press to this tab: its designated area, with or
    // without system focus (`designatedFocusedArea`).
    var starting_point = designatedFocusedArea(document);
    if (starting_point.stateAs(interfaces.HTMLOptionElement.State) != null) {
        const picker = @import("forms/select_picker.zig");
        if (picker.ownerSelect(starting_point)) |select| {
            if (picker.isListbox(select) and picker.baseOptions(select)) {
                starting_point = picker.firstFocusable(select, true) orelse starting_point;
            }
        }
    }
    // Step 2: "If there is a sequential focus navigation starting point
    // defined and it is inside starting point, then let starting point be the
    // sequential focus navigation starting point instead" - while the focused
    // area is the viewport of the document the point is in.
    if (isDocument(starting_point)) {
        if (keptStartingPoint(starting_point, direction)) |kept| starting_point = kept;
    }
    var depth: usize = 0;
    while (depth < 64) : (depth += 1) {
        const starting_document = nodeDocument(starting_point) orelse return;
        const start: ?*Instance = if (isDocument(starting_point)) null else starting_point;
        // Steps 4-5.
        if (sequentialSearch(starting_document, start, direction)) |candidate| {
            // Step 6. A root editable element gets the caret at its first
            // position first (Blink's kReset, Gecko's InitializeSelection:
            // selection_focus.caretOnSequentialFocus).
            @import("selection_focus.zig").caretOnSequentialFocus(candidate);
            focusInView(candidate, null, .keyboard);
            return;
        }
        // Step 7: "Otherwise, unset the sequential focus navigation starting
        // point" - the next navigation starts from the document again, not
        // from a point nothing follows (Blink's FocusController::
        // AdvanceFocusInDocumentOrder sets it to null when it finds no
        // element and hands the focus to the browser or a parent frame).
        dom.focused_area.unsetStartPoint(starting_document);
        // Step 8.
        const container = containerOf(starting_document) orelse return leavePage(starting_document);
        // Step 9: continue from the child navigable's container.
        starting_point = container;
    }
}

/// Step 8 of sequential focus navigation, at the end of the page whose top-level
/// document `document` is: "the user agent should transfer focus to its own
/// controls appropriately (if any)". A headless one has none, and may start over
/// at once; but in every browser a page sees its user leave the last field - it
/// commits what was typed and hears `blur` - and the next Tab comes back in, at
/// the end that its direction has. Pages save and check on that, and a page of one
/// field would never hear it (GitHub #1343). So there is one stop outside the page
/// here, which nothing shows. Blink's FocusController::AdvanceFocusInDocumentOrder
/// and WebKit's advanceFocusInDocumentOrder clear the focused element and call
/// ChromeClient::TakeFocus; Gecko's nsFocusManager goes to the tree owner
/// (nsDocShell::TabToTreeOwner). The page keeps the keys, so its window hears of
/// nothing: in a headless Chrome 160 it loses the focus and has it again at once.
fn leavePage(document: *Instance) void {
    if (hasSystemFocus(document)) return focusingSteps(document, null, .keyboard);
    focusUpdateSteps(focusChain(designatedFocusedArea(document)), .{}, null, .keyboard, false, null);
}

// ============================================================================
// Committing a user's edit (6.6.4 focus update steps, step 2.1)
// ============================================================================

/// The text controls whose value the user changed since they were focused
/// or last committed, with the value's hash when the first uncommitted edit
/// began: the table of the top-level traversable the control is in
/// (`BrowsingContext.pending_edits`, a tab's - it was one per thread, and
/// another tab's edits pushed this tab's out). A control is removed when its
/// change is committed; the table holds no heap memory, and an entry whose
/// element was freed is never matched again (its generation).
const PendingEdits = dom.browser_state.BrowsingContext.PendingEditsTable;

/// The pending edits of the top-level traversable `element` is in; null for
/// an element in no browsing context, whose edits are not tracked.
fn pendingEditsOf(element: *Instance) ?*PendingEdits {
    const document = nodeDocument(element) orelse return null;
    const traversable = traversableOf(document) orelse return null;
    return &traversable.pending_edits;
}

fn valueHash(element: *Instance) ?u64 {
    var value = if (form_associated.isInput(element))
        interfaces.HTMLInputElement.get_value(element) catch return null
    else if (form_associated.isTextArea(element))
        interfaces.HTMLTextAreaElement.get_value(element) catch return null
    else
        return null;
    defer value.deinit(element.ctx.allocator);
    return std.hash.Wyhash.hash(0, value.asSlice());
}

/// The user is about to change `element`'s value: remember what it was, if
/// no uncommitted edit is pending for it already.
pub fn willEditByUser(element: *Instance) void {
    const table = pendingEditsOf(element) orelse return;
    const generation = runtime.SlabAllocator.generationOf(element);
    for (table.items[0..table.count]) |edit| {
        if (edit.element == @as(*anyopaque, element) and edit.generation == generation) return;
    }
    const hash = valueHash(element) orelse return;
    const entry: PendingEdits.Edit = .{ .element = element, .generation = generation, .original_hash = hash };
    if (table.count == PendingEdits.capacity) {
        // The oldest goes: its control lost the change it would have fired.
        std.mem.copyForwards(PendingEdits.Edit, table.items[0 .. PendingEdits.capacity - 1], table.items[1..PendingEdits.capacity]);
        table.count -= 1;
    }
    table.items[table.count] = entry;
    table.count += 1;
}

/// Take `element`'s pending edit: whether the user changed its value (it
/// now differs from what it was when the edit began), or it is again what it
/// was. Null: there is none.
fn takePendingEdit(element: *Instance) ?enum { changed, as_before } {
    const table = pendingEditsOf(element) orelse return null;
    const generation = runtime.SlabAllocator.generationOf(element);
    for (table.items[0..table.count], 0..) |edit, index| {
        if (edit.element != @as(*anyopaque, element) or edit.generation != generation) continue;
        std.mem.copyForwards(PendingEdits.Edit, table.items[index .. table.count - 1], table.items[index + 1 .. table.count]);
        table.count -= 1;
        const now = valueHash(element) orelse return null;
        return if (now != edit.original_hash) .changed else .as_before;
    }
    return null;
}

/// Focus update steps step 2.1 for `entry`: "If entry is an input element,
/// and the change event applies to the element, and the element does not
/// have a defined activation behavior, and the user has changed the
/// element's value ... while the control was focused without committing
/// that change ..., then: set entry's user validity to true; fire an event
/// named change at the element, with the bubbles attribute initialized to
/// true." A textarea commits the same way (its section: "any time the user
/// commits the change"), as in every browser. Enter in an input commits
/// through this too, before implicit submission (user_input.zig
/// `defaultKeyDownAction`; GitHub #516): one commit, so the blur after it
/// finds nothing pending.
pub fn commitUserEdit(entry: *Instance) void {
    if (!form_associated.isInput(entry) and !form_associated.isTextArea(entry)) return;
    // A date and time control has said its changes, but for what is typed into its part still.
    if (@import("forms/date_parts.zig").leave(entry)) return;
    const edit = takePendingEdit(entry) orelse return;
    // HTML focus update step 2.1: commit user validity before change. For a
    // field that has its old value again too, which the text leaves out: one
    // that was filled in and emptied is where its user should hear that it is
    // needed (Chrome, Firefox and Safari; docs/deviations.md, GitHub #1726).
    dom.form_controls.setUserValidity(entry, true) catch {};
    if (edit == .as_before) return;
    form_associated.fireSimpleEvent(entry, "change", .{ .bubbles = true }) catch {};
}

test "rules for parsing integers" {
    try std.testing.expectEqual(@as(?i32, 3), parseInteger("3"));
    try std.testing.expectEqual(@as(?i32, -1), parseInteger(" -1"));
    try std.testing.expectEqual(@as(?i32, 12), parseInteger("+12abc"));
    try std.testing.expectEqual(@as(?i32, null), parseInteger(""));
    try std.testing.expectEqual(@as(?i32, null), parseInteger("x1"));
    try std.testing.expectEqual(@as(?i32, null), parseInteger("-"));
    try std.testing.expectEqual(@as(?i32, null), parseInteger("99999999999"));
}
