//! Implementation for HTMLOptionElement interface
//!
//! This file owns the SELECTION MODEL for `<select>`/`<option>`: the list of
//! options, selectedness, dirtiness, and the selectedness setting algorithm
//! ("ask for a reset"). `HTMLSelectElement.zig`
//! reaches its selection steps through dom.form_controls; the option owns
//! the state, while the shared forms helper owns option-list traversal.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLOptionElement = interfaces.HTMLOptionElement;
const log = std.log.scoped(.option);
const dom = @import("dom");
const NodeBase = dom.NodeBase;
const selected_content = @import("html").forms.selected_content;
const option_list = @import("html").forms.options;
const controls = dom.form_controls;

// An element's local name, namespace and attributes, read in place
// (dom.element_data, which Element installs).
const element_data = @import("dom").element_data;
// A Text node's data lives in CharacterData's inline/heap storage, NOT in
// Node.InternalState.node_value - that field stays null for parsed and
// created text alike, so reading it yields "" for every option. It is read in
// place through dom.character_data, as Node.zig's collectTextContent reads it.

pub const State = HTMLOptionElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// HTML option selectedness and dirtiness are independent scalars, kept in
/// the option itself. An option has them (`keptOf`) from when the
/// selection model gives it a selectedness that differs from its `selected`
/// attribute, dirtiness, or the single select's processed selection; until
/// then the attribute says whether it is selected. An implicit selection is a real stored bit,
/// so an unread option retains it when removed (row61 Q14/Q21).
pub const InternalState = struct {
    pub const embedded_in_state = true;
    /// The option's insertion, removing and post-connection steps,
    /// dispatched by kind (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{
        .insertion = &insertionSteps,
        .removing = &removingSteps,
        .post_connection = &postConnectionSteps,
        .attribute_changed = .ofQuiet(Stepped, optionAttributeChanged, inNoSelect),
    };
    /// Nothing to end, and nothing to copy, while its attribute says all; and three truths otherwise (dom.plain_teardown).
    pub const plain_teardown: dom.plain_teardown.Level = .{ .ended_by = &endState };

    selectedness: bool = false,
    dirtiness: bool = false,
    /// Selected and processed by a single select. Later, unprocessed members
    /// of one DOM insertion batch must retain their initial selectedness.
    settled: bool = false,
};

const States = runtime.OwnState(State, InternalState);

/// `option`'s own selection state, or null while its `selected` attribute says all there is.
fn keptOf(option: *const runtime.Instance) ?*InternalState {
    return States.get(option);
}

/// Give `option` a selection state of its own.
fn keep(option: *const runtime.Instance, selected: bool, dirtiness: bool, settled: bool) void {
    const state = States.get(option) orelse States.create(option) catch return;
    state.* = .{ .selectedness = selected, .dirtiness = dirtiness, .settled = settled };
}

/// `option` is what its `selected` attribute says from here on.
fn forget(option: *const runtime.Instance) void {
    States.remove(option);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // The select element's reset algorithm is this file's, as the rest of
    // the selection model is: installed before any option exists.
    controls.install(.{ .is = &isSelectElement, .reset = &resetSelect, .selected_index = &selectedIndex, .set_selected_index = &setSelectedIndex, .pick_option = &pickOption, .selection_invariant = &selectionInvariant, .own = &ownSelection });
    controls.install(.{ .is = &isOptionElement, .set_option_selectedness = &setSelectednessAlone });
    dom.attribute_change_steps.install("option", InternalState.node_steps.attribute_changed.?);
    // A select's and an optgroup's change the selection model too: their
    // impls declare the two functions that reach these.
    controls.installSelectionAttributeSteps(.{ .select = &selectAttributeChanged, .optgroup = &optgroupAttributeChanged });
    dom.attribute_change_steps.install("select", controls.select_attribute_steps);
    dom.attribute_change_steps.install("optgroup", controls.optgroup_attribute_steps);
    dom.finish_parsing_children.install("option", .{ .finished = &finishedParsingChildren });
    // A moved SUBTREE may hold options, whatever its root is: not the option's own kind's step.
    dom.node_steps.registerMoving(.{ .run = &movingSteps, .filter = .{ .elements = true, .subtree_root = true }, .phase = .before_kind });
}

/// HTML option children parsed steps, given option.
fn finishedParsingChildren(option: *runtime.Instance) void {
    // 1. Let select be option's cached nearest ancestor select element.
    // 2. If select is null or option's selectedness is false, then return.
    const select = ownerSelect(option) orelse return;
    if (!dom.form_controls.selectedcontentInterest(select)) return;
    if (!ownSelectedness(option)) return;
    // 3. Update a select's descendant selectedcontent elements given select.
    selected_content.updateAll(select) catch {};
}

