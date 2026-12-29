//! HTML § 4.10.23 "Resetting a form": each resettable element's reset
//! algorithm. A form's reset() runs the reset algorithm of every resettable
//! element whose form owner is that form; what each algorithm does - clear a
//! dirty value flag, restore checkedness, pick default options - is the
//! element type's own state, and no IDL member reaches it. So each type
//! installs its algorithm here, with a brand check, and the form asks. (The
//! select element's is installed by HTMLOptionElement, which holds the whole
//! selection model: selectedness and dirtiness are the options' state.)
//!
//! Spec: https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#concept-form-reset-control
//!
//! Also supplies each native control's live constraint flags (HTML 4.10.21).
//! lint-impls: hook for HTMLInputElement, HTMLTextAreaElement, HTMLSelectElement, HTMLOptionElement, HTMLButtonElement, HTMLOutputElement, HTMLFieldSetElement, HTMLObjectElement

const std = @import("std");
const hook = @import("hook.zig");
const runtime = @import("runtime");
pub const ValidityFlags = @import("dictionaries").ValidityStateFlags;

/// The whole raw editor text after a genuine user edit, borrowed for the
/// call, and its resulting selection in UTF-16 code units.
pub const UserEdit = struct {
    text: []const u8,
    selection_start: u32,
    selection_end: u32,
    /// The value that it makes, where that is not the sanitized text: a date and time control's, whose
    /// text are the parts that the user has filled (html/forms/date_parts.zig). It has no selection.
    value: ?[]const u8 = null,
};

/// Where the user is in a date and time control (html/forms/date_parts.zig).
pub const PartsCaret = packed struct(u32) {
    /// Among the parts that it shows.
    part: u8 = 0,
    /// How many digits he has typed into that one, or letters of a month's name.
    digits: u8 = 0,
    letters: u8 = 0,
    /// The hour before it was typed as one of 20 to 23.
    from_two: bool = false,
    _: u7 = 0,
};

/// Where a user has come to in a list box, by a key or by a press: the next one goes on from there. HTML 4.10.7 leaves it to the browser. It is the select's own,
/// whichever keyboard and pointer come to it, as Chrome, Firefox and WebKit have it (Blink's ListBoxSelectType::active_selection_anchor_, Gecko's
/// HTMLSelectEventListener::mStartSelectionIndex, WebKit's HTMLSelectElement::m_activeSelectionAnchorIndex); html's forms/select_keys.zig reads and writes it.
pub const Choosing = struct {
    /// The option that the last one came to, and the one that a range begins at (Shift).
    end: Row = .{},
    anchor: Row = .{},
    /// Which options were selected then, as one number (`select_keys.Rows.selection`): others now, by the page, and the two above count no more.
    selection: u64 = 0,
    /// Control went away from what is selected with it: Space alone selects there, and lets go.
    is_apart: bool = false,

    /// An option, held weakly: it may go at any time.
    pub const Row = struct {
        option: ?*runtime.Instance = null,
        generation: u64 = 0,

        pub fn of(option: *runtime.Instance) Row {
            return .{ .option = option, .generation = runtime.SlabAllocator.generationOf(option) };
        }

        pub fn get(self: Row) ?*runtime.Instance {
            const option = self.option orelse return null;
            return if (runtime.SlabAllocator.generationOf(option) == self.generation) option else null;
        }
    };
};

/// Whether what a control holds is still what its attributes, its text or its options' attributes give it: the dirty value flag (HTML 4.10.5, 4.10.11), the
/// dirty checkedness flag (4.10.5) and the dirtiness of an option (4.10.10).
pub const Own = packed struct(u8) {
    /// It is not: a user or a script gave it something of its own, which a reset takes away.
    is_set: bool = false,
    /// It was a user who did so last, or who has committed a change since the last reset (4.10.18.1).
    by_user: bool = false,
    /// It was a password once, whatever the control's type is now.
    is_secret: bool = false,
    _: u5 = 0,
};

