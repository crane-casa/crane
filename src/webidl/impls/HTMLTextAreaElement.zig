//! Implementation for HTMLTextAreaElement interface

const std = @import("std");
const runtime = @import("runtime");
const forms = @import("html").forms;
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const HTMLTextAreaElement = interfaces.HTMLTextAreaElement;

// A Text node's data lives in CharacterData's inline/heap storage, NOT in
// Node.InternalState.node_value - that field stays null for parsed and created
// text alike, so reading it yields "" for every textarea. It is read in place
// through dom.character_data, as Node.zig's collectTextContent reads it.
const form_associated = @import("html").form_associated;
const dom = @import("dom");
const log = std.log.scoped(.textarea);

pub const State = HTMLTextAreaElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// The states of a Browser's textareas: a block of its arena each, made with the first thing written to the control
/// (`ownState`), handed back by the control's teardown, and swept at the Browser's end for one that no teardown reached
/// (dom.orphan_states).
const States = dom.orphan_states.Swept(.textarea_states, InternalState);

/// The state of `instance`, or null while nothing was written to it: it is its attributes and its child text content.
fn madeState(instance: *runtime.Instance) ?*InternalState {
    return (instance.stateAs(State) orelse return null).own._internal;
}

/// The state of `instance` for a writer, made now where it has none.
fn ownState(instance: *runtime.Instance) !*InternalState {
    const state = instance.getState(State);
    if (state.own._internal) |internal| return internal;
    // Style may predate this lazy state. Read its presence only on
    // creation; later writes use the bit already held in this entry.
    const internal = try States.create(instance, .{ .has_style_state = dom.style.element_style.existingOf(instance) != null });
    state.own._internal = internal;
    return internal;
}

fn isTextArea(instance: *runtime.Instance) bool {
    return form_associated.isTextArea(instance);
}

fn userValidity(instance: *runtime.Instance) bool {
    return if (madeState(instance)) |internal| internal.user_validity else false;
}

fn setUserValidity(instance: *runtime.Instance, value: bool) !void {
    // A reset of an untouched control creates no sparse entry.
    const internal = if (value) try ownState(instance) else madeState(instance) orelse return;
    if (internal.user_validity != value) {
        internal.user_validity = value;
        dom.style.dynamicStateChanged(instance);
    }
}

/// dom.form_controls: the dirty value flag, and who set it.
fn ownHeld(instance: *runtime.Instance) dom.form_controls.Own {
    const internal = madeState(instance) orelse return .{};
    return .{ .is_set = internal.raw_value != null, .by_user = internal.last_user_edit or internal.user_validity };
}