/// HTML option post-connection steps, given insertedOption. The update
/// happens here rather than in the insertion steps, as the tree is then in
/// a consistent state, and only once when several options are inserted
/// together: the select's pending flag, not this option's selectedness,
/// decides.
fn postConnectionSteps(node: *dom.NodeBase) bool {
    const option = optionInstance(node) orelse return false;
    // 1. Let select be insertedOption's cached nearest ancestor select
    // element. (Crane caches no owner: the ancestor walk answers it, and no
    // script ran since the insertion steps that set it.)
    // 2. If select is null or select's pending selectedcontent update is
    // false, then return.
    const select = ownerSelect(option) orelse return false;
    if (!dom.form_controls.selectedcontentPending(select)) return false;
    // 3. Update a select's descendant selectedcontent elements given select.
    selected_content.updateAll(select) catch {};
    return true;
}

/// HTMLOptionElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    States.remove(instance);
}

/// The same for one that goes without its chain (dom.plain_teardown.Level.ended_by).
fn endState(instance: *runtime.Instance) bool {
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
// Tree helpers
// ---------------------------------------------------------------------------

const HTML_NAMESPACE = "http://www.w3.org/1999/xhtml";
const SVG_NAMESPACE = "http://www.w3.org/2000/svg";

/// The element's local name, or null when `node` is not an element.
fn localName(node: *runtime.Instance) ?[]const u8 {
    const node_type = interfaces.Node.get_nodeType(node) catch return null;
    if (node_type != interfaces.Node.get_ELEMENT_NODE()) return null;
    const data = element_data.of(node) orelse return null;
    return data.localName();
}

fn isElementNamed(node: *runtime.Instance, name: []const u8) bool {
    const local = localName(node) orelse return false;
    return std.ascii.eqlIgnoreCase(local, name);
}

fn hasAttr(instance: *runtime.Instance, comptime attr: []const u8) bool {
    const data = element_data.of(instance) orelse return false;
    return element_data.hasAttribute(data, attr);
}

fn attrValue(instance: *runtime.Instance, comptime attr: []const u8) ?[]const u8 {
    const data = element_data.of(instance) orelse return null;
    const entry = element_data.getAttributeByNamespaceAndLocalName(data, null, attr) orelse return null;
    return entry.value;
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#concept-select-option-list
///
/// A pre-order DESCENDANT walk of the select, not a scan of its children: an
/// option nested inside a `div` inside the select is still in the list, which
/// `select-value.html` ("option is child of div") asserts outright. The walk
/// skips the subtree of a nested `select`, an `hr`, a `datalist`, an `option`,
/// and a NESTED `optgroup`.
const collectOptions = @import("html").forms.options.collect;

/// The select whose list of options contains `option`, or null.
///
/// Walks ancestors rather than re-running `collectOptions`, stopping at the same
/// elements that stop the forward walk so the two agree.
const ownerSelect = @import("html").forms.select_picker.ownerSelect;

/// A list box shows what is chosen in it.
const option_view = @import("html").forms.option_view;

// ---------------------------------------------------------------------------
// Selectedness
// ---------------------------------------------------------------------------

/// What an option says about itself, before the select's reset algorithm.
fn isSelectElement(element: *runtime.Instance) bool {
    return element.stateAs(interfaces.HTMLSelectElement.State) != null;
}

fn isOptionElement(element: *runtime.Instance) bool {
    return element.stateAs(State) != null;
}

/// dom.form_controls, for option elements: set `option`'s selectedness to
/// `selected` and leave its dirtiness - the Option() legacy factory
/// function's step 6 (HTML 4.10.10), which the `selected` setter cannot do:
/// it makes the option dirty, so a later `selected` content attribute change
/// would no longer reach its selectedness (option-element-constructor.html,
/// "does not set dirtiness"; Chrome, Firefox and Safari 11/11).
fn setSelectednessAlone(option: *runtime.Instance, selected: bool) anyerror!void {
    try writeSelection(option, selected, null, null);
}

/// dom.form_controls, for select elements: "The reset algorithm for a select
/// element selectElement is: 1. Set selectElement's user validity to false.
/// 2. For each optionElement of selectElement's list of options: if
/// optionElement has a selected attribute, then set optionElement's
/// selectedness to true; otherwise set it to false; and set optionElement's
/// dirtiness to false. 3. Run the selectedness setting algorithm given
/// selectElement." Removing sparse entries restores the attributes, then
/// the algorithm records its implicit selection before returning.
fn resetSelect(select: *runtime.Instance) void {
    // HTML select reset step 1: false never allocates owner state.
    controls.setUserValidity(select, false) catch return;
    // Reset steps 2–3 can share one borrowed traversal: no script runs
    // between clearing dirtiness and normalizing selectedness. Avoid a
    // temporary option list and re-reading every now-absent sparse entry.
    // These pointers live only on this stack, during the existing tree walk.
    const Reset = struct {
        multiple: bool,
        first: ?*runtime.Instance = null,
        last: ?*runtime.Instance = null,

        fn visit(self: *@This(), option: *runtime.Instance) !void {
            // Reset step 2: removing the override restores the selected
            // attribute and clears dirtiness and insertion settledness.
            const was = ownSelectedness(option);
            const selected = hasAttr(option, "selected");
            forget(option);
            // The styles that ask for :checked hear of it, as in `writeSelection`.
            if (was != selected) dom.style.dynamicStateChanged(option);
            if (selected) {
                // Selectedness setting step 5.1: the last selected option
                // wins in a single select, including a disabled one.
                if (!self.multiple) if (self.last) |previous|
                    try writeSelection(previous, false, false, false);
                self.last = option;
            }
            // Step 5.2: only a single select needs a default candidate.
            if (!self.multiple and self.first == null and !optionIsDisabled(option)) self.first = option;
        }
    };
    var reset: Reset = .{ .multiple = hasAttr(select, "multiple") };
    @import("html").forms.options.forEach(select, &reset, Reset.visit) catch return;
    if (!reset.multiple) {
        // Step 6: select the first enabled option only when no selected
        // attribute won and this is a one-row select.
        if (reset.last == null and displaySize(select) == 1) reset.last = reset.first;
        if (reset.last) |selected| writeSelection(selected, true, false, true) catch return;
    }
    controls.setHasSelectedOption(select, reset.last != null) catch return;
    option_view.chosen(select, .always);
    // HTML select reset algorithm, step 4.
    selected_content.updateAll(select) catch {};
}

/// dom.form_controls, for select elements: whether an option is dirty, which only a user's or a script's choice makes it.
fn ownSelection(select: *runtime.Instance) controls.Own {
    var options: option_list.Options = .of(dom.instance_bridge.getNodeBase(select) orelse return .{});
    while (options.next()) |option| if (keptOf(option.instance())) |state| {
        if (state.dirtiness) return .{ .is_set = true, .by_user = controls.userValidity(select) };
    };
    return .{};
}

// The select's non-IDL steps read this owner's selection model once.
fn selectedIndex(select: *runtime.Instance) !?usize {
    var options: option_list.Options = .of(dom.instance_bridge.getNodeBase(select) orelse return error.InvalidState);
    var index: usize = 0;
    while (options.next()) |option| : (index += 1) if (direct_selected(option)) return index;
    return null;
}

fn setSelectedIndex(select: *runtime.Instance, index: ?usize) !void {
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    try collectOptions(select, select.ctx.allocator, &options);
    const matching = if (index) |i| (if (i < options.items.len) index else null) else null;
    for (options.items, 0..) |option, i| {
        const selected = matching != null and matching.? == i;
        // The selected index/value setter dirties only the matching option.
        try writeSelection(option, selected, if (selected) true else null, selected and !hasAttr(select, "multiple"));
    }
    try controls.setHasSelectedOption(select, matching != null);
    if (matching != null) option_view.chosen(select, .always);
    // HTML set selected index and value setters, step 4.
    try selected_content.updateAll(select);
}

fn ownSelectedness(option: *runtime.Instance) bool {
    if (keptOf(option)) |state| return state.selectedness;
    return hasAttr(option, "selected");
}

fn isSettled(option: *runtime.Instance) bool {
    return if (keptOf(option)) |state| state.settled else false;
}

/// Null flags preserve them; false selectedness always clears settledness.
fn writeSelection(option: *runtime.Instance, selected: bool, dirtiness: ?bool, settled: ?bool) !void {
    const by_attribute = hasAttr(option, "selected");
    const was: InternalState = if (keptOf(option)) |state| state.* else .{ .selectedness = by_attribute };
    const dirty = dirtiness orelse was.dirtiness;
    const processed = selected and (settled orelse was.settled);
    if (dirty or processed or selected != by_attribute) keep(option, selected, dirty, processed) else forget(option);
    if (was.selectedness == selected) return;
    @import("dom").style.dynamicStateChanged(option);
    @import("dom").layout_source.takenChanged(option);
}

fn deselectOthers(options: []const *runtime.Instance, chosen: *runtime.Instance) !void {
    return deselectOthersForInsertion(options, chosen, false);
}

fn deselectOthersForInsertion(options: []const *runtime.Instance, chosen: *runtime.Instance, inserting: bool) !void {
    var after_chosen = false;
    for (options) |option| if (option != chosen) {
        // DOM insert step 7 processes fragment children in order. Crane's
        // batch links them first; later unprocessed selected options have
        // not reached their own insertion steps yet (row61 Q25).
        if (inserting and after_chosen and ownSelectedness(option) and !isSettled(option)) continue;
        try writeSelection(option, false, null, false);
    } else {
        after_chosen = true;
    };
}

fn pickOption(select: *runtime.Instance, option: *runtime.Instance, toggle: bool) !void {
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    try collectOptions(select, select.ctx.allocator, &options);
    if (std.mem.indexOfScalar(*runtime.Instance, options.items, option) == null) return;
    const selected = if (toggle) !ownSelectedness(option) else true;
    try writeSelection(option, selected, true, selected and !hasAttr(select, "multiple"));
    if (selected and !hasAttr(select, "multiple")) try deselectOthers(options.items, option);
    try controls.setHasSelectedOption(select, selectedIndexOf(options.items) != null);
    // Pick/toggle does not ask for reset or update selectedcontent inline:
    // those notifications belong to the queued element task (row61 Q3(c)).
}

/// The attributes `optionAttributeChanged` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { disabled, selected };

fn optionAttributeChanged(option: *runtime.Instance, name: Stepped, old: ?[]const u8, value: ?[]const u8) void {
    if ((old != null) == (value != null)) return;
    if (name == .disabled) {
        resetAfterDisabledChange(option);
        return;
    }
    // The hook runs after the attribute write. A stored bit preserves the
    // old selection, otherwise the previous attribute gives it.
    const previous = if (keptOf(option)) |state| state.* else InternalState{ .selectedness = old != null };
    var changed = false;
    if (!previous.dirtiness) {
        changed = previous.selectedness != (value != null);
        forget(option);
    }
    const select = ownerSelect(option) orelse return;
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    collectOptions(select, select.ctx.allocator, &options) catch return;
    if (changed and value != null and !hasAttr(select, "multiple")) deselectOthers(options.items, option) catch return;
    if (changed and value != null) option_view.chosen(select, .always);
    changed = (setSelectednessForList(select, options.items) catch return) or changed;
    if (changed) selected_content.updateAll(select) catch {};
}

/// An option that no select has is selected, or disabled, for itself alone (dom.attribute_change_steps TypeSteps.quiet).
fn inNoSelect(option: *runtime.Instance, _: Stepped) bool {
    return ownerSelect(option) == null;
}

fn resetAfterDisabledChange(node: *runtime.Instance) void {
    const select = ownerSelect(node) orelse return;
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    collectOptions(select, select.ctx.allocator, &options) catch return;
    // Reset selectedness uses the stored bits, not a guess from the NEW
    // disabled attributes. Only an actual selection change clones content.
    if (setSelectednessForList(select, options.items) catch return) selected_content.updateAll(select) catch {};
}

fn optgroupAttributeChanged(group: *runtime.Instance, _: controls.OptGroupAttribute, old: ?[]const u8, value: ?[]const u8) void {
    if ((old != null) != (value != null)) resetAfterDisabledChange(group);
}

fn parsedSize(value: ?[]const u8, multiple: bool) u32 {
    const fallback: u32 = if (multiple) 4 else 1;
    const raw = value orelse return fallback;
    const parsed = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\n\r\x0c"), 10) catch return fallback;
    return if (parsed == 0) fallback else parsed;
}

fn selectAttributeChanged(select: *runtime.Instance, name: controls.SelectAttribute, old: ?[]const u8, value: ?[]const u8) void {
    const multiple_change = name == .multiple;
    if (multiple_change and (old != null) == (value != null)) return;
    // The popup of one that has become another kind of control goes: what is taken in it stays (GitHub #2446). One that is a button by another size still is the one that it was (GitHub #2512).
    const data = dom.element_data.of(select) orelse return;
    if (controls.pickerOpen(select) and (multiple_change or dom.selector_matching.selectKindOf(data) == .list_box)) @import("html").popover.hidePicker(select, true) catch {};
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    collectOptions(select, select.ctx.allocator, &options) catch return;
    // A parser assigns attributes before adding options: preserve that
    // empty-list fast path, with nothing to reset. A multiple change still
    // updates the selectedcontent elements ("reset a select's selectedness"
    // given true): it clears their pending update, and clears their
    // contents when multiple went away.
    if (options.items.len == 0) {
        if (multiple_change) selected_content.updateAll(select) catch {};
        return;
    }
    if (multiple_change and value == null) {
        var seen = false;
        for (options.items) |option| {
            if (ownSelectedness(option)) {
                if (seen) writeSelection(option, false, null, false) catch return;
                seen = true;
            }
        }
    }
    const changed = setSelectednessForList(select, options.items) catch return;
    // It may be a list box from now on.
    if (controls.hasSelectedOption(select)) option_view.chosen(select, .at_the_start);
    if (changed or multiple_change) selected_content.updateAll(select) catch {};
}

/// Selectedness setting algorithm, steps 1–7. Dirtiness is unaffected.
fn setSelectednessForList(select: *runtime.Instance, options: []const *runtime.Instance) !bool {
    return setSelectednessForInsertion(select, options, null);
}

fn setSelectednessForInsertion(select: *runtime.Instance, options: []const *runtime.Instance, inserted: ?*runtime.Instance) !bool {
    if (hasAttr(select, "multiple")) {
        for (options) |option| if (isSettled(option)) try writeSelection(option, ownSelectedness(option), null, false);
        try controls.setHasSelectedOption(select, selectedIndexOf(options) != null);
        return false;
    }
    var last: ?*runtime.Instance = null;
    var first: ?*runtime.Instance = null;
    var changed = false;
    var after_inserted = false;
    for (options) |option| {
        if (option == inserted) {
            after_inserted = true;
        } else if (after_inserted and ownSelectedness(option) and !isSettled(option)) continue;
        if (ownSelectedness(option)) {
            if (last) |previous| {
                try writeSelection(previous, false, null, false);
                changed = true;
            }
            last = option;
        }
        if (first == null and !optionIsDisabled(option)) first = option;
    }
    if (last == null and first != null and displaySize(select) == 1) {
        try writeSelection(first.?, true, null, true);
        last = first;
        changed = true;
    }
    if (last) |selected| try writeSelection(selected, true, null, true);
    try controls.setHasSelectedOption(select, last != null);
    return changed;
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#concept-option-disabled
///
/// The shared algorithm also serves focusability, keeping wrapper and
/// nearest-optgroup handling identical to default selection.
pub fn optionIsDisabled(option: *runtime.Instance) bool {
    return @import("html").forms.options.isDisabled(option);
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#concept-select-size
///
/// Defaults to 1 for a single select and 4 for a multiple select. Preserve
/// the browser size="0" default used by the existing selection model.
pub fn displaySize(select: *runtime.Instance) u32 {
    return parsedSize(attrValue(select, "size"), hasAttr(select, "multiple"));
}

/// Reads never select or normalize: insertion and reset already did so.
fn selectedIndexOf(options: []const *runtime.Instance) ?usize {
    for (options, 0..) |option, i| {
        if (ownSelectedness(option)) return i;
    }
    return null;
}

fn optionInstance(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != interfaces.Node.get_ELEMENT_NODE()) return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
    return if (instance.stateAs(State) != null) instance else null;
}

/// HTML option insertion: update its owner, run selectedness setting, and
/// intentionally leave cloning to the selected option's post-connection step.
fn insertedInto(select: *runtime.Instance, option: *runtime.Instance) !bool {
    const selected = ownSelectedness(option);
    if (hasAttr(select, "multiple")) {
        if (selected) try controls.setHasSelectedOption(select, true);
        if (selected) option_view.chosen(select, .at_the_start);
        return false;
    }
    if (selected) option_view.chosen(select, .always);
    // Blink HTMLSelectElement::OptionInserted likewise avoids a reset for
    // an ordinary append when a selection already exists (row61 Q14).
    if (!selected and controls.hasSelectedOption(select)) return false;
    if (!selected) return selectFirst(select, option);
    var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer options.deinit(select.ctx.allocator);
    try collectOptions(select, select.ctx.allocator, &options);
    // HTML 4.10.7: adding a selected option to a single select deselects
    // its other options, in DOM insertion order (row61 Q25).
    try deselectOthersForInsertion(options.items, option, true);
    return try setSelectednessForInsertion(select, options.items, option);
}

/// The selectedness setting algorithm for a `select` without `multiple` that has no option selected: "if ... display size is 1, and no option elements in the
/// select element's list of options have their selectedness set to true, set the selectedness of the first option element in the list of options in tree order that
/// is not disabled, if any, to true". Whether one is selected now. It goes no further than to that one, and a list box asks none: a page that fills or empties a
/// list does this for each of its options (GitHub #2405). `inserted`: those behind it that came with it, and are selected, have their own steps still.
fn selectFirst(select: *runtime.Instance, inserted: ?*runtime.Instance) !bool {
    if (displaySize(select) == 1) {
        var options: option_list.Options = .of(dom.instance_bridge.getNodeBase(select) orelse return false);
        var after_inserted = false;
        while (options.next()) |node| {
            const option = node.instance();
            if (option == inserted) {
                after_inserted = true;
            } else if (after_inserted and ownSelectedness(option) and !isSettled(option)) continue;
            if (optionIsDisabled(option)) continue;
            try writeSelection(option, true, null, true);
            try controls.setHasSelectedOption(select, true);
            return true;
        }
    }
    try controls.setHasSelectedOption(select, false);
    return false;
}

fn hasSelected(select: *runtime.Instance) bool {
    var options: option_list.Options = .of(dom.instance_bridge.getNodeBase(select) orelse return false);
    return while (options.next()) |node| {
        if (ownSelectedness(node.instance())) break true;
    } else false;
}

/// HTML option insertion steps, given insertedOption.
fn insertionSteps(node: *dom.NodeBase) bool {
    const option = optionInstance(node) orelse return false;
    // 1. Let selects be the result of update an option's nearest ancestor
    // select given insertedOption.
    const select = ownerSelect(option) orelse return false;
    // Update an option's nearest ancestor select, step 4: insertion of a
    // whole select preserves its options' owner, including a cleared
    // selection: no select needs its selectedcontent updated.
    if (controls.optionOwnerUnchanged(select)) return false;
    // Step 6.2-6.3: the selectedness setting algorithm, and the select is
    // one to update when the option is selected or something changed.
    const changed = insertedInto(select, option) catch return true;
    if (!ownSelectedness(option) and !changed) return true;
    // 2. If insertedOption is not connected, then return.
    if (!node.is_connected) return true;
    // 3. For each select of selects: queue an update of a select's
    // descendant selectedcontent elements given select.
    selected_content.queueUpdate(select.ctx.allocator, select) catch {};
    return true;
}

/// Reconstruct only the old ancestor walk, replacing the edge the DOM just
/// changed. No owner pointer is cached. Removal passes the original parent
/// to each descendant; moveBefore passes it only for the moved subtree root.
fn ownerBeforeChange(option: *runtime.Instance, moved_root: ?*dom.NodeBase, old_parent: ?*dom.NodeBase) ?*runtime.Instance {
    var current = dom.instance_bridge.getNodeBase(option) orelse return null;
    var crossed = false;
    var optgroup = false;
    while (true) {
        // A shadow root ends the option-list ancestor walk.
        if (current.node_type == interfaces.Node.get_DOCUMENT_FRAGMENT_NODE() or current.node_type == interfaces.Node.get_DOCUMENT_NODE()) return null;
        const next = if (!crossed and (current == moved_root or (moved_root == null and current.parent_node == null))) blk: {
            crossed = true;
            break :blk old_parent;
        } else current.parent_node;
        current = next orelse return null;
        const ancestor: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(current) orelse return null));
        if (ancestor.stateAs(interfaces.HTMLDataListElement.State) != null or
            ancestor.stateAs(interfaces.HTMLHRElement.State) != null or
            ancestor.stateAs(State) != null) return null;
        if (ancestor.stateAs(interfaces.HTMLOptGroupElement.State) != null) {
            if (optgroup) return null;
            optgroup = true;
        }
        if (isSelectElement(ancestor)) return ancestor;
    }
}

fn changedOwner(option: *runtime.Instance, old_select: ?*runtime.Instance) void {
    const new_select = ownerSelect(option);
    if (old_select == new_select) return;
    if (isSettled(option)) writeSelection(option, ownSelectedness(option), null, false) catch return;
    if (old_select) |select| {
        var changed = false;
        if (hasAttr(select, "multiple")) {
            if (ownSelectedness(option)) controls.setHasSelectedOption(select, hasSelected(select)) catch return;
        } else if (ownSelectedness(option) or !controls.hasSelectedOption(select)) {
            // (The one that goes was the only one that was selected.)
            changed = selectFirst(select, null) catch return;
        }
        if (ownSelectedness(option) or changed) selected_content.queueUpdate(select.ctx.allocator, select) catch {};
    }
    if (new_select) |select| {
        const changed = insertedInto(select, option) catch return;
        if (ownSelectedness(option) or changed) selected_content.queueUpdate(select.ctx.allocator, select) catch {};
    }
}

fn removingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    const option = optionInstance(node) orelse return false;
    changedOwner(option, ownerBeforeChange(option, null, old_parent));
    return true;
}