/// One element type's reset algorithm.
pub const Control = struct {
    /// Whether `element` is of this type.
    is: *const fn (element: *runtime.Instance) bool,
    /// The type's reset algorithm.
    reset: ?*const fn (element: *runtime.Instance) void = null,
    /// Current constraint flags, including for a barred control.
    validity_flags: ?*const fn (element: *runtime.Instance) ValidityFlags = null,
    /// HTML user validity belongs only to input, textarea and select.
    user_validity: ?*const fn (element: *runtime.Instance) bool = null,
    set_user_validity: ?*const fn (element: *runtime.Instance, value: bool) anyerror!void = null,
    user_edit: ?*const fn (element: *runtime.Instance, edit: UserEdit) anyerror!void = null,
    /// For an input, a select and a textarea.
    own: ?*const fn (element: *runtime.Instance) Own = null,
    /// For an input, to read and to write; null for want of memory.
    parts_caret: ?*const fn (element: *runtime.Instance) ?*PartsCaret = null,
    /// For an input: its number's text one step up or down, as `editor_text`'s; null where the
    /// number stays what it is.
    stepped_value: ?*const fn (element: *runtime.Instance, up: bool) anyerror!?runtime.DOMString = null,
    /// Owned with element.ctx.allocator; the caller must deinit the result.
    editor_text: ?*const fn (element: *runtime.Instance) anyerror!runtime.DOMString = null,
    /// The text control selection over the editor text, in UTF-16 code
    /// units - also for an input whose selection APIs do not apply (email,
    /// number: HTML 4.10.5.2.10), which still has one (select() "must cause
    /// the contents of the text control to be fully selected").
    editor_selection: ?*const fn (element: *runtime.Instance) ?EditorSelection = null,
    set_editor_selection: ?*const fn (element: *runtime.Instance, selection: EditorSelection) void = null,
    has_range_limitations: ?*const fn (element: *runtime.Instance) bool = null,
    /// For an input: the coordinate that its image button's last activation
    /// selected (HTML 4.10.5.1.19), (0, 0) at first.
    selected_coordinate: ?*const fn (element: *runtime.Instance) [2]i32 = null,
    selected_index: ?*const fn (select: *runtime.Instance) anyerror!?usize = null,
    set_selected_index: ?*const fn (select: *runtime.Instance, index: ?usize) anyerror!void = null,
    has_selected_option: ?*const fn (select: *runtime.Instance) bool = null,
    set_has_selected_option: ?*const fn (select: *runtime.Instance, value: ?bool) anyerror!void = null,
    /// Whether this insertion also inserted the option's owning select.
    option_owner_unchanged: ?*const fn (select: *runtime.Instance) bool = null,
    /// Diagnostic seam: native tests call it; production algorithms never do.
    selection_invariant: ?*const fn (select: *runtime.Instance) bool = null,
    select_typeahead: ?*const fn (select: *runtime.Instance, text: []const u8, begins: bool) anyerror![]const u8 = null,
    /// For a select, to read and to write.
    choosing: ?*const fn (select: *runtime.Instance) anyerror!*Choosing = null,
    pick_option: ?*const fn (select: *runtime.Instance, option: *runtime.Instance, toggle: bool) anyerror!void = null,
    /// For an option: set its selectedness alone, its dirtiness left as it
    /// is (HTML 4.10.10, the Option() legacy factory function's step 6).
    set_option_selectedness: ?*const fn (option: *runtime.Instance, selected: bool) anyerror!void = null,
    picker_open: ?*const fn (select: *runtime.Instance) bool = null,
    set_picker_open: ?*const fn (select: *runtime.Instance, open: bool) anyerror!void = null,
    selectedcontent_interest: ?*const fn (select: *runtime.Instance) bool = null,
    set_selectedcontent_interest: ?*const fn (select: *runtime.Instance, present: bool) anyerror!void = null,
    /// HTML 4.10.7: a select's "pending selectedcontent update" boolean.
    selectedcontent_pending: ?*const fn (select: *runtime.Instance) bool = null,
    set_selectedcontent_pending: ?*const fn (select: *runtime.Instance, pending: bool) anyerror!void = null,
};