/// dom.form_controls: "The reset algorithm for textarea elements is to set
/// the user validity and dirty value flag back to false, and set the raw
/// value of element to its child text content."
fn resetAlgorithm(instance: *runtime.Instance) void {
    const internal = madeState(instance) orelse return;
    internal.user_validity = false;
    // HTML 4.10.11 reset: custom validity and its object are not reset.
    if (internal.raw_value) |value| if (internal.allocator) |allocator| allocator.free(value);
    internal.raw_value = null;
    internal.last_user_edit = false;
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#concept-textarea-raw-value
///
/// `value` is element state with a dirty value flag, exactly like
/// `input.value`: it starts out tracking the element's CHILD TEXT CONTENT and
/// detaches permanently once anything assigns to it.
///
///     <textarea>a</textarea>        .value -> "a"   (tracking the children)
///     el.textContent = "b";          .value -> "b"   (still tracking)
///     el.value = "c";                .value -> "c"   (now dirty)
///     el.textContent = "d";          .value -> "c"   (children no longer win)
///                                    .defaultValue -> "d"
///
/// Dirtiness is encoded as the optional being non-null, so a set flag with no
/// value behind it is unrepresentable.
///
/// The stored string is the RAW value. `value` returns the API value, which is
/// the raw value with CRLF and lone CR normalised to LF - so
/// `el.value = "a\r\nb"` reads back "a\nb", which
/// `value-defaultValue-textContent.html` asserts in two places.
pub const InternalState = struct {
    /// The textarea's children changed and cloning steps, dispatched by kind
    /// (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{ .children_changed = &childrenChangedSteps, .children_changed_in_clone = .once, .cloning = &cloningSteps };
    /// A textarea that nothing was written to, by script or by a user, has nothing to end (dom.plain_teardown).
    pub const plain_teardown: dom.plain_teardown.Level = .{ .ended_by = &endState };

    validation: forms.Validation = .{},
    user_validity: bool = false,
    labels: form_associated.LabelsCache = .{},
    /// Owned by `allocator`. Non-null means the dirty value flag is set.
    raw_value: ?[]u8 = null,
    last_user_edit: bool = false,
    /// Monotonic for this control; never copied from a cloned source.
    has_style_state: bool = false,
    /// The allocator raw_value came from, recorded with it: final
    /// teardown's sweep has no element to ask.
    allocator: ?std.mem.Allocator = null,

    /// The selection or text entry cursor, in UTF-16 code units of the API
    /// value (§ 4.10.20); children changed steps persist clamping when the
    /// clean API value shrinks, so later growth cannot restore old offsets.
    selection: form_associated.TextSelection = .{},
    /// Selection API: this control's has-scheduled-selectionchange-event flag.
    selectionchange_scheduled: bool = false,
    /// Select event tasks still queued (form_associated.queueSelectEvent).
    pending_select_tasks: u32 = 0,

    /// Releases what the state OWNS. Deliberately does not null the field
    /// afterwards: the block is handed back to the arena immediately, so the
    /// write would be pointless, and a write through a registry pointer is the
    /// one thing worth not doing on a teardown path.
    pub fn deinit(self: *InternalState) void {
        if (self.allocator) |allocator| self.validation.deinit(allocator);
        // A labels NodeList a native read made, for a textarea its Browser's
        // final sweep reached with no deinit (GH #414); after the element's
        // own `labels.deinit`, nothing.
        self.labels.orphaned();
        if (self.raw_value) |v| {
            if (self.allocator) |a| a.free(v);
        }
    }

    fn setRawValue(self: *InternalState, allocator: std.mem.Allocator, value: []const u8) !void {
        const copy = try allocator.dupe(u8, value);
        // Free AFTER the new copy succeeds, so a failed allocation leaves the
        // old value intact rather than clearing it.
        if (self.raw_value) |old| {
            if (self.allocator) |a| a.free(old);
        }
        self.raw_value = copy;
        self.allocator = allocator;
        self.last_user_edit = false;
    }
};

fn validationState(instance: *runtime.Instance) !*forms.Validation {
    const internal = try ownState(instance);
    if (internal.allocator == null) internal.allocator = instance.ctx.allocator;
    return &internal.validation;
}

fn constraintFlags(instance: *runtime.Instance) forms.ValidityFlags {
    return problemsOf(nodeOf(instance)).flags();
}

fn nodeOf(instance: *const runtime.Instance) *dom.NodeBase {
    return dom.node_base.ofState(instance.state);
}

/// What the textarea suffers from (HTML 4.10.21.1, 4.10.11).
fn problemsOf(element: *const dom.NodeBase) forms.Problems {
    const instance = element.instance();
    const internal = madeState(instance);
    var found: forms.Problems = .{ .custom_error = if (internal) |state| !state.validation.custom_error.isEmpty() else false };
    const given: forms.Given = .of(dom.element_data.ofElement(element));
    // HTML 4.10.11: required, mutable, and an empty API value.
    if (given.required and !given.readonly and isEmpty(element)) found.value_missing = !form_associated.isDisabled(instance);
    // HTML 4.10.19.3–4: dirty and last changed by a user edit. Count
    // normalized API newlines, not the raw CRLF pair.
    if (internal) |state| if (state.last_user_edit and (given.maxlength or given.minlength)) {
        const value = currentApiValue(instance) catch return found;
        defer instance.ctx.allocator.free(value);
        const maximum = interfaces.HTMLTextAreaElement.get_maxLength(instance) catch -1;
        const minimum = interfaces.HTMLTextAreaElement.get_minLength(instance) catch -1;
        // (A text has no more code units than bytes.)
        if (maximum >= 0 and value.len > @as(u32, @intCast(maximum))) found.too_long = form_associated.utf16Length(value) > @as(u32, @intCast(maximum));
        if (minimum >= 0 and value.len != 0) found.too_short = form_associated.utf16Length(value) < @as(u32, @intCast(minimum));
    };
    return found;
}

/// Its custom validity error message (HTML 4.10.21.1).
fn customError(instance: *runtime.Instance) []const u8 {
    return if (madeState(instance)) |state| state.validation.custom_error.asSlice() else "";
}

/// Whether the API value is the empty string: the raw value's newlines are what it changes of it.
fn isEmpty(element: *const dom.NodeBase) bool {
    if (madeState(element.instance())) |internal| if (internal.raw_value) |own| return own.len == 0;
    // Its child text content (HTML 4.10.11), of its Text children alone.
    var child = element.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if ((node.node_type == dom.NodeBase.TEXT_NODE or node.node_type == dom.NodeBase.CDATA_SECTION_NODE) and dom.character_data.Data.ofLeaf(node).getData().len != 0) return false;
    }
    return true;
}