/// Whether any option was in `root`'s subtree, which moved from `old_parent`.
/// One loop over the tree's links, with no frame a level: a tree is as deep as
/// a page's script makes it (GitHub #796).
fn movedOptions(root: *dom.NodeBase, old_parent: *dom.NodeBase) bool {
    var any = false;
    var at: ?*dom.NodeBase = root;
    while (at) |node| : (at = dom.refcount.nextInTree(root, node)) {
        const option = optionInstance(node) orelse continue;
        changedOwner(option, ownerBeforeChange(option, root, old_parent));
        any = true;
    }
    return any;
}

fn movingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    // Only the root receives the old parent. Walk its own subtree once;
    // descendant callbacks carry null and must not reset the same select again.
    return movedOptions(node, old_parent orelse return false);
}

/// Read-only diagnostic for native tests, never a production write-path
/// assertion. The option owner alone can inspect its private sparse map.
fn selectionInvariant(select: *runtime.Instance) bool {
    const Check = struct {
        any_selected: bool = false,
        settled_count: usize = 0,
        valid: bool = true,
        fn visit(self: *@This(), option: *runtime.Instance) anyerror!void {
            const selected = ownSelectedness(option);
            self.any_selected = self.any_selected or selected;
            if (isSettled(option)) {
                self.settled_count += 1;
                self.valid = self.valid and selected;
            }
        }
    };
    var check: Check = .{};
    option_list.forEach(select, &check, Check.visit) catch return false;
    return check.valid and check.any_selected == controls.hasSelectedOption(select) and
        check.settled_count <= @as(usize, if (hasAttr(select, "multiple")) 0 else 1);
}

