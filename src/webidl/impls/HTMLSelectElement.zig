//! Implementation for HTMLSelectElement interface
//!
//! The selection model itself (list of options, selectedness, dirtiness, the
//! reset algorithm) lives in `HTMLOptionElement.zig`, because that is where the
//! state it reads and writes belongs. This file is the select-shaped view of it.

const std = @import("std");
const runtime = @import("runtime");
const forms = @import("html").forms;
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const HTMLSelectElement = interfaces.HTMLSelectElement;

// The element's attributes, read in place (dom.element_data, which Element
// installs).
const element_data = @import("dom").element_data;
const collections = @import("dom").live_collections;
const controls = @import("dom").form_controls;
const form_associated = @import("html").form_associated;

pub const State = HTMLSelectElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
    /// `add()` with an element that is an ancestor of the select.
    HierarchyRequestError,
    /// `add()` with a `before` element that is not inside the select.
    NotFoundError,
};

/// Selection state belongs to the options. The select's custom validity
/// state is made lazily when its constraint API is first used.
///
/// A block of the Browser's arena, registered (dom.orphan_states): a select
/// removed from its tree while script held no wrapper of it is an orphan
/// nothing deinits, and a block of its own had no exit then (lane
/// orphanleak).
pub const InternalState = struct {
    /// The select's insertion and removing steps, dispatched by kind
    /// (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{ .insertion = &insertionSteps, .removing = &removingSteps, .attribute_changed = dom.form_controls.select_attribute_steps };
    /// Nothing is freed for a select whose state nobody asked for: `deinit` below asks the same word.
    pub const plain_teardown: dom.plain_teardown.Level = .nothing_until_made;

    /// The allocator the custom validity message came from: the context's.
    allocator: std.mem.Allocator,
    validation: forms.Validation = .{},
    user_validity: bool = false,
    labels: form_associated.LabelsCache = .{},
    options: dom.same_object_cache.KeptCollection = .{},
    selected_options: dom.same_object_cache.KeptCollection = .{},
    picker_open: bool = false,
    /// Whether one of its options is selected; null until somebody asks, once one of many was let go of.
    has_selected_option: ?bool = false,
    inserted_stamp: ?InsertionStamp = null,
    typeahead: std.ArrayListUnmanaged(u8) = .empty,
    last_typeahead_time: f64 = -std.math.inf(f64),
    choosing: controls.Choosing = .{},
    selectedcontent_interest: bool = false,
    /// HTML 4.10.7 "pending selectedcontent update", initially false.
    selectedcontent_pending: bool = false,

    /// What the state owns, without its element (dom.orphan_states): the
    /// custom validity message, and the ValidityState, labels NodeList,
    /// options and selectedOptions collections a native read made (one
    /// script read is its wrapper's; GH #414 - an orphan never runs the
    /// element's `deinit`, which hands them back: there each goes whole now,
    /// runtime.gc.releaseOwned, as here).
    pub fn deinit(self: *InternalState) void {
        self.validation.deinit(self.allocator);
        self.labels.orphaned();
        self.options.orphaned();
        self.selected_options.orphaned();
        self.typeahead.deinit(self.allocator);
    }
};

/// Identity token only, never a node pointer. Adoption can otherwise make
/// two documents' equal version counters look like the same insertion.
const InsertionStamp = struct { version: u64, document_key: u64 };

const States = @import("dom").orphan_states.Swept(.html_select_element, InternalState);

/// Constraint state is allocated when it is first used - by script, or by
/// matching :valid and :invalid (form_associated.validationState).
fn internalState(instance: *runtime.Instance) !*InternalState {
    const state = instance.getState(State);
    if (state.own._internal) |internal| return internal;
    const internal = try States.create(instance, .{ .allocator = instance.ctx.allocator });
    state.own._internal = internal;
    return internal;
}

fn validationState(instance: *runtime.Instance) !*forms.Validation {
    return &(try internalState(instance)).validation;
}

fn isValidationControl(instance: *runtime.Instance) bool {
    return instance.stateAs(State) != null;
}