const max_controls = 16;
/// Process-wide, written once at start-up (hook.zig).
var controls: hook.Hook(hook.List(Control, max_controls)) = .init(.empty);

/// Install `control`. Idempotent: installing the same control again adds
/// nothing - and a control is the same only if EVERY function it names is the
/// installed one's. Two installs that share a brand check but supply other
/// algorithms are two entries, and each dispatch below takes the first entry
/// whose check accepts the element and that has the algorithm.
///
/// Not keyed by the brand check: two types may supply algorithms for one
/// predicate (HTMLSelectElement a select's validity flags, HTMLOptionElement
/// its selection model and reset), and a release build makes their two
/// checks, which have the same body, ONE function - LLVM folds identical
/// functions, so `&HTMLSelectElement.isValidationControl ==
/// &HTMLOptionElement.isSelectElement` in the ReleaseSafe runner, and keying
/// by it dropped one type's algorithms in release builds only. Folding can
/// make two predicates equal but never two whole entries that differ, so this
/// table holds what a Debug build's holds, less exact duplicates
/// (docs/lessons/debugging-equal-constants-share-one-address-in-a-release-build.md).
pub fn install(control: Control) void {
    const installed = controls.installing();
    if (installed.contains(control)) return;
    installed.append(control);
}

/// The attribute change steps of a select and of an optgroup, whose types
/// declare the two functions below (dom.node_steps). HTMLOptionElement
/// installs them: both change the selectedness of a select's options, which
/// is the options' state.
pub const SelectionAttributeSteps = struct {
    select: *const fn (*runtime.Instance, SelectAttribute, ?[]const u8, ?[]const u8) void,
    optgroup: *const fn (*runtime.Instance, OptGroupAttribute, ?[]const u8, ?[]const u8) void,
};
/// The attributes the two are for.
pub const SelectAttribute = enum { multiple, size };
pub const OptGroupAttribute = enum { disabled };
const TypeSteps = @import("attribute_change_steps.zig").TypeSteps;
// process-wide: the option impl's selectedness steps - the same two functions for every Browser, installed once at process start (hook.zig)
var selection_attribute_steps: hook.Hook(?SelectionAttributeSteps) = .init(null);

pub fn installSelectionAttributeSteps(steps: SelectionAttributeSteps) void {
    selection_attribute_steps.install(steps);
}

/// HTML 4.10.7: a select's multiple or size attribute changed.
pub const select_attribute_steps: TypeSteps = .of(SelectAttribute, selectAttributeChanged);

fn selectAttributeChanged(select: *runtime.Instance, name: SelectAttribute, old_value: ?[]const u8, value: ?[]const u8) void {
    (selection_attribute_steps.get() orelse return).select(select, name, old_value, value);
}

/// HTML 4.10.9: an optgroup's disabled attribute changed.
pub const optgroup_attribute_steps: TypeSteps = .of(OptGroupAttribute, optgroupAttributeChanged);

fn optgroupAttributeChanged(group: *runtime.Instance, name: OptGroupAttribute, old_value: ?[]const u8, value: ?[]const u8) void {
    (selection_attribute_steps.get() orelse return).optgroup(group, name, old_value, value);
}

/// Run `element`'s reset algorithm, if its type has one installed.
pub fn reset(element: *runtime.Instance) void {
    for (controls.read().slice()) |control| {
        if (control.reset) |run| if (control.is(element)) return run(element);
    }
}

/// Read the flags from the first matching type that supplies them. A type
/// can register its reset and validity algorithms in separate entries.
pub fn validityFlags(element: *runtime.Instance) ValidityFlags {
    for (controls.read().slice()) |control| {
        if (control.validity_flags) |flags| if (control.is(element)) return flags(element);
    }
    return .{};
}

/// HTML 4.10.18.1: initially false; unsupported element types have no flag.
pub fn userValidity(element: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.user_validity) |read| if (control.is(element)) return read(element);
    }
    return false;
}

pub fn setUserValidity(element: *runtime.Instance, value: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_user_validity) |set| if (control.is(element)) return set(element, value);
    }
}