// ---------------------------------------------------------------------------
// Text content
// ---------------------------------------------------------------------------

fn isAsciiWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0C;
}

/// Is this element one whose text `option.text` must not descend into?
///
/// HTML `script` and SVG `script`, but not MathML or null-namespace `script`.
/// HTML-aware text step 2.1 tests the namespace and case-sensitive local name,
/// as Blink's IsScriptElement does. Element stores HTML's namespace explicitly.
fn isOpaqueScript(element: *runtime.Instance) bool {
    const local = localName(element) orelse return false;
    if (!std.mem.eql(u8, local, "script")) return false;
    const data = element_data.of(element) orelse return false;
    const slice = data.namespaceSlice() orelse return false;
    return std.mem.eql(u8, slice, HTML_NAMESPACE) or std.mem.eql(u8, slice, SVG_NAMESPACE);
}

/// https://html.spec.whatwg.org/multipage/form-elements.html#get-html-aware-text-content
///
/// The descendant text content, skipping opaque script subtrees. Comments and
/// processing instructions contribute nothing, which falls out of only
/// collecting Text and CDATA nodes. One loop over the tree's links, with no
/// frame a level: an option is as deep as a page's script makes it (GitHub
/// #796).
fn collectHtmlAwareText(
    option: *runtime.Instance,
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
) !void {
    const nextInTree = @import("html").form_associated.nextInTree;
    var at = nextInTree(option, option, false);
    while (at) |node| {
        const node_type = interfaces.Node.get_nodeType(node) catch 0;
        if (node_type == interfaces.Node.get_TEXT_NODE() or
            node_type == interfaces.Node.get_CDATA_SECTION_NODE())
        {
            if (@import("dom").character_data.dataOf(node)) |data| {
                try out.appendSlice(allocator, data);
            }
        }
        at = nextInTree(node, option, node_type == interfaces.Node.get_ELEMENT_NODE() and isOpaqueScript(node));
    }
}