fn userValidity(instance: *runtime.Instance) bool {
    return if (instance.getState(State).own._internal) |internal| internal.user_validity else false;
}

fn setUserValidity(instance: *runtime.Instance, value: bool) !void {
    const internal = if (value) try internalState(instance) else instance.getState(State).own._internal orelse return;
    if (internal.user_validity != value) {
        internal.user_validity = value;
        @import("dom").style.dynamicStateChanged(instance);
    }
}

fn constraintFlags(instance: *runtime.Instance) forms.ValidityFlags {
    return problemsOf(nodeOf(instance)).flags();
}

fn nodeOf(instance: *const runtime.Instance) *dom.NodeBase {
    return dom.node_base.ofState(instance.state);
}

/// What the select suffers from (HTML 4.10.21.1, 4.10.7).
fn problemsOf(select: *const dom.NodeBase) forms.Problems {
    const instance = select.instance();
    const internal = (instance.stateAs(State) orelse return .{}).own._internal;
    const given: forms.Given = .of(element_data.ofElement(select));
    return .{
        .custom_error = if (internal) |state| !state.validation.custom_error.isEmpty() else false,
        .value_missing = given.required and nothingIsChosen(select, given),
    };
}

/// Its custom validity error message (HTML 4.10.21.1).
fn customError(instance: *runtime.Instance) []const u8 {
    const internal = (instance.stateAs(State) orelse return "").own._internal orelse return "";
    return internal.validation.custom_error.asSlice();
}

/// HTML 4.10.7 constraint validation: "If the element has its required attribute specified, and either none of the option elements in the
/// select element's list of options have their selectedness set to true, or only the placeholder label option is".
///
/// A list of countries has 250 options, and its choice may be the last: the options keep a word of whether one of them is selected.
fn nothingIsChosen(select: *const dom.NodeBase, given: forms.Given) bool {
    var options: forms.options.Options = .of(select);
    const first = options.next() orelse return true;
    // Unlike cached HTML 4.10.7's paragraph, multiple never has a placeholder,
    // even at size=1. Blink HTMLSelectElement::HasPlaceholderLabelOption,
    // WebKit HTMLSelectElement::hasPlaceholderLabelOption and Gecko
    // HTMLSelectElement::IsValueMissing agree. wpt.fyi aligned stable
    // cc74d2669f (2026-10-06), the-select-element/select-validity.html:
    // Chrome 6/6, Firefox 6/6, Safari 6/6, all harness OK.
    if (!given.multiple and interfaces.HTMLOptionElement.direct_selected(first) and isPlaceholder(select, first, given)) return true;
    const some = hasSelectedOption(select.instance());
    if (@import("builtin").mode == .debug) @import("invariant").assert(some == (selectedOption(select) != null), @src());
    return !some;
}

/// "If a select element has a required attribute specified, does not have a multiple attribute specified, and has a display size of 1; and if
/// the value of the first option element in the select element's list of options (if any) is the empty string, and that option element's parent
/// node is the select element (and not an optgroup element), then that option is the select element's placeholder label option."
fn isPlaceholder(select: *const dom.NodeBase, first: *const dom.NodeBase, given: forms.Given) bool {
    if (given.size and (interfaces.HTMLSelectElement.get_size(select.instance()) catch 0) > 1) return false;
    // HTML 4.10.7: wrappers are permitted; an intervening optgroup
    // prevents the first empty option from being the placeholder.
    if (first.parent_node != select and forms.options.hasOptgroupAncestor(first.instance(), select.instance())) return false;
    const text = interfaces.HTMLOptionElement.direct_value(first) catch {
        var value = interfaces.HTMLOptionElement.get_value(first.instance()) catch return false;
        defer value.deinit(select.instance().ctx.allocator);
        return value.isEmpty();
    };
    return text.len == 0;
}