fn editorText(instance: *runtime.Instance) !runtime.DOMString {
    // HTML 4.10.20: selection offsets refer to the API value. Editing must
    // splice that same normalized string, including clean child text content.
    return runtime.DOMString.initOwned(try currentApiValue(instance));
}

fn userEdit(instance: *runtime.Instance, edit: dom.form_controls.UserEdit) !void {
    const internal = try ownState(instance);
    try internal.setRawValue(instance.ctx.allocator, edit.text);
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
    // HTML 4.10.19.3–4: script value/setRangeText writes clear this marker.
    internal.last_user_edit = true;
    const previous_selection = internal.selection;
    internal.selection = .{ .start = edit.selection_start, .end = edit.selection_end, .direction = .none };
    // Selection API selectionchange: user edits also notify an extent or
    // direction change, coalescing through this control's existing flag.
    if (!std.meta.eql(previous_selection, internal.selection))
        dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
}

/// Do not create lazy state just because the control was styled. Its
/// first state creation records an already-existing ElementStyle itself.
fn styleStateCreated(instance: *runtime.Instance) void {
    if (!isTextArea(instance)) return;
    const internal = madeState(instance) orelse return;
    internal.has_style_state = true;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom.style.hooks.install(.{ .textarea_style_state_created = &styleStateCreated });
    // The steps other code runs on textareas (each idempotent).
    dom.form_controls.install(.{ .is = &isTextArea, .reset = &resetAlgorithm, .validity_flags = &constraintFlags, .user_validity = &userValidity, .set_user_validity = &setUserValidity, .user_edit = &userEdit, .own = &ownHeld, .editor_text = &editorText, .editor_selection = &editorSelection, .set_editor_selection = &setEditorSelection });
    States.installSweep();
}

/// HTML 4.10.11 updates a clean raw value from child text on each mutation.
/// 4.10.20's relevant-value-change steps 1.1–2 clamp the selection/cursor
/// immediately, including the empty interval of a replace-all operation.
fn childrenChangedSteps(parent: *dom.NodeBase, _: dom.mutation.ChildrenChange) bool {
    if (parent.node_type != 1) return false;
    const instance_ptr = dom.instance_bridge.getInstance(parent) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    if (!isTextArea(instance)) return false;
    const internal = madeState(instance) orelse return false;
    if (internal.raw_value != null or (internal.selection.start == 0 and internal.selection.end == 0)) return false;
    const value = currentApiValue(instance) catch return false;
    defer instance.ctx.allocator.free(value);
    internal.selection = internal.selection.clamped(form_associated.utf16Length(value));
    return true;
}

/// HTML 4.10.11: "The cloning steps for textarea elements given node, copy,
/// and subtree are to propagate the raw value and dirty value flag from node
/// to copy." Only a textarea has them (dom.node_steps), and one with a clean
/// value has nothing to propagate - the copy starts clean, tracking its own
/// children.
///
/// Beyond the spec's list, Crane's record that the value was last changed
/// by a user edit (`last_user_edit`, read by tooLong and tooShort) travels
/// with it: Gecko HTMLTextAreaElement::Clone copies
/// mLastValueChangeWasInteractive and Blink
/// TextControlElement::CloneNonAttributePropertiesFrom copies
/// last_change_was_user_edit_ (html/semantics/selectors/pseudo-classes/
/// invalid-after-clone.html, PASS in all three at wpt.fyi cc74d2669f).
fn cloningSteps(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) anyerror!bool {
    _ = subtree;
    const source = madeState(node) orelse return false;
    const raw = source.raw_value orelse return false;
    if (!isTextArea(copy)) return false;
    const last_user_edit = source.last_user_edit;
    const target = try ownState(copy);
    try target.setRawValue(copy.ctx.allocator, raw);
    target.last_user_edit = last_user_edit;
    return true;
}

/// HTMLTextAreaElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = madeState(instance) orelse return;
    internal.labels.deinit(instance);
    if (internal.validation.validity_traced) @import("engine").forgetTracedChild(instance, .{ .name = "validity" });
    instance.getState(State).own._internal = null;
    States.destroy(instance);
}

/// `deinitOwn`, where nobody but the heap hears of it (dom.plain_teardown.Level.ended_by). False, and nothing done, otherwise.
fn endState(instance: *runtime.Instance) bool {
    const internal = madeState(instance) orelse return true;
    if (internal.labels.list != null or internal.labels.traced or internal.validation.validity_traced) return false;
    deinitOwn(instance);
    return true;
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

// ---------------------------------------------------------------------------
// Raw value / API value
// ---------------------------------------------------------------------------

/// The element's child text content: the data of the Text node CHILDREN only.
///
/// Not `textContent`, which descends: `<textarea>foo<span>baz</span></textarea>`
/// has textContent "foobaz" and a child text content of "foo", and
/// `value-defaultValue-textContent.html` asserts that difference directly.
fn childTextContent(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);

    var child = interfaces.Node.get_firstChild(instance) catch null;
    while (child) |c| {
        const node_type = interfaces.Node.get_nodeType(c) catch 0;
        if (node_type == interfaces.Node.get_TEXT_NODE() or
            node_type == interfaces.Node.get_CDATA_SECTION_NODE())
        {
            if (dom.character_data.dataOf(c)) |data| {
                try out.appendSlice(allocator, data);
            }
        }
        child = interfaces.Node.get_nextSibling(c) catch null;
    }
    return out.toOwnedSlice(allocator);
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#concept-textarea-api-value
///
/// The raw value with every CRLF pair and every lone CR turned into a single LF.
/// Runs over bytes, which is safe: CR and LF are ASCII and cannot appear inside a
/// multi-byte UTF-8 sequence.
fn apiValue(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, raw.len);

    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '\r') {
            out.appendAssumeCapacity('\n');
            // Swallow the LF of a CRLF pair so it does not become a second break.
            if (i + 1 < raw.len and raw[i + 1] == '\n') i += 1;
            continue;
        }
        out.appendAssumeCapacity(raw[i]);
    }
    return out.toOwnedSlice(allocator);
}

/// The API value, owned by the caller.
fn currentApiValue(instance: *runtime.Instance) ![]u8 {
    const allocator = instance.ctx.allocator;

    if (madeState(instance)) |internal| {
        if (internal.raw_value) |raw| {
            // Dirty: the element's own value wins over the children.
            return apiValue(allocator, raw);
        }
    }
    // Clean: track the child text content.
    const raw = try childTextContent(instance, allocator);
    defer allocator.free(raw);
    return apiValue(allocator, raw);
}

// ---------------------------------------------------------------------------
// IDL attributes
// ---------------------------------------------------------------------------

/// Getter for autocomplete
pub fn get_autocomplete(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return @import("html").autofill.idlValue(instance, .expectation);
}

/// form: the element's form owner. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_form(element: *const dom.NodeBase) ?*const dom.NodeBase {
    return form_associated.formOwnerOf(element);
}

/// type: a constant, not a reflection. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_type(_: *const dom.NodeBase) []const u8 {
    return "textarea";
}

/// Getter for defaultValue
pub fn get_defaultValue(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // The child text content, RAW - defaultValue keeps the CRs that `value`
    // normalises away.
    const allocator = instance.ctx.allocator;
    const text = try childTextContent(instance, allocator);
    if (text.len == 0) {
        allocator.free(text);
        return runtime.DOMString.initEmpty();
    }
    return runtime.DOMString.initOwned(text);
}

/// Getter for value
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const allocator = instance.ctx.allocator;
    const text = try currentApiValue(instance);
    if (text.len == 0) {
        allocator.free(text);
        return runtime.DOMString.initEmpty();
    }
    return runtime.DOMString.initOwned(text);
}

/// `value`, a direct member (codegen direct_members.zig), where it is a text that is kept: the element's own once it has one,
/// else its one Text child's. The newlines of one with a CR are the getter's to normalize.
pub fn direct_value(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    const own: ?[]const u8 = if (madeState(element.instance())) |internal| internal.raw_value else null;
    const text = own orelse clean: {
        const child = element.firstChild() orelse break :clean "";
        if (child.node_type != dom.NodeBase.TEXT_NODE or child.next_sibling != null) return error.AskGeneric;
        break :clean dom.character_data.Data.ofLeaf(child).getData();
    };
    return if (text.len > 1 << 16 or std.mem.indexOfScalar(u8, text, '\r') != null) error.AskGeneric else text;
}

