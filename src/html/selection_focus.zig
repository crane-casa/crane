//! Selection's editable focus target, independent of caret geometry.
//! Blink FrameSelection::SetFocusedNodeIfNeeded at
//! 8d5ba1795f0c50b90072399d0403389df6eebbd6 focuses the canonical
//! position's root editable element, rather than the raw boundary container.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const editing = @import("execcommand/common.zig");
const focus = @import("focus.zig");
const Instance = runtime.Instance;

fn parent(node: *Instance) ?*Instance {
    return interfaces.Node.get_parentNode(node) catch null;
}

fn rootEditable(node: *Instance) ?*Instance {
    var root = (editing.editingHostOf(node) catch null) orelse return null;
    // Nested contenteditable=true does not divide an already editable
    // region; a contenteditable=false ancestor does.
    while (parent(root)) |p| {
        root = (editing.editingHostOf(p) catch null) orelse break;
    }
    return root;
}

/// Whether `element` is an editor as a whole: no part of another one.
pub fn isEditor(element: *Instance) bool {
    return rootEditable(element) == element;
}

const Candidate = enum { absent, editable, noneditable_block };

fn candidate(node: *Instance) Candidate {
    const kind = interfaces.Node.get_nodeType(node) catch return .absent;
    if (kind == interfaces.Node.get_COMMENT_NODE()) return .absent;
    if (kind == interfaces.Node.get_TEXT_NODE()) {
        if ((interfaces.CharacterData.get_length(node) catch 0) == 0) return .absent;
        return if (editing.isWhitespaceNode(node) catch false) .absent else .editable;
    }
    if (kind != interfaces.Node.get_ELEMENT_NODE()) return .absent;
    const style_hold = (dom.style.computedStyle(node, null) catch null) orelse return .absent;
    defer style_hold.release();
    const style = style_hold.style;
    const display = style.display();
    if (display.box == .none) return .absent;
    if (display.isBlockLevel() and !(editing.isEditableOrEditingHost(node) catch false)) return .noneditable_block;
    return .editable;
}

fn canonicalPositionIsEditable(node: *Instance, offset: u32) bool {
    const kind = interfaces.Node.get_nodeType(node) catch return false;
    if (kind == interfaces.Node.get_TEXT_NODE()) {
        // Q20's 16-row browser probe (2026-10-27): a hidden or empty Text
        // can focus its editable root. Chrome/Safari, unlike Firefox, do
        // not focus collapsible whitespace beside a noneditable block.
        if ((interfaces.CharacterData.get_length(node) catch 0) == 0 or
            !(editing.isWhitespaceNode(node) catch false)) return true;
        const p = parent(node) orelse return false;
        var index: u32 = 0;
        var current = interfaces.Node.get_firstChild(p) catch null;
        while (current) |child| : (current = interfaces.Node.get_nextSibling(child) catch null) {
            if (child == node) return canonicalPositionIsEditable(p, index);
            index += 1;
        }
        return false;
    }
    if (kind != interfaces.Node.get_ELEMENT_NODE()) return true;
    var left: Candidate = .absent;
    var right: Candidate = .absent;
    var index: usize = 0;
    var current = interfaces.Node.get_firstChild(node) catch null;
    while (current) |child| : (current = interfaces.Node.get_nextSibling(child) catch null) {
        const state = candidate(child);
        if (state != .absent) {
            if (index < offset) left = state else {
                right = state;
                break;
            }
        }
        index += 1;
    }
    // Q10 browser-majority canonicalization (2026-10-27): Chrome/Safari
    // leave focus alone where Firefox focuses the root. Collapsed whitespace
    // next to only a noneditable block supplies no
    // editable caret. Inline noneditable content still permits the host's
    // caret. An empty host does too. The Range itself is never rewritten.
    return left == .editable or right == .editable or (left == .absent and right == .absent);
}