/// https://infra.spec.whatwg.org/#strip-and-collapse-ascii-whitespace
///
/// Byte-wise on purpose: U+00A0 is 0xC2 0xA0 in UTF-8 and neither byte is ASCII
/// whitespace, so a non-breaking space survives untouched - four subtests in
/// `option-text-spaces.html` check precisely that.
fn stripAndCollapse(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);

    var i: usize = 0;
    var pending_space = false;
    while (i < src.len) : (i += 1) {
        const c = src[i];
        if (isAsciiWhitespace(c)) {
            // Only emit a separator once something follows it, which also strips
            // the trailing run without a second pass.
            if (out.items.len != 0) pending_space = true;
            continue;
        }
        if (pending_space) {
            try out.append(allocator, ' ');
            pending_space = false;
        }
        try out.append(allocator, c);
    }
    return out.toOwnedSlice(allocator);
}

/// `option.text`: the stripped and collapsed HTML-aware text content.
fn optionText(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const allocator = instance.ctx.allocator;

    var raw = std.ArrayListUnmanaged(u8).empty;
    defer raw.deinit(allocator);
    try collectHtmlAwareText(instance, allocator, &raw);

    const collapsed = try stripAndCollapse(allocator, raw.items);
    if (collapsed.len == 0) {
        allocator.free(collapsed);
        return runtime.DOMString.initEmpty();
    }
    return runtime.DOMString.initOwned(collapsed);
}