/// What `element` holds of its own; nothing for what is no input, select or textarea.
pub fn own(element: *runtime.Instance) Own {
    for (controls.read().slice()) |control| {
        if (control.own) |read| if (control.is(element)) return read(element);
    }
    return .{};
}

/// A non-IDL step: script's value/setRangeText writes have different
/// constraint effects. False asks the host to use its existing fallback.
pub fn userEdit(element: *runtime.Instance, edit: UserEdit) anyerror!bool {
    for (controls.read().slice()) |control| {
        if (control.user_edit) |run| if (control.is(element)) {
            try run(element, edit);
            return true;
        };
    }
    return false;
}

/// `element`'s own, for as long as it lives: null for what is no input.
pub fn partsCaret(element: *runtime.Instance) ?*PartsCaret {
    for (controls.read().slice()) |control| {
        if (control.parts_caret) |caret| if (control.is(element)) return caret(element);
    }
    return null;
}

/// What a key that steps a number field makes of its value (HTML 4.10.5.1.12): the caller's to
/// end. Null where it stays what it is, and for what is no number field.
pub fn steppedValue(element: *runtime.Instance, up: bool) anyerror!?runtime.DOMString {
    for (controls.read().slice()) |control| {
        if (control.stepped_value) |step| if (control.is(element)) return step(element, up);
    }
    return null;
}

/// An owned snapshot: a beforeinput listener or the following edit can
/// replace the control's buffer. A missing handler asks the host to fall back.
pub fn editorText(element: *runtime.Instance) anyerror!?runtime.DOMString {
    for (controls.read().slice()) |control| {
        if (control.editor_text) |read| if (control.is(element)) return try read(element);
    }
    return null;
}

/// A text control selection: start and end in UTF-16 code units of the
/// editor text, and whether the focus is at the start (backward).
pub const EditorSelection = struct { start: u32, end: u32, backward: bool = false };

/// The control's text control selection (Control.editor_selection), or null
/// for an element without one.
pub fn editorSelection(element: *runtime.Instance) ?EditorSelection {
    for (controls.read().slice()) |control| {
        if (control.editor_selection) |read| if (control.is(element)) return read(element);
    }
    return null;
}

/// Set the control's text control selection (a user's caret movement).
pub fn setEditorSelection(element: *runtime.Instance, selection: EditorSelection) void {
    for (controls.read().slice()) |control| {
        if (control.set_editor_selection) |write| if (control.is(element)) return write(element, selection);
    }
}

/// HTML: whether the owner defines a minimum or maximum for this control.
pub fn hasRangeLimitations(element: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.has_range_limitations) |read| if (control.is(element)) return read(element);
    }
    return false;
}

/// HTML 4.10.5.1.19: an image button's selected coordinate.
pub fn selectedCoordinate(element: *runtime.Instance) [2]i32 {
    for (controls.read().slice()) |control| {
        if (control.selected_coordinate) |read| if (control.is(element)) return read(element);
    }
    return .{ 0, 0 };
}

pub fn selectedIndex(select: *runtime.Instance) anyerror!?usize {
    for (controls.read().slice()) |control| {
        if (control.selected_index) |read| if (control.is(select)) return read(select);
    }
    return error.NotSupported;
}

pub fn setSelectedIndex(select: *runtime.Instance, index: ?usize) anyerror!void {
    for (controls.read().slice()) |control| {
        if (control.set_selected_index) |set| if (control.is(select)) return set(select, index);
    }
    return error.NotSupported;
}

pub fn pickerOpen(select: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.picker_open) |read| if (control.is(select)) return read(select);
    }
    return false;
}

pub fn setPickerOpen(select: *runtime.Instance, open: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_picker_open) |set| if (control.is(select)) return set(select, open);
    }
    return error.NotSupported;
}

pub fn selectedcontentInterest(select: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.selectedcontent_interest) |read| if (control.is(select)) return read(select);
    }
    return false;
}

pub fn setSelectedcontentInterest(select: *runtime.Instance, present: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_selectedcontent_interest) |set| if (control.is(select)) return set(select, present);
    }
    return error.NotSupported;
}