/// The focus() side of the same pairing: focusing a root editable element
/// puts the caret at its start unless the selection is already in it.
/// Blink and WebKit Element::UpdateSelectionOnFocus with focus()'s
/// SelectionBehaviorOnFocus::kRestore ("if this is not the selection's root
/// editable element, collapse to FirstPositionInOrBeforeNode(this)", core/
/// dom/element.cc); Gecko HTMLEditor::OnFocus -> EditorBase::
/// InitializeSelection collapses into the focused editing host likewise.
/// Without it `host.focus(); document.execCommand(...)` finds no range:
/// editing/other/inserttext-after-bold-in-font-face-monospace.html and
/// selectall-in-editinghost.html row 1 pass in Chrome 157, Firefox 160 and
/// Safari 27.2 (wpt.fyi 24ddf405a0). Script focus only: a click places the
/// caret at its hit position (Blink passes kNone for mouse focus). Runs
/// before the focusing steps, so focus listeners see the caret.
pub fn caretOnFocus(element: *Instance) void {
    if (@import("user_input.zig").isTextControl(element)) return; // `intoTextControl`
    const root = rootEditable(element) orelse return;
    if (root != element) return;
    // Only where the focusing steps will focus it (focusPosition's checks).
    if (focus.isHostInert(element)) return;
    if (!(dom.style.engine.isRenderedForFocus(element) catch false)) return;
    const document = interfaces.Node.get_ownerDocument(element) catch return;
    const selection = (interfaces.Document.call_getSelection(document orelse return) catch return) orelse return;
    if (dom.selection.endsOf(selection)) |ends| {
        if (rootEditable(ends.anchor.node) == element) return;
    }
    putCaret(selection, firstCaretPosition(element));
}

/// Sequential focus navigation's side (Tab, Shift+Tab): a root editable
/// element it focuses gets the caret at its first position, wherever the
/// selection was - Blink's FocusController::AdvanceFocusInDocumentOrder
/// focuses with SelectionBehaviorOnFocus::kReset (Element::
/// UpdateSelectionOnFocus: "collapse to FirstPositionInOrBeforeNode",
/// canonicalized), Gecko's HTMLEditor::OnFocus -> EditorBase::
/// InitializeSelection likewise. Runs before the focusing steps, as
/// caretOnFocus. editing/run/caret-navigation-after-removing-line-break.html:
/// all three browsers.
pub fn caretOnSequentialFocus(element: *Instance) void {
    if (@import("user_input.zig").isTextControl(element)) return; // `intoTextControl`
    const root = rootEditable(element) orelse return;
    if (root != element) return;
    if (focus.isHostInert(element)) return;
    if (!(dom.style.engine.isRenderedForFocus(element) catch false)) return;
    const document = interfaces.Node.get_ownerDocument(element) catch return;
    const selection = (interfaces.Document.call_getSelection(document orelse return) catch return) orelse return;
    putCaret(selection, firstCaretPosition(element));
}

/// The caret alone: the focus comes by the steps that follow, which bring the element in view. (`collapse` gives it the focus too, and an element that has it
/// already is not scrolled to.)
fn putCaret(selection: *Instance, to: anytype) void {
    const end: dom.selection.End = .{ .node = to.node, .offset = to.offset };
    dom.selection.setEnds(selection, end, end) catch {};
}

/// The focus comes to `element`. When it is a text control the selection goes into it, whatever
/// brought the focus: the document's Selection is at the point before the control from now on, as in
/// Blink (TextControlElement::UpdateSelectionOnFocus restores the selection of its inner editor,
/// which DOMSelection reports at the host) and Gecko (bug 2032191). html/interaction/focus/
/// focus-selection.html asks it of focus(); a press, a label and a dialog are Chrome 160's and
/// Firefox 162's (wpt-results/lanes/str652/fields-evidence/fieldselection.txt; GitHub #1032).
///
/// `by_tab`: a field of one line has its text selected, whatever the user may do in it, so that what
/// is typed takes its place. HTML leaves what the focus does to a selection to the user agent, and
/// all three browsers do this for the Tab key alone: Blink (HTMLInputElement::
/// UpdateSelectionOnFocus with SelectionBehaviorOnFocus::kReset, by select()), Gecko
/// (HTMLInputElement::PostHandleEvent, for a focus that a key brings) and WebKit (HTMLInputElement::
/// setDefaultSelectionAfterFocus). A text area keeps its caret, as does a field that a script, a
/// label or a dialog focuses (GitHub #1033; tabselect.txt, tabselect2.txt beside it). `select`
/// follows the focus' events, where the selection became another one.
pub fn intoTextControl(element: *Instance, by_tab: bool) void {
    if (!@import("user_input.zig").isTextControl(element)) return;
    if (by_tab and @import("form_associated.zig").isInput(element)) interfaces.HTMLInputElement.call_select(element) catch {};
    dom.selection.enterControl(element);
}