pub fn installHooks() void {
    @import("dom").form_controls.install(.{
        .is = &isValidationControl,
        .validity_flags = &constraintFlags,
        .user_validity = &userValidity,
        .set_user_validity = &setUserValidity,
        .has_selected_option = &hasSelectedOption,
        .set_has_selected_option = &setHasSelectedOption,
        .option_owner_unchanged = &optionOwnerUnchanged,
        .selection_invariant = &selectionInvariant,
        .select_typeahead = &typeaheadInput,
        .choosing = &choosing,
        .picker_open = &pickerOpen,
        .set_picker_open = &setPickerOpen,
        .selectedcontent_interest = &selectedcontentInterest,
        .set_selectedcontent_interest = &setSelectedcontentInterest,
        .selectedcontent_pending = &selectedcontentPending,
        .set_selectedcontent_pending = &setSelectedcontentPending,
    });
    // The states no deinit reached - orphaned selects' - at their Browser's
    // end.
    States.installSweep();
}

fn currentInsertionStamp(select: *runtime.Instance) ?InsertionStamp {
    const document = (interfaces.Node.get_ownerDocument(select) catch return null) orelse return null;
    return .{
        .version = collections.treeVersion(document) orelse return null,
        .document_key = @intFromPtr(document) ^ runtime.SlabAllocator.generationOf(document),
    };
}

fn selectInstance(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != interfaces.Node.get_ELEMENT_NODE()) return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
    return if (isValidationControl(instance)) instance else null;
}

fn insertionSteps(node: *dom.NodeBase) bool {
    const select = selectInstance(node) orelse return false;
    forms.option_view.came(select);
    const stamp = currentInsertionStamp(select) orelse return false;
    // DOM insert step 7 runs a select before its descendant options. No
    // mutation occurs between those callbacks, even for a linked batch.
    // This implements update-nearest-select step 4 without cached owners.
    (internalState(select) catch return false).inserted_stamp = stamp;
    return true;
}

fn removingSteps(node: *dom.NodeBase, _: ?*dom.NodeBase) bool {
    const select = selectInstance(node) orelse return false;
    const internal = select.getState(State).own._internal orelse return false;
    internal.inserted_stamp = null;
    return true;
}

fn optionOwnerUnchanged(select: *runtime.Instance) bool {
    const internal = select.getState(State).own._internal orelse return false;
    const inserted = internal.inserted_stamp orelse return false;
    const current = currentInsertionStamp(select) orelse return false;
    return std.meta.eql(inserted, current);
}

/// Native-only diagnostic alongside the option owner's bit checks. A
/// removal clears the stamp; a version or document change makes it inert.
fn selectionInvariant(select: *runtime.Instance) bool {
    const internal = select.getState(State).own._internal orelse return true;
    _ = internal.inserted_stamp orelse return true;
    return (interfaces.Node.get_parentNode(select) catch return false) != null;
}

fn hasSelectedOption(instance: *runtime.Instance) bool {
    const internal = instance.getState(State).own._internal orelse return false;
    if (internal.has_selected_option == null) internal.has_selected_option = selectedOption(nodeOf(instance)) != null;
    return internal.has_selected_option.?;
}

fn setHasSelectedOption(instance: *runtime.Instance, value: ?bool) !void {
    if (value != true and instance.getState(State).own._internal == null) return;
    (try internalState(instance)).has_selected_option = value;
}

fn typeaheadInput(instance: *runtime.Instance, text: []const u8, begins: bool) ![]const u8 {
    const internal = try internalState(instance);
    const now = @import("dom").user_activation_state.sharedCurrentTime();
    // Blink TypeAhead's one-second session. Repeated identical characters
    // cycle matches instead of extending the prefix (kCycleFirstChar).
    if (now - internal.last_typeahead_time > 1000 or now < internal.last_typeahead_time) internal.typeahead.clearRetainingCapacity();
    if (!begins and internal.typeahead.items.len == 0) return "";
    internal.last_typeahead_time = now;
    var repeated = text.len != 0 and internal.typeahead.items.len != 0 and internal.typeahead.items.len % text.len == 0;
    if (repeated) {
        var offset: usize = 0;
        while (offset < internal.typeahead.items.len) : (offset += text.len) {
            if (!std.ascii.eqlIgnoreCase(internal.typeahead.items[offset..][0..text.len], text)) {
                repeated = false;
                break;
            }
        }
    }
    try internal.typeahead.appendSlice(internal.allocator, text);
    // Cycling searches one character without discarding the session: after
    // "cc", a following "a" searches "cca", not "ca" (Blink TypeAhead).
    return if (repeated) internal.typeahead.items[0..text.len] else internal.typeahead.items;
}