// ---------------------------------------------------------------------------
// Reflection helpers
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// IDL attributes
// ---------------------------------------------------------------------------

/// form, steps 1-3 (HTML 4.10.10, cached 2026-10-17): the nearest ancestor select's form owner, or null when there is no such
/// select. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_form(option: *const NodeBase) ?*const NodeBase {
    const select = ownerSelect(option.instance()) orelse return null;
    return interfaces.HTMLSelectElement.direct_form(dom.instance_bridge.getNodeBase(select) orelse return null);
}

/// Getter for label
pub fn get_label(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // Attribute if present, INCLUDING when it is the empty string, otherwise the
    // option's text. `option-label.html` asserts "" for label="" and "child" for
    // an absent label over " child ".
    if (attrValue(instance, "label")) |value| {
        return runtime.DOMString.initDupe(instance.ctx.allocator, value) catch return error.OutOfMemory;
    }
    return optionText(instance);
}

/// selected: the option's selectedness (HTML 4.10.10). A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_selected(option: *const NodeBase) bool {
    return if (keptOf(option.instance())) |state| state.selectedness else element_data.ofElement(option).indexOfLocal("selected") != null;
}

/// Getter for value
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // NOT plain reflection: with no `value` attribute the option's value is its
    // TEXT. An empty value="" is still an empty value, not a fallback.
    if (attrValue(instance, "value")) |value| {
        return runtime.DOMString.initDupe(instance.ctx.allocator, value) catch return error.OutOfMemory;
    }
    return optionText(instance);
}

