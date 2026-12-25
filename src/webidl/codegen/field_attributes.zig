//! Attributes whose getter returns a field of their object's State and does nothing else (lane bind621, GitHub #621): where a
//! pointer was, a rectangle's width, which key was held. Such an object is made with its values, and a page reads them one by
//! one - three or four an event, for every event of a drag.
//!
//! Codegen writes a State field for each attribute of an interface (writer.zig). For one that is listed here it writes the
//! getter too, and the direct member the binding answers script with (engines/v8 direct_members.zig): the impl has neither,
//! only what sets the field. WebIDL says as much of an event's attribute - DOM 2.2: "the attribute must return the value it was
//! initialized to" - and Geometry Interfaces 1 of a point's, a rectangle's and a matrix's.
//!
//! An entry is refused whose attribute is not a boolean, an integer or a number: a string has an owner, an object a wrapper.
const std = @import("std");
const types = @import("types.zig");

pub const Entry = struct {
    /// The interface that declares the attributes.
    definer: []const u8,
    /// The parent whose fields they are, for WebIDL's `inherit attribute`: DOMRect's x is DOMRectReadOnly's, with a setter.
    of: ?[]const u8 = null,
    attributes: []const []const u8,
};

pub const entries = [_]Entry{
    .{ .definer = "AnimationEvent", .attributes = &.{"elapsedTime"} },
    .{ .definer = "CloseEvent", .attributes = &.{ "wasClean", "code" } },
    .{ .definer = "DOMMatrix", .of = "DOMMatrixReadOnly", .attributes = &.{ "m11", "m12", "m13", "m14", "m21", "m22", "m23", "m24", "m31", "m32", "m33", "m34", "m41", "m42", "m43", "m44" } },
    .{ .definer = "DOMMatrixReadOnly", .attributes = &.{ "m11", "m12", "m13", "m14", "m21", "m22", "m23", "m24", "m31", "m32", "m33", "m34", "m41", "m42", "m43", "m44", "is2D" } },
    .{ .definer = "DOMPoint", .of = "DOMPointReadOnly", .attributes = &.{ "x", "y", "z", "w" } },
    .{ .definer = "DOMPointReadOnly", .attributes = &.{ "x", "y", "z", "w" } },
    .{ .definer = "DOMRect", .of = "DOMRectReadOnly", .attributes = &.{ "x", "y", "width", "height" } },
    .{ .definer = "DOMRectReadOnly", .attributes = &.{ "x", "y", "width", "height" } },
    .{ .definer = "Event", .attributes = &.{ "bubbles", "cancelable", "composed" } },
    .{ .definer = "IntersectionObserverEntry", .attributes = &.{ "time", "isIntersecting", "isVisible", "intersectionRatio" } },
    .{ .definer = "MediaQueryListEvent", .attributes = &.{"matches"} },
    .{ .definer = "MouseEvent", .attributes = &.{
        "screenX", "screenY", "clientX", "clientY", "ctrlKey", "shiftKey", "altKey",    "metaKey",
        "button",  "buttons", "pageX",   "pageY",   "x",       "y",        "movementX", "movementY",
    } },
    .{ .definer = "PageTransitionEvent", .attributes = &.{"persisted"} },
    .{ .definer = "PointerEvent", .attributes = &.{
        "pointerId", "width", "height",        "pressure",     "tangentialPressure", "tiltX",
        "tiltY",     "twist", "altitudeAngle", "azimuthAngle", "isPrimary",          "persistentDeviceId",
    } },
    .{ .definer = "PopStateEvent", .attributes = &.{"hasUAVisualTransition"} },
    .{ .definer = "ProgressEvent", .attributes = &.{ "lengthComputable", "loaded", "total" } },
    .{ .definer = "TransitionEvent", .attributes = &.{"elapsedTime"} },
    .{ .definer = "UIEvent", .attributes = &.{ "detail", "which" } },
    .{ .definer = "WheelEvent", .attributes = &.{ "deltaX", "deltaY", "deltaZ", "deltaMode" } },
};

/// The entry that has `definer`'s attribute `attribute`, or null.
pub fn find(list: []const Entry, definer: []const u8, attribute: []const u8) ?Entry {
    for (list) |entry| {
        if (!std.mem.eql(u8, entry.definer, definer)) continue;
        for (entry.attributes) |name| if (std.mem.eql(u8, name, attribute)) return entry;
    }
    return null;
}

const field_types = [_][]const u8{ "bool", "u8", "u16", "i16", "i32", "u32", "f32", "f64", "DOMHighResTimeStamp" };

/// Why `attr`, whose getter returns `return_type`, cannot be a field attribute, or null when it can.
pub fn refusal(attr: types.Attribute, return_type: []const u8) ?[]const u8 {
    if (attr.static) return "it is static";
    if (attr.idlType.nullable) return "its type is nullable";
    for (field_types) |name| if (std.mem.eql(u8, name, return_type)) return null;
    return "its type is not a boolean or a number";
}

pub const CheckError = error{FieldAttribute};

/// Every entry of `definer`, checked against its own attributes: each names one that `refusal` allows. An entry of an interface
/// that a generation over part of the IDL has not is no error.
pub fn check(definer: []const u8, own_attributes: []const types.Attribute, list: []const Entry, types_of: anytype) CheckError!void {
    for (list) |entry| {
        if (!std.mem.eql(u8, entry.definer, definer)) continue;
        for (entry.attributes) |name| {
            const attr = for (own_attributes) |attr| {
                if (attr.mixin == null and std.mem.eql(u8, attr.name, name)) break attr;
            } else continue;
            const why = refusal(attr, types_of.returnType(attr)) orelse continue;
            std.debug.print("codegen: field_attributes.zig: {s}.{s} cannot be a field attribute: {s}\n", .{ definer, name, why });
            return error.FieldAttribute;
        }
    }
}

const testing = std.testing;

test "a boolean or a number can be a field attribute, and nothing else" {
    const plain: types.Attribute = .{ .name = "a", .idlType = .{ .type = "double" }, .readonly = true };
    for (field_types) |name| try testing.expectEqual(@as(?[]const u8, null), refusal(plain, name));
    for ([_][]const u8{ "runtime.DOMString", "*runtime.Instance", "runtime.JSValue", "an enumeration" }) |name| try testing.expect(refusal(plain, name) != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "double", .nullable = true } }, "f64") != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "double" }, .static = true }, "f64") != null);
}

test "an entry is its definer's, and one attribute has one entry" {
    try testing.expect(find(&entries, "MouseEvent", "clientX") != null);
    try testing.expect(find(&entries, "WheelEvent", "clientX") == null);
    try testing.expectEqualStrings("DOMRectReadOnly", find(&entries, "DOMRect", "width").?.of.?);
    for (entries, 0..) |entry, i| for (entry.attributes, 0..) |name, k| {
        for (entry.attributes[k + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, name, other));
        for (entries[i + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, entry.definer, other.definer));
    };
}