/// HTML 4.10.7: the select's pending selectedcontent update, initially false.
pub fn selectedcontentPending(select: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.selectedcontent_pending) |read| if (control.is(select)) return read(select);
    }
    return false;
}

pub fn setSelectedcontentPending(select: *runtime.Instance, pending: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_selectedcontent_pending) |set| if (control.is(select)) return set(select, pending);
    }
    return error.NotSupported;
}

test "an element runs the reset algorithm whose brand check accepts it, installed once" {
    // The test's control: its count lives in the test, not in the product.
    const Test = struct {
        var resets: usize = 0;
        fn is(_: *runtime.Instance) bool {
            return true;
        }
        fn reset(_: *runtime.Instance) void {
            resets += 1;
        }
    };
    const override = controls.overrideForTest(.empty);
    defer override.restore();
    // The count is the program's: a run before this one in the process has left its own.
    Test.resets = 0;
    // Never dereferenced: nothing installed reads the element.
    var element: runtime.Instance = undefined;
    reset(&element);
    try std.testing.expectEqual(@as(usize, 0), Test.resets);
    install(.{ .is = &Test.is, .reset = &Test.reset });
    install(.{ .is = &Test.is, .reset = &Test.reset });
    try std.testing.expectEqual(@as(usize, 1), controls.get().len);
    reset(&element);
    try std.testing.expectEqual(@as(usize, 1), Test.resets);
}

test "installs that share a brand check keep their algorithms: a release build makes two types' identical checks one function" {
    // HTMLSelectElement installs a select's validity flags and
    // HTMLOptionElement its selection model and reset, each with its own
    // "is this a select" check. The two checks have the same body, and the
    // ReleaseSafe runner folds them into ONE function (nm: Debug has both
    // symbols, ReleaseSafe only the option's), so both installs arrive with
    // the same `is`. Each must keep its algorithms.
    const Test = struct {
        var resets: usize = 0;
        fn is(_: *runtime.Instance) bool {
            return true;
        }
        fn reset(_: *runtime.Instance) void {
            resets += 1;
        }
    };
    const override = controls.overrideForTest(.empty);
    defer override.restore();
    // The count is the program's: a run before this one in the process has left its own.
    Test.resets = 0;
    const Select = struct {
        fn flags(_: *runtime.Instance) ValidityFlags {
            return .{ .valueMissing = true };
        }
        fn selected(_: *runtime.Instance) !?usize {
            return 3;
        }
    };
    var element: runtime.Instance = undefined;
    install(.{ .is = &Test.is, .validity_flags = &Select.flags });
    install(.{ .is = &Test.is, .reset = &Test.reset, .selected_index = &Select.selected });
    try std.testing.expect(validityFlags(&element).valueMissing orelse false);
    try std.testing.expectEqual(@as(?usize, 3), try selectedIndex(&element));
    reset(&element);
    try std.testing.expectEqual(@as(usize, 1), Test.resets);
}