/// Getter for text
pub fn get_text(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return optionText(instance);
}

// text, value and label as direct members (codegen direct_members.zig), where the text is one that is kept: an attribute's
// value, or the option's one Text child but for the whitespace around it. A text that is put together is the getters' above.

pub fn direct_text(option: *const NodeBase) error{AskGeneric}![]const u8 {
    const child = option.firstChild() orelse return "";
    if (child.node_type != NodeBase.TEXT_NODE or child.next_sibling != null) return error.AskGeneric;
    const text = dom.character_data.Data.ofLeaf(child).getData();
    if (text.len > 1 << 16) return error.AskGeneric;
    return @import("infra").string.strippedAndCollapsed(text) orelse error.AskGeneric;
}

pub fn direct_value(option: *const NodeBase) error{AskGeneric}![]const u8 {
    return attributeOrText(option, "value");
}

pub fn direct_label(option: *const NodeBase) error{AskGeneric}![]const u8 {
    return attributeOrText(option, "label");
}

inline fn attributeOrText(option: *const NodeBase, comptime name: []const u8) error{AskGeneric}![]const u8 {
    const data = element_data.ofElement(option);
    return data.valueAt(data.indexOfLocal(name) orelse return direct_text(option)).?;
}

/// index: the position in the owning select's list of options, and 0 for an option that is not in one at all - including
/// options in a datalist, which `option-index.html` checks explicitly. A direct member (codegen direct_members.zig) and nothing
/// more.
pub fn direct_index(option: *const NodeBase) i32 {
    const select = ownerSelect(option.instance()) orelse return 0;
    var options: option_list.Options = .of(dom.instance_bridge.getNodeBase(select) orelse return 0);
    var index: i32 = 0;
    while (options.next()) |other| : (index += 1) if (other == option) return index;
    return 0;
}