/// Getter for textLength
pub fn get_textLength(instance: *runtime.Instance) anyerror!u32 {
    // The LENGTH of the API value, which WebIDL measures in UTF-16 code units -
    // not bytes and not codepoints. `textarea-textLength.html` pins this with
    // "你好，世界!", 18 UTF-8 bytes and 6 code units.
    const allocator = instance.ctx.allocator;
    const text = try currentApiValue(instance);
    defer allocator.free(text);
    const units = std.unicode.calcUtf16LeLen(text) catch return @intCast(text.len);
    return @intCast(units);
}

/// Getter for willValidate
pub fn get_willValidate(instance: *runtime.Instance) anyerror!bool {
    return isCandidate(nodeOf(instance));
}

pub fn direct_willValidate(element: *const dom.NodeBase) bool {
    return isCandidate(element);
}

fn isCandidate(element: *const dom.NodeBase) bool {
    const given: forms.Given = .of(dom.element_data.ofElement(element));
    return !given.disabled and !given.readonly and !forms.validity.isBarredFromAround(element);
}

/// Getter for validity
pub fn get_validity(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // HTML 4.10.21.3: the same live ValidityState on every access.
    const internal = try validationState(instance);
    if (forms.liveChild(internal.validity, internal.validity_generation)) |validity| return validity;
    const validity = try interfaces.ValidityState.init(instance.ctx.allocator, instance.ctx);
    errdefer runtime.Instance.deinit(validity);
    try @import("dom").custom_elements.setValidityControl(validity, instance);
    if (instance.ctx.hasEngine()) {
        try @import("engine").traceChildChecked(instance, validity, .{ .name = "validity" });
        internal.validity_traced = true;
    }
    internal.validity = validity;
    internal.validity_generation = runtime.SlabAllocator.generationOf(validity);
    return validity;
}

/// Getter for validationMessage
pub fn get_validationMessage(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initDupe(instance.ctx.allocator, direct_validationMessage(nodeOf(instance)));
}

/// HTML 4.10.21.3: "Return the empty string if this element is not a candidate for constraint validation or if this element satisfies its
/// constraints", else the words for what is wrong with it.
pub fn direct_validationMessage(element: *const dom.NodeBase) []const u8 {
    const found = problemsOf(element);
    return if (found.any() and isCandidate(element)) found.message(customError(element.instance())) else "";
}

/// The list of `labels` that has an instance, while it lives: a page's has none (codegen held_results.zig, "Kept objects").
pub inline fn kept_labels(state: *const State) ?*runtime.Instance {
    const internal = state.own._internal orelse return null;
    return internal.labels.live();
}

/// Getter for labels
pub fn get_labels(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return (try ownState(instance)).labels.get(instance);
}

/// The API value's length in UTF-16 code units, for clamping the cursor.
fn apiValueLength(instance: *runtime.Instance) u32 {
    const allocator = instance.ctx.allocator;
    const text = currentApiValue(instance) catch return 0;
    defer allocator.free(text);
    // HTML 4.10.20 counts code units of the API value, including lone
    // surrogates. That DOMString is WTF-8, not necessarily valid UTF-8.
    return form_associated.utf16Length(text);
}

/// The selection as it reads now.
fn currentSelection(instance: *runtime.Instance) form_associated.TextSelection {
    const internal = madeState(instance) orelse return .{};
    return internal.selection.clamped(apiValueLength(instance));
}

/// `currentSelection` for a direct member (codegen direct_members.zig): of an element whose text it can read in place (`direct_value`).
fn selectionOf(element: *const dom.NodeBase) error{AskGeneric}!form_associated.TextSelection {
    const internal = madeState(element.instance()) orelse return .{};
    return internal.selection.clamped(form_associated.utf16Length(try direct_value(element)));
}

pub fn direct_selectionStart(element: *const dom.NodeBase) error{AskGeneric}!u32 {
    return (try selectionOf(element)).start;
}

pub fn direct_selectionEnd(element: *const dom.NodeBase) error{AskGeneric}!u32 {
    return (try selectionOf(element)).end;
}

