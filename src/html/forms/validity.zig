//! What a control's constraints come to (HTML 4.10.21), for the code of each type of control: the problems that one can have, the attributes that
//! say so, and what is around a control that bars it.
//!
//! A page's form library asks `checkValidity()` of every control at every key, and most have nothing to say. So the first question is one look
//! at the names of the control's attributes (`Given`): where none of them constrains the value, the value is not read. What a value comes to
//! beside a pattern, as an address or between two numbers, an input keeps until the value or one of those attributes is written (HTMLInputElement
//! `judged`). What is around a control is asked last, of one that has a problem, and for `willValidate`: it is not kept.
//!
//! The browsers keep all of it with the control and mark it at each change that it depends on: Blink ListedElement::SetNeedsValidityCheck and
//! SetNeedsWillValidateCheck, with every control below a fieldset told that the fieldset changed (HTMLFieldSetElement::DisabledAttributeChanged);
//! WebKit ValidatedFormListedElement::updateValidity, setDisabledByAncestorFieldset and setDataListAncestorState; Gecko works the flags out at the
//! change (ConstraintValidation::SetValidityState, HTMLInputElement::UpdateAllValidityStates). `validity.valid` Blink works out at each read.
const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
const form_associated = @import("../form_associated.zig");
const attribute_names = dom.attribute_names;
const NodeBase = dom.NodeBase;

pub const Flags = @import("dictionaries").ValidityStateFlags;

/// What a control suffers from (HTML 4.10.21.1).
pub const Problems = packed struct(u16) {
    // Of its value beside its own attributes (`of_the_value`).
    type_mismatch: bool = false,
    pattern_mismatch: bool = false,
    too_long: bool = false,
    too_short: bool = false,
    range_underflow: bool = false,
    range_overflow: bool = false,
    step_mismatch: bool = false,
    // Of what is more than that: a state, or other controls.
    value_missing: bool = false,
    bad_input: bool = false,
    custom_error: bool = false,
    _: u6 = 0,

    pub const of_the_value: u16 = 0x7f;

    pub inline fn any(self: Problems) bool {
        return @as(u16, @bitCast(self)) != 0;
    }

    pub fn flags(self: Problems) Flags {
        return .{
            .valueMissing = self.value_missing,
            .typeMismatch = self.type_mismatch,
            .patternMismatch = self.pattern_mismatch,
            .tooLong = self.too_long,
            .tooShort = self.too_short,
            .rangeUnderflow = self.range_underflow,
            .rangeOverflow = self.range_overflow,
            .stepMismatch = self.step_mismatch,
            .badInput = self.bad_input,
            .customError = self.custom_error,
        };
    }

    /// The words for it (HTML 4.10.21.3 validationMessage: "a suitably localized message that the user agent would show the user"), of a control
    /// whose custom validity error message is `custom_error`.
    pub fn message(self: Problems, custom_error: []const u8) []const u8 {
        if (self.custom_error) return custom_error;
        if (self.value_missing) return "Please fill out this field.";
        if (self.type_mismatch) return "Please enter a value of the correct type.";
        if (self.pattern_mismatch) return "Please match the requested format.";
        if (self.too_long) return "Please shorten this text.";
        if (self.too_short) return "Please lengthen this text.";
        if (self.range_underflow) return "The value is below the minimum.";
        if (self.range_overflow) return "The value is above the maximum.";
        return if (self.any()) "Please enter a valid value." else "";
    }
};

/// Which of the attributes that a control's constraints read an element has: one look at its list, whose names are numbers.
pub const Given = packed struct(u16) {
    type: bool = false,
    disabled: bool = false,
    readonly: bool = false,
    required: bool = false,
    multiple: bool = false,
    pattern: bool = false,
    minlength: bool = false,
    maxlength: bool = false,
    size: bool = false,
    _: u7 = 0,

    /// The bit of each static name.
    const bits: [attribute_names.static_records.len]u16 = of_names: {
        var list: [attribute_names.static_records.len]u16 = @splat(0);
        for (std.meta.fieldNames(Given), 0..) |name, i| {
            if (!std.mem.eql(u8, name, "_")) list[@backingInt(attribute_names.comptimeLocalId(name))] = 1 << i;
        }
        break :of_names list;
    };

    pub inline fn of(data: dom.element_data.View) Given {
        var found: u16 = 0;
        for (data.data.stored()) |entry| if (entry.name.isStatic()) {
            found |= bits[@backingInt(entry.name)];
        };
        return @bitCast(found);
    }
};

/// Whether something around `field` bars it from constraint validation: a fieldset that disables it (HTML 4.10.18.5), or a datalist (4.10.8).
/// Its own `disabled` is the caller's to look at.
pub fn isBarredFromAround(field: *const NodeBase) bool {
    var node = field.parent_node;
    while (node) |around| : (node = around.parent_node) {
        const vtable = around.instance().vtable;
        if (vtable == &interfaces.HTMLDataListElement.vtable) return true;
        if (vtable == &interfaces.HTMLFieldSetElement.vtable and form_associated.disables(around.instance(), field.instance())) return true;
    }
    return false;
}

test "the attributes that constrain a control have a bit each" {
    try std.testing.expectEqual(@as(u16, 1), Given.bits[@backingInt(attribute_names.comptimeLocalId("type"))]);
    try std.testing.expectEqual(Given{ .required = true }, @as(Given, @bitCast(Given.bits[@backingInt(attribute_names.comptimeLocalId("required"))])));
    try std.testing.expectEqual(@as(u16, 0), Given.bits[@backingInt(attribute_names.comptimeLocalId("class"))]);
}

test "a problem has its flag and its words" {
    try std.testing.expect(!(Problems{}).any());
    try std.testing.expectEqualStrings("", (Problems{}).message(""));
    try std.testing.expectEqualStrings("no", (Problems{ .custom_error = true, .value_missing = true }).message("no"));
    const missing: Problems = .{ .value_missing = true };
    try std.testing.expect(missing.any() and missing.flags().valueMissing.? and !missing.flags().typeMismatch.?);
    try std.testing.expectEqual(@as(u16, 0), @as(u16, @bitCast(missing)) & Problems.of_the_value);
}
