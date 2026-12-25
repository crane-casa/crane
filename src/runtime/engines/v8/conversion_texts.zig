//! What an exception says of a value that an IDL type does not take (GitHub
//! #1359): which argument, attribute or member it was, and what is wanted
//! there. A conversion answers `error.TypeError`, and whoever knows the
//! value's place records the text beside it (runtime.exception_text), unless a
//! step further in has said more: the name that an enumeration does not have,
//! the member that a dictionary lacks.
//!
//! Everything here runs on the way to an exception, and the words are made at
//! comptime: a conversion that succeeds has none of it but the branch it had.

const std = @import("std");
const runtime = @import("runtime");
const exception_text = runtime.exception_text;
const conv = @import("conversions.zig");
const interface = @import("interface.zig");

/// The end of the sentence that begins with the value's place: what a value
/// that `T` does not take is not. `Interface`: the interface that `T`'s
/// platform objects implement, or a sequence's elements.
pub fn wanted(comptime T: type, comptime Interface: ?type) []const u8 {
    comptime {
        const V = Payload(T);
        if (Interface) |I| if (nameOf(I)) |name| return if (conv.isSequenceShape(V)) "is no sequence of '" ++ name ++ "'." else "is not of type '" ++ name ++ "'.";
        if (V == runtime.BorrowedCallbackFunction) return "is not a function.";
        if (V == runtime.BorrowedCallbackInterface) return "is not an object.";
        // A ToString or ToNumber that throws is the engine's own exception, but for the value that it is not asked for.
        if (takesString(V)) return "is a Symbol, which cannot be converted to a string.";
        if (conv.isSequenceShape(V)) return "cannot be converted to a sequence.";
        if (interface.isDictionaryType(V)) return "is not of type '" ++ lastName(V) ++ "'.";
        return switch (@typeInfo(V)) {
            .int, .float => "cannot be converted to a number.",
            .@"enum" => "is not a value of " ++ lastName(V) ++ ".",
            else => "is not of a type that can be used here.",
        };
    }
}

/// `wanted` for an argument with codegen's further checks (`interface.ArgMode`).
pub fn wantedBy(comptime T: type, comptime mode: anytype) []const u8 {
    comptime {
        const V = Payload(T);
        if (mode.object) return "is not an object.";
        if (mode.byte_string and V == []const u8) return "has a character above U+00FF in it.";
        if (mode.restricted and @typeInfo(V) == .float) return "is not a finite number.";
        if (mode.integer == .enforce_range and @typeInfo(V) == .int) return "is not in the range of its type.";
        return wanted(T, mode.interface);
    }
}

/// Argument `index` of the call failed to convert with `err`.
pub noinline fn ofArgument(err: anyerror, index: c_int, what: []const u8) void {
    if (err != error.TypeError or exception_text.has(err)) return;
    exception_text.say(error.TypeError, "parameter {d} {s}", .{ index + 1, what });
}

/// The value that an attribute is set to failed to convert with `err`.
pub noinline fn ofValue(err: anyerror, what: []const u8) void {
    if (err != error.TypeError or exception_text.has(err)) return;
    exception_text.say(error.TypeError, "The value {s}", .{what});
}

/// Member `member` of a dictionary failed to convert with `err`.
pub noinline fn ofMember(err: anyerror, dictionary: []const u8, member: []const u8, what: []const u8) void {
    if (err != error.TypeError or exception_text.has(err)) return;
    exception_text.say(error.TypeError, "The member '{s}' of {s} {s}", .{ member, dictionary, what });
}

/// A call with `given` arguments, of the `required` that it needs.
pub noinline fn tooFew(required: usize, given: c_int) error{NotEnoughArguments} {
    return exception_text.failWith(error.NotEnoughArguments, "{d} argument{s} required, but only {d} present.", .{ required, if (required == 1) "" else "s", given });
}

/// What the interface object of a constructor says when it is called as a function (Web IDL 3.7.1: "If NewTarget is undefined, then throw a
/// TypeError").
pub fn withoutNew(comptime interface_name: []const u8) []const u8 {
    return "Failed to construct '" ++ interface_name ++ "': It must be called with 'new'.";
}

/// `text` is none of `E`'s values.
pub noinline fn notOf(enumeration: []const u8, text: []const u8) conv.ConversionError {
    return exception_text.failWith(error.TypeError, "{f} is not a value of {s}.", .{ exception_text.quoted(text), enumeration });
}

/// A string type, or a union with one: every value that no other arm takes is converted to a string.
fn takesString(comptime V: type) bool {
    if (V == runtime.DOMString or V == []const u8) return true;
    if (@typeInfo(V) != .@"union") return false;
    for (@typeInfo(V).@"union".field_types) |Arm| if (takesString(Payload(Arm))) return true;
    return false;
}

/// The name that an IDL type's generated Zig type has in the IDL.
pub fn lastName(comptime T: type) []const u8 {
    comptime {
        const whole = @typeName(T);
        return whole[if (std.mem.lastIndexOfScalar(u8, whole, '.')) |dot| dot + 1 else 0..];
    }
}

fn nameOf(comptime I: type) ?[]const u8 {
    // hasdecl: every generated interface declares `pub const Meta` with its name; `conversions.ElementOf`, which stands for a sequence's checks where an
    // interface would, declares none.
    return if (@hasDecl(I, "Meta")) I.Meta.name else null;
}

/// `T` without its nullable and optional-argument wrappers.
fn Payload(comptime T: type) type {
    if (interface.isOptionalWrapper(T)) return Payload(@FieldType(T, "value"));
    return switch (@typeInfo(T)) {
        .optional => |optional| Payload(optional.child),
        else => T,
    };
}