fn choosing(instance: *runtime.Instance) !*controls.Choosing {
    return &(try internalState(instance)).choosing;
}

fn pickerOpen(instance: *runtime.Instance) bool {
    return if (instance.getState(State).own._internal) |internal| internal.picker_open else false;
}

fn setPickerOpen(instance: *runtime.Instance, open: bool) !void {
    if (!open and instance.getState(State).own._internal == null) return;
    const internal = try internalState(instance);
    if (internal.picker_open != open) {
        internal.picker_open = open;
        @import("dom").style.dynamicStateChanged(instance);
    }
}

fn selectedcontentInterest(instance: *runtime.Instance) bool {
    return if (instance.getState(State).own._internal) |internal| internal.selectedcontent_interest else false;
}

fn setSelectedcontentInterest(instance: *runtime.Instance, present: bool) !void {
    if (!present and instance.getState(State).own._internal == null) return;
    (try internalState(instance)).selectedcontent_interest = present;
}

fn selectedcontentPending(instance: *runtime.Instance) bool {
    const state = instance.stateAs(State) orelse return false;
    return if (state.own._internal) |internal| internal.selectedcontent_pending else false;
}

/// False never allocates the state: the update steps set it on every select.
fn setSelectedcontentPending(instance: *runtime.Instance, pending: bool) !void {
    const state = instance.stateAs(State) orelse return;
    if (!pending and state.own._internal == null) return;
    (try internalState(instance)).selectedcontent_pending = pending;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.labels.deinit(instance);
        if (internal.validation.validity_traced) @import("engine").forgetTracedChild(instance, .{ .name = "validity" });
        internal.validation.deinit(instance.ctx.allocator);
        internal.options.end(instance, "options");
        internal.selected_options.end(instance, "selectedOptions");
        state.own._internal = null;
        States.destroy(instance);
    }
    interfaces.HTMLElement.deinit(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// Indexed setter - sets option at index
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-setter
pub fn call_setter(instance: *runtime.Instance, index: u32, option: ?*runtime.Instance) anyerror!void {
    try forms.options.setIndex(instance, index, option);
}

// ---------------------------------------------------------------------------
// Reflection helpers
//
// Three kinds, not interchangeable:
//   * plain      - the attribute, or "" when absent (name)
//   * boolean    - true by PRESENCE, so disabled="false" is TRUE
//   * enumerated - a missing attribute maps to the MISSING VALUE DEFAULT and an
//                  unrecognised one to the INVALID VALUE DEFAULT
// ---------------------------------------------------------------------------

/// The list of options, owned by the caller.
fn optionList(instance: *runtime.Instance) anyerror!std.ArrayListUnmanaged(*runtime.Instance) {
    const allocator = instance.ctx.allocator;
    var options = std.ArrayListUnmanaged(*runtime.Instance).empty;
    errdefer options.deinit(allocator);
    try forms.options.collect(instance, allocator, &options);
    return options;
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

/// type: not a reflection at all, but whether there is a `multiple` attribute. A direct member (codegen direct_members.zig) and
/// nothing more, as `length` and `selectedIndex` are.
pub fn direct_type(select: *const dom.NodeBase) []const u8 {
    return if (element_data.ofElement(select).indexOfLocal("multiple") != null) "select-multiple" else "select-one";
}

/// Getter for options
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-options
pub fn get_options(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // HTML 4.10.7: a SameObject live HTMLOptionsCollection rooted here.
    const internal = try internalState(instance);
    if (try internal.options.get(instance, "options")) |collection| return collection;
    const collection = try interfaces.HTMLOptionsCollection.init(instance.ctx.allocator, instance.ctx);
    errdefer runtime.Instance.deinit(collection);
    try collections.selectOptions(collection, instance, false);
    try internal.options.keep(instance, collection, "options");
    return collection;
}

/// `options`, while the collection made lives (engines/v8 direct_members.zig answerKept).
pub inline fn kept_options(state: *const State) ?*runtime.Instance {
    const internal = state.own._internal orelse return null;
    return internal.options.live();
}

/// length: the number of options in the select element's list of options.
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-length
pub fn direct_length(select: *const dom.NodeBase) u32 {
    var options: forms.options.Options = .of(select);
    var length: u32 = 0;
    while (options.next()) |_| length += 1;
    return length;
}

/// Getter for selectedOptions
pub fn get_selectedOptions(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = try internalState(instance);
    if (try internal.selected_options.get(instance, "selectedOptions")) |collection| return collection;
    const collection = try interfaces.HTMLCollection.init(instance.ctx.allocator, instance.ctx);
    errdefer runtime.Instance.deinit(collection);
    try collections.selectOptions(collection, instance, true);
    try internal.selected_options.keep(instance, collection, "selectedOptions");
    return collection;
}

/// `selectedOptions`, while the collection made lives (engines/v8 direct_members.zig answerKept).
pub inline fn kept_selectedOptions(state: *const State) ?*runtime.Instance {
    const internal = state.own._internal orelse return null;
    return internal.selected_options.live();
}

/// selectedIndex: the index of the first selected option in the list of options, or -1.
pub fn direct_selectedIndex(select: *const dom.NodeBase) i32 {
    var options: forms.options.Options = .of(select);
    var index: i32 = 0;
    while (options.next()) |option| : (index += 1) if (interfaces.HTMLOptionElement.direct_selected(option)) return index;
    return -1;
}

/// Getter for value
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-value
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // State, not reflection: the value of the first selected option, and "" when
    // nothing is selected. There is no `value` content attribute on a select.
    const option = selectedOption(dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidState) orelse
        return runtime.DOMString.initEmpty();
    return interfaces.HTMLOptionElement.get_value(option.instance());
}

/// `value`, a direct member (codegen direct_members.zig), where the option's is one.
pub fn direct_value(select: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return interfaces.HTMLOptionElement.direct_value(selectedOption(select) orelse return "");
}

/// The first option of the list that is selected.
fn selectedOption(select: *const dom.NodeBase) ?*const dom.NodeBase {
    var options: forms.options.Options = .of(select);
    while (options.next()) |option| if (interfaces.HTMLOptionElement.direct_selected(option)) return option;
    return null;
}

/// Getter for willValidate
pub fn get_willValidate(instance: *runtime.Instance) anyerror!bool {
    return isCandidate(nodeOf(instance));
}

pub fn direct_willValidate(element: *const dom.NodeBase) bool {
    return isCandidate(element);
}

fn isCandidate(select: *const dom.NodeBase) bool {
    return element_data.ofElement(select).indexOfLocal("disabled") == null and !forms.validity.isBarredFromAround(select);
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
    return (try internalState(instance)).labels.get(instance);
}

/// Setter for length
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-htmloptionscollection-length
pub fn set_length(instance: *runtime.Instance, value: u32) anyerror!void {
    try forms.options.setLength(instance, value);
}

/// Setter for selectedIndex
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-selectedindex
pub fn set_selectedIndex(instance: *runtime.Instance, value: i32) anyerror!void {
    // HTML set the selected index: an out-of-range value clears all options
    // without asking for a reset. The option owner checks the upper bound
    // during its one list walk; the interface needs no duplicate list.
    const index: ?usize = if (value >= 0) @intCast(value) else null;
    try controls.setSelectedIndex(instance, index);
}

/// Setter for value
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-value
pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    // HTML value setter: select the first matching value, marking dirtiness.
    var options: forms.options.Options = .of(dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidState);
    var index: usize = 0;
    const match = while (options.next()) |option| : (index += 1) {
        if (try hasValue(option, value.asSlice())) break index;
    } else null;
    try controls.setSelectedIndex(instance, match);
}