/// Setter for selected
pub fn set_selected(instance: *runtime.Instance, value: bool) anyerror!void {
    if (ownerSelect(instance)) |select| {
        if (value and !ownSelectedness(instance)) option_view.chosen(select, .always);
        if (hasAttr(select, "multiple")) return setAmongMany(select, instance, value);
        var options: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        defer options.deinit(instance.ctx.allocator);
        try collectOptions(select, instance.ctx.allocator, &options);
        try writeSelection(instance, value, true, value);
        // Whenever selectedness becomes true in a single select, deselect
        // every other option before the selectedness-setting algorithm.
        if (value) try deselectOthers(options.items, instance);
        _ = try setSelectednessForList(select, options.items);
        try selected_content.updateAll(select);
    } else {
        const previous = ownSelectedness(instance);
        keep(instance, value, true, false);
        if (previous != value) @import("dom").style.dynamicStateChanged(instance);
    }
}

/// The same in a select with many choices, where it says nothing of the others: the selectedness setting algorithm ends there for it, and none of them is
/// settled (`selectionInvariant`). So none of them is asked: a key, the mouse and many a script choose or let go of a thousand, one after the other. Whether
/// one is left that is chosen the select finds out when somebody asks for that.
fn setAmongMany(select: *runtime.Instance, option: *runtime.Instance, value: bool) !void {
    const was = ownSelectedness(option);
    try writeSelection(option, value, true, false);
    if (value or was) try controls.setHasSelectedOption(select, if (value) true else null);
    try selected_content.updateAll(select);
}

/// Setter for text
pub fn set_text(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    // "String replace all", i.e. exactly what textContent does: every child goes,
    // including the existing text node - `option-text-setter.html` asserts the
    // old text node is detached rather than updated in place.
    try interfaces.Node.set_textContent(instance, value);
}