pub fn direct_textLength(element: *const dom.NodeBase) error{AskGeneric}!u32 {
    return form_associated.utf16Length(try direct_value(element));
}

fn pendingSelectTasks(instance: *runtime.Instance) ?*u32 {
    const internal = madeState(instance) orelse return null;
    return &internal.pending_select_tasks;
}

fn selectionchangeScheduled(instance: *runtime.Instance) ?*bool {
    const internal = madeState(instance) orelse return null;
    return &internal.selectionchange_scheduled;
}

/// The text control selection over the API value (dom.form_controls
/// .editor_selection): what a user's caret movement starts from.
fn editorSelection(instance: *runtime.Instance) ?dom.form_controls.EditorSelection {
    const selection = currentSelection(instance);
    return .{ .start = selection.start, .end = selection.end, .backward = selection.direction == .backward };
}

/// A user's caret movement (dom.form_controls.set_editor_selection): the
/// selection moves and selectionchange is scheduled, as for a user edit;
/// no select event, which is "set the selection range" step 6, script's
/// setSelectionRange() alone (an input's caret moves the same way).
fn setEditorSelection(instance: *runtime.Instance, selection: dom.form_controls.EditorSelection) void {
    const internal = ownState(instance) catch return;
    const length = apiValueLength(instance);
    const start = @min(selection.start, length);
    const end = @min(@max(selection.end, start), length);
    const next: form_associated.TextSelection = .{ .start = start, .end = end, .direction = if (start == end) .none else if (selection.backward) .backward else .forward };
    const previous = internal.selection.clamped(length);
    internal.selection = next;
    if (!std.meta.eql(previous, next)) dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
}

/// "Set the selection range": changes queue select and selectionchange, in the
/// order in which Chrome 160 and Firefox 162 fire them (no text orders the two).
fn setSelectionRange(instance: *runtime.Instance, start: ?u32, end: ?u32, direction: ?[]const u8) !void {
    const internal = try ownState(instance);
    @import("html").field_caret.selectedByScript(instance);
    if (internal.selection.setRange(start, end, direction, apiValueLength(instance))) {
        form_associated.queueSelectEvent(instance, &pendingSelectTasks);
        dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
    }
}

/// Getter for selectionStart
pub fn get_selectionStart(instance: *runtime.Instance) anyerror!u32 {
    // There is no rendered text entry cursor here - no layout, no focus - so this
    // is the API-visible cursor only: what was last assigned, clamped to the
    // current value. React reads selectionStart/selectionEnd to restore the
    // caret after a controlled re-render, which is why this reports a position
    // rather than throwing.
    return currentSelection(instance).start;
}

/// Getter for selectionEnd
pub fn get_selectionEnd(instance: *runtime.Instance) anyerror!u32 {
    return currentSelection(instance).end;
}

/// Getter for selectionDirection
pub fn get_selectionDirection(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned(currentSelection(instance).direction.keyword());
}

/// Setter for defaultValue
pub fn set_defaultValue(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    // "String replace all", i.e. what textContent does: every child goes,
    // elements included.
    try interfaces.Node.set_textContent(instance, value);
}

/// Setter for value: "1. Let oldAPIValue be this element's API value. 2.
/// Set this element's raw value to the new value. 3. Set this element's dirty
/// value flag to true. 4. If the new API value is different from
/// oldAPIValue, then move the text entry cursor position to the end of the
/// text control, unselecting any selected text and resetting the selection
/// direction to "none"."
pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    const old = try currentApiValue(instance);
    defer allocator.free(old);
    const internal = try ownState(instance);
    try internal.setRawValue(allocator, value.asSlice());
    const now = try currentApiValue(instance);
    defer allocator.free(now);
    if (!std.mem.eql(u8, old, now)) {
        const end = form_associated.utf16Length(now);
        internal.selection = .{ .start = end, .end = end, .direction = .none };
        dom.style.dynamicStateChanged(instance);
        dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
        if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
    }
}

/// Setter for selectionStart: "2. Let end be the value of this element's
/// selectionEnd attribute. 3. If end is less than the given value, set end
/// to the given value. 4. Set the selection range with the given value, end,
/// and the value of this element's selectionDirection attribute."
pub fn set_selectionStart(instance: *runtime.Instance, value: u32) anyerror!void {
    const current = currentSelection(instance);
    try setSelectionRange(instance, value, @max(current.end, value), current.direction.keyword());
}