fn hasValue(option: *const dom.NodeBase, wanted: []const u8) anyerror!bool {
    if (interfaces.HTMLOptionElement.direct_value(option)) |value| return std.mem.eql(u8, value, wanted) else |_| {}
    var value = try interfaces.HTMLOptionElement.get_value(option.instance());
    defer value.deinit(option.instance().ctx.allocator);
    return std.mem.eql(u8, value.asSlice(), wanted);
}

// ---------------------------------------------------------------------------
// Operations
// ---------------------------------------------------------------------------

/// Operation: item
/// Returns the option element at the specified index
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-item
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const option = direct_item(dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidState, index) orelse return null;
    return option.instance();
}

/// `item`, and so `select[i]`, a direct member (codegen direct_members.zig).
pub fn direct_item(select: *const dom.NodeBase, index: u32) ?*const dom.NodeBase {
    var options: forms.options.Options = .of(select);
    var at: u32 = 0;
    while (options.next()) |option| : (at += 1) if (at == index) return option;
    return null;
}

/// Operation: namedItem
/// Spec: https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-nameditem
pub fn call_namedItem(instance: *runtime.Instance, name: runtime.DOMString) anyerror!?*runtime.Instance {
    // HTML: the same first match in tree order as the options collection.
    return interfaces.HTMLCollection.call_namedItem(try get_options(instance), name);
}