pub const Position = struct { node: *Instance, offset: u32 };

/// The first place inside `root`, an editable element, or the body of a document in design mode, where a user can see a caret and write:
///
/// - in a text, before its first character that does not collapse (CSS Text 3, 4.1.1);
/// - before what is one thing on its line: an image, a control, a frame, a drawing, a line break, a rule, or a part that cannot be written in;
/// - in a list item that is empty, whose marker shows that there is a line (Chrome; Firefox stands before the whole list, also before one with text);
/// - `root` itself, at 0, when it has none of them.
///
/// What nobody sees has none: an element without a box, a text whose `visibility` hides it, and what is inert (Chrome the same; Firefox 162 puts the caret
/// into each of these). In a table it is the first cell's, where both stand before the table: who opens a table writes into it. No standard says it; asked of
/// Chrome 160 and Firefox 162 with 90 bodies in design mode. No geometry: what collapses and what is hidden is the style system's answer.
pub fn firstCaretPosition(root: *Instance) Position {
    var current = interfaces.Node.get_firstChild(root) catch null;
    while (current) |node| {
        if (caretPositionAt(node)) |position| return position;
        current = nextInside(node, root, descendInto(node));
    }
    return .{ .node = root, .offset = 0 };
}

/// The first caret position `node` itself offers, if it is a leaf that
/// holds one.
fn caretPositionAt(node: *Instance) ?Position {
    if (editing.isText(node)) {
        var data = editing.textData(node) catch return null;
        defer data.deinit(node.ctx.allocator);
        const text = data.asSlice();
        if (text.len == 0) return null;
        const first = if ((editing.whiteSpaceAround(node) catch return null).preservesSpaces()) 0 else std.mem.indexOfNone(u8, text, " \t\n\r\x0c") orelse return null;
        // ASCII white-space is one code unit a byte: the byte index is the UTF-16 offset.
        return if (isSeen(parent(node) orelse return null)) .{ .node = node, .offset = @intCast(first) } else null;
    }
    if (!editing.isElement(node)) return null;
    if (editing.displayIsNone(node)) return null;
    // Another namespace's element is a drawing or a formula: a caret inside of it is no place for text.
    const atomic = (editing.isHtmlElementIn(node, &.{ "br", "img", "hr", "input", "select", "textarea", "button", "video", "audio", "canvas", "iframe", "embed", "object", "meter", "progress" }) catch false) or
        !(editing.isHtmlElement(node) catch false) or !(editing.isEditable(node) catch false);
    if (!atomic) {
        const is_empty_item = (editing.isHtmlElementNamed(node, "li") catch false) and (interfaces.Node.get_firstChild(node) catch null) == null;
        return if (is_empty_item and isSeen(node)) .{ .node = node, .offset = 0 } else null;
    }
    if (!isSeen(node)) return null;
    const p = parent(node) orelse return null;
    return .{ .node = p, .offset = editing.indexOf(node) catch return null };
}

/// Whether `visibility` shows `element`'s own text, or `element` where it is one thing.
fn isSeen(element: *Instance) bool {
    if (!editing.isElement(element)) return false;
    const style_hold = (dom.style.computedStyle(element, null) catch null) orelse return true;
    defer style_hold.release();
    return style_hold.style.keyword(.visibility) == .visible;
}

/// Whether the walk goes into `node`'s children: an editable HTML element with
/// a display, that is not inert.
fn descendInto(node: *Instance) bool {
    if (!editing.isElement(node) or editing.displayIsNone(node)) return false;
    if (!(editing.isHtmlElement(node) catch false) or focus.isHostInert(node)) return false;
    return editing.isEditable(node) catch false;
}