/// Setter for selectionEnd: "Set the selection range with the value of this
/// element's selectionStart attribute, the given value, and the value of
/// this element's selectionDirection attribute."
pub fn set_selectionEnd(instance: *runtime.Instance, value: u32) anyerror!void {
    const current = currentSelection(instance);
    try setSelectionRange(instance, current.start, value, current.direction.keyword());
}

/// Setter for selectionDirection: "Set the selection range with the value of
/// this element's selectionStart attribute, the value of this element's
/// selectionEnd attribute, and the given value."
pub fn set_selectionDirection(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const current = currentSelection(instance);
    try setSelectionRange(instance, current.start, current.end, value.asSlice());
}

/// Operation: select - "Set the selection range with 0 and infinity." It gives the element the focus before that, and scrolls
/// nothing (docs/deviations.md; GitHub #2590).
pub fn call_select(instance: *runtime.Instance) anyerror!void {
    @import("html").focus.focusMethod(instance, null, true);
    try setSelectionRange(instance, 0, std.math.maxInt(u32), null);
}

/// Operation: setSelectionRange
pub fn call_setSelectionRange(instance: *runtime.Instance, start: u32, end: u32, direction: webidl.Opt(runtime.DOMString)) anyerror!void {
    try setSelectionRange(instance, start, end, if (direction.was_passed) direction.value.asSlice() else null);
}

/// setRangeText() steps 2-14 over the API value (textarea: the relevant
/// value), for both overloads.
fn setRangeText(instance: *runtime.Instance, replacement: []const u8, range: ?[2]u32, mode: ?form_associated.SelectionMode) !void {
    const allocator = instance.ctx.allocator;
    const current = try currentApiValue(instance);
    defer allocator.free(current);
    // 3-13.
    const result = try form_associated.setRangeText(allocator, current, currentSelection(instance), replacement, range, mode);
    defer allocator.free(result.value);
    // 2. Set the dirty value flag; 9-10 the relevant value changed.
    const internal = try ownState(instance);
    try internal.setRawValue(allocator, result.value);
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
    // 14. Set the selection range with selection start and selection end.
    try setSelectionRange(instance, result.selection_start, result.selection_end, null);
}

/// Operation: setRangeText(replacement)
pub fn call_setRangeText(instance: *runtime.Instance, replacement: runtime.DOMString) anyerror!void {
    try setRangeText(instance, replacement.asSlice(), null, null);
}

/// Operation: setRangeText(replacement, start, end, selectionMode)
pub fn call_setRangeText__1(instance: *runtime.Instance, replacement: runtime.DOMString, start: u32, end: u32, selectionMode: webidl.Opt(enums.SelectionMode)) anyerror!void {
    try setRangeText(instance, replacement.asSlice(), .{ start, end }, selectionModeOf(selectionMode));
}

/// Operation: checkValidity
pub fn call_checkValidity(instance: *runtime.Instance) anyerror!bool {
    const element = nodeOf(instance);
    const found = problemsOf(element);
    return !found.any() or try forms.checkValidity(instance, isCandidate(element), found.flags());
}

/// One with nothing wrong has no event to fire, and what is around it does not matter.
pub fn direct_checkValidity(element: *const dom.NodeBase) error{AskGeneric}!bool {
    return if (problemsOf(element).any() and isCandidate(element)) error.AskGeneric else true;
}

/// Operation: reportValidity
pub fn call_reportValidity(instance: *runtime.Instance) anyerror!bool {
    const element = nodeOf(instance);
    const found = problemsOf(element);
    return !found.any() or try forms.reportValidity(instance, isCandidate(element), found.flags());
}

/// Operation: setCustomValidity
pub fn call_setCustomValidity(instance: *runtime.Instance, @"error": runtime.DOMString) anyerror!void {
    // HTML setCustomValidity steps 1–2: normalize newlines, then replace.
    try (try validationState(instance)).setCustomError(instance.ctx.allocator, @"error".asSlice());
    dom.style.dynamicStateChanged(instance);
}

/// The SelectionMode argument of setRangeText(replacement, start, end,
/// selectionMode): "preserve" when not given.
fn selectionModeOf(mode: webidl.Opt(enums.SelectionMode)) form_associated.SelectionMode {
    if (!mode.was_passed) return .preserve;
    return switch (mode.value) {
        ._select_ => .select,
        ._start_ => .start,
        ._end_ => .end,
        ._preserve_ => .preserve,
    };
}