test "control dispatch skips matching entries without its callback, in either order" {
    const Test = struct {
        var resets: usize = 0;
        fn is(_: *runtime.Instance) bool {
            return true;
        }
        fn reset(_: *runtime.Instance) void {
            resets += 1;
        }
    };
    const ValidityOnly = struct {
        fn is(_: *runtime.Instance) bool {
            return true;
        }
        fn flags(_: *runtime.Instance) @import("dictionaries").ValidityStateFlags {
            return .{ .customError = true };
        }
        fn edit(_: *runtime.Instance, _: UserEdit) !void {}
        fn text(_: *runtime.Instance) !runtime.DOMString {
            return runtime.DOMString.initDupe(std.testing.allocator, "editor");
        }
        fn selected(_: *runtime.Instance) !?usize {
            return 7;
        }
        fn setSelected(_: *runtime.Instance, index: ?usize) !void {
            try std.testing.expectEqual(@as(?usize, 7), index);
        }
    };
    var element: runtime.Instance = undefined;
    for ([_]bool{ false, true }) |validity_first| {
        // Each order on an empty table of the test's own.
        const override = controls.overrideForTest(.empty);
        defer override.restore();
        Test.resets = 0;
        try std.testing.expectEqual(null, try editorText(&element));
        try std.testing.expectError(error.NotSupported, selectedIndex(&element));
        try std.testing.expectError(error.NotSupported, setSelectedIndex(&element, 7));
        try std.testing.expect(!try userEdit(&element, .{ .text = "x", .selection_start = 1, .selection_end = 1 }));
        const validity = Control{ .is = &ValidityOnly.is, .validity_flags = &ValidityOnly.flags, .user_edit = &ValidityOnly.edit, .editor_text = &ValidityOnly.text, .selected_index = &ValidityOnly.selected, .set_selected_index = &ValidityOnly.setSelected };
        const reset_only = Control{ .is = &Test.is, .reset = &Test.reset };
        install(if (validity_first) validity else reset_only);
        install(if (validity_first) reset_only else validity);
        reset(&element);
        try std.testing.expectEqual(@as(usize, 1), Test.resets);
        try std.testing.expect(validityFlags(&element).customError orelse false);
        try std.testing.expectEqual(@as(?usize, 7), try selectedIndex(&element));
        try setSelectedIndex(&element, 7);
        try std.testing.expect(try userEdit(&element, .{ .text = "x", .selection_start = 1, .selection_end = 1 }));
        var text = (try editorText(&element)).?;
        defer text.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("editor", text.asSlice());
    }
}

/// Select-owned summary of the options' stored selectedness, not a node cache.
pub fn hasSelectedOption(select: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.has_selected_option) |read| if (control.is(select)) return read(select);
    }
    return false;
}

/// `value`: null where nobody knows it, and the select looks at its options once somebody asks (`hasSelectedOption`).
pub fn setHasSelectedOption(select: *runtime.Instance, value: ?bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_has_selected_option) |write| if (control.is(select)) return write(select, value);
    }
    return error.NotSupported;
}

/// The select owns the scalar insertion stamp; the option owns its bits.
pub fn optionOwnerUnchanged(select: *runtime.Instance) bool {
    for (controls.read().slice()) |control| {
        if (control.option_owner_unchanged) |read| if (control.is(select)) return read(select);
    }
    return false;
}

/// Read-only, allocation-free diagnostic. Only native tests call this hook;
/// putting the scan in a production write path would make insertion quadratic.
pub fn selectionInvariant(select: *runtime.Instance) bool {
    var found = false;
    for (controls.read().slice()) |control| {
        if (control.selection_invariant) |check| if (control.is(select)) {
            found = true;
            if (!check(select)) return false;
        };
    }
    return found;
}

/// What has been typed at `select` within a second of each other, `text` now;
/// where `text` begins nothing and nothing is begun, no letter. Borrowed until
/// the next typeahead call for this select; no script runs while the caller
/// compares it with option labels.
pub fn selectTypeahead(select: *runtime.Instance, text: []const u8, begins: bool) ![]const u8 {
    for (controls.read().slice()) |control| {
        if (control.select_typeahead) |run| if (control.is(select)) return run(select, text, begins);
    }
    return error.NotSupported;
}

/// Good for as long as `select` is, which a listener may end.
pub fn choosing(select: *runtime.Instance) !*Choosing {
    for (controls.read().slice()) |control| {
        if (control.choosing) |of| if (control.is(select)) return of(select);
    }
    return error.NotSupported;
}

/// Set `option`'s selectedness to `selected` and nothing else: HTML 4.10.10,
/// the Option() legacy factory function's step 6 - which sets no dirtiness,
/// as the `selected` IDL setter does.
pub fn setOptionSelectedness(option: *runtime.Instance, selected: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.set_option_selectedness) |run| if (control.is(option)) return run(option, selected);
    }
    return error.NotSupported;
}

pub fn pickOption(select: *runtime.Instance, option: *runtime.Instance, toggle: bool) !void {
    for (controls.read().slice()) |control| {
        if (control.pick_option) |run| if (control.is(select)) return run(select, option, toggle);
    }
    return error.NotSupported;
}