/// The next node in tree order inside `root` (into `node`'s children when
/// `descend`).
fn nextInside(node: *Instance, root: *Instance, descend: bool) ?*Instance {
    if (descend) if (interfaces.Node.get_firstChild(node) catch null) |child| return child;
    var current = node;
    while (current != root) {
        if (interfaces.Node.get_nextSibling(current) catch null) |sibling| return sibling;
        current = parent(current) orelse return null;
    }
    return null;
}

/// A primary-button press that hit the editable element `hit` (mousedown's
/// default action, after its focus): the caret goes to the hit position -
/// Blink's SelectionController::HandleMousePressEvent (PositionForPoint of
/// the hit), Gecko's nsIFrame::HandlePress (GetContentOffsetsFromPoint),
/// WebKit's the same. Which position a point maps to is geometry, a read
/// on the renderer (docs/platform-protocol.md 6.9) - except for an element
/// with exactly one caret position, an empty one, where every renderer
/// answers the same: (element, 0) (the integrator's G5 ruling, 2026-11-12:
/// DOM fact, not a stand-in). editing/other/empty-elements-insertion.html's
/// border row and empty-elements-insertion-padding.html: all three pass.
/// TODO(renderer position-for-point): the layout protocol (6.9) has no
/// position-for-point read until approximate geometry's phase 5 adds
/// caretAtPoint (tmp/plans/geo-design.md 2.5), so a press on an element
/// with content places no caret until a renderer answers that read.
pub fn caretAtHit(hit: *Instance) void {
    if ((interfaces.Node.get_nodeType(hit) catch return) != interfaces.Node.get_ELEMENT_NODE()) return;
    if (!(editing.isEditable(hit) catch false) and !(editing.isEditingHost(hit) catch false)) return;
    // One caret position only: no child nodes.
    if ((interfaces.Node.get_firstChild(hit) catch return) != null) return;
    const document = (interfaces.Node.get_ownerDocument(hit) catch return) orelse return;
    const selection = (interfaces.Document.call_getSelection(document) catch return) orelse return;
    dom.selection.collapse(selection, hit, 0) catch {};
}

/// A script has selected `range`: the focus goes to the editable part of the page that has all of it, where the user's next key would change it.
/// The Selection API and HTML say nothing of the focus here. Asked of Chrome 160 and Firefox 162 with 28 selections (wpt-results/lanes/cmds1/evidence/
/// selfocus/), and seen of Safari 27.3 in a web test: a selection within one such part has the focus go there, by whatever method, and one with an end
/// outside of it leaves the focus where it is. Where an inner part has one end and the part around it the other, the outer one has the whole selection,
/// whichever way it was made (Firefox; Chrome goes by where it ends).
pub fn focusRange(range: *Instance) void {
    // Nothing between its ends: a caret, which has a rule of its own beside white space.
    if (interfaces.AbstractRange.get_collapsed(range) catch return) {
        const node = interfaces.AbstractRange.get_startContainer(range) catch return;
        return focusPosition(node, interfaces.AbstractRange.get_startOffset(range) catch return);
    }
    // Both ends are in the same parts of the page as the innermost node that has them both.
    const around = interfaces.Range.get_commonAncestorContainer(range) catch return;
    if (focus.isHostInert(around)) return;
    focusRoot(rootEditable(around) orelse return);
}

pub fn focusPosition(node: *Instance, offset: u32) void {
    // Q20: inert descendants do not move focus, even in an editable root
    // (Chrome/Safari majority; Firefox focuses the root).
    if (focus.isHostInert(node)) return;
    const root = rootEditable(node) orelse return;
    if (!canonicalPositionIsEditable(node, offset)) return;
    focusRoot(root);
}

fn focusRoot(root: *Instance) void {
    // Existing focusing steps handle root eligibility, delegation and
    // reentrant events. This is the final operation: listeners may replace
    // the Range, remove the target or navigate without a subsequent node read.
    if (!(dom.style.engine.isRenderedForFocus(root) catch false) or focus.isHostInert(root)) return;
    focus.focusingSteps(root, null, .other);
}