/// Operation: add
/// Spec: https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#dom-htmloptionscollection-add
pub fn call_add(instance: *runtime.Instance, element: typedefs.HTMLOptionElementOrHTMLOptGroupElement, before: webidl.Opt(?typedefs.HTMLElementOrLong)) anyerror!void {
    const option = switch (element) {
        inline else => |object| object,
    };
    // `before`: absent, undefined and null are null; the binding converted
    // the union (an HTMLElement, else a long).
    const reference: ?forms.options.Before = if (before.was_passed) if (before.value) |value| switch (value) {
        .htmlelement => |html_element| .{ .element = html_element },
        .long => |index| .{ .index = index },
    } else null else null;
    try forms.options.add(instance, option, reference);
}

/// Operation: remove
/// Spec: https://html.spec.whatwg.org/multipage/form-elements.html#dom-select-remove
pub fn call_remove(instance: *runtime.Instance) anyerror!void {
    // HTML remove() without an argument removes the select itself.
    try interfaces.Element.call_remove(instance);
}

/// HTML remove(index) runs the options collection removal algorithm.
pub fn call_remove__1(instance: *runtime.Instance, index: i32) anyerror!void {
    try forms.options.remove(instance, index);
}

/// Operation: setCustomValidity
pub fn call_setCustomValidity(instance: *runtime.Instance, @"error": runtime.DOMString) anyerror!void {
    // HTML setCustomValidity steps 1–2: normalize newlines, then replace.
    try (try validationState(instance)).setCustomError(instance.ctx.allocator, @"error".asSlice());
    @import("dom").style.dynamicStateChanged(instance);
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

/// Operation: showPicker
pub fn call_showPicker(instance: *runtime.Instance) anyerror!void {
    // HTML select.showPicker steps 1–4, in order. A failed rendering check
    // does not consume activation. The shared rendering predicate includes
    // skipped contents of applicable content-visibility:hidden ancestors.
    if (form_associated.isDisabled(instance)) return error.InvalidStateError;
    try forms.picker.requireSameOriginWithTop(instance);
    const window = try forms.picker.requireActivation(instance);
    if (!try dom.style.isBeingRendered(instance)) return error.NotSupportedError;
    // Steps 5–6: consume activation, then show the base-select picker.
    @import("html").user_activation.consume(window);
    try forms.select_picker.show(instance);
}

/// Operation: reportValidity
pub fn call_reportValidity(instance: *runtime.Instance) anyerror!bool {
    const element = nodeOf(instance);
    const found = problemsOf(element);
    return !found.any() or try forms.reportValidity(instance, isCandidate(element), found.flags());
}
