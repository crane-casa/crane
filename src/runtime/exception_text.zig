//! The text of the exception a failing binding call throws (lane react1; the
//! integrator's approval, 2026-11-22: a per-thread call-stack extent).
//!
//! WebIDL leaves an exception's message to the implementation; every browser
//! gives one. An impl that fails returns a Zig error, and the engine adapter
//! turns it into the exception (WebIDL "throw": a DOMException whose name is
//! the error's, a TypeError or a RangeError). The text travels beside the
//! error: whoever makes the error records it (`fail`, or `failWith` for one
//! with values in it), and the adapter's conversion of that error takes it
//! (`take`) when the error's name is the recorded one, then builds the message
//! from the member the binding ran (`message`). An error with no text of its
//! own has the sentence that Web IDL gives its name (`sentenceOf`), so that a
//! message always says which member failed and more than the exception's name
//! (GitHub #1359).
//!
//! A text is the failing call's alone: every binding entry clears what an
//! earlier call left (`beginBindingCall`), so a text an impl recorded and a
//! Zig caller then caught and carried on from never names a later call's
//! error of the same name; and a conversion clears the record, taken or not.
//!
//! A call that succeeds costs only the entry's question. A text with a value is
//! written into the record, which is a thread's: no memory is asked for on the
//! way to an exception, and a value is cut to what a person reads.

const std = @import("std");
const hot = @import("invariant").hot;

const Pending = struct {
    /// The name of the error the text belongs to (@errorName).
    name: []const u8,
    /// Static, or in `room`.
    text: []const u8,
    room: [room_len]u8 = undefined,
};

/// The longest text with values in it (tools/thread_local_size_budget.txt has
/// what a thread may cost).
const room_len = 232;

// per-thread: a call-stack extent - the text the failing binding call on this thread's stack recorded with its error, set by the impl as it returns the error (fail), read and cleared by the engine adapter's conversion of that error on the same stack, and cleared at every binding entry on this thread.
threadlocal var pending: ?Pending = null;

/// Record `text` for `err`, the error this impl is returning, and return it:
/// `return exception_text.fail(error.NotFoundError, "...")`.
pub fn fail(comptime err: anytype, comptime text: []const u8) callconv(hot) @TypeOf(err) {
    record(@errorName(err), text);
    return err;
}

noinline fn record(name: []const u8, text: []const u8) void {
    pending = .{ .name = name, .text = text };
}

/// `fail` with values in the text: `failWith(error.SyntaxError, "{f} is not a
/// valid selector.", .{quoted(selector)})`. A value that a page gave goes in
/// by `quoted` or `short`, for it may be of any length; a text that has no
/// room all the same is left out, and the error says its name's sentence.
pub inline fn failWith(comptime err: anytype, comptime format: []const u8, args: anytype) @TypeOf(err) {
    say(err, format, args);
    return err;
}

/// The text alone, for whoever has the error in hand.
pub noinline fn say(comptime err: anytype, comptime format: []const u8, args: anytype) void {
    pending = .{ .name = @errorName(err), .text = "" };
    const made = &pending.?;
    made.text = std.fmt.bufPrint(&made.room, format, args) catch {
        pending = null;
        return;
    };
}

/// `err` for a text that is no URL, which many members throw, each under a name of its own.
pub fn invalidURL(comptime err: anytype, url: []const u8) @TypeOf(err) {
    return failWith(err, "Invalid URL: {f}.", .{quoted(url)});
}

/// A page's value in a text, in quotes: cut to `short_len` bytes, between two
/// characters, with "..." for the rest.
pub fn quoted(value: []const u8) Value {
    return .{ .value = value, .quotes = true };
}

/// `quoted` with no quotes.
pub fn short(value: []const u8) Value {
    return .{ .value = value, .quotes = false };
}

pub const Value = struct {
    value: []const u8,
    quotes: bool,

    const short_len = 80;

    pub fn format(self: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        var end = @min(self.value.len, short_len);
        // Not within a character of UTF-8.
        if (end < self.value.len) while (end > 0 and self.value[end] & 0xC0 == 0x80) {
            end -= 1;
        };
        if (self.quotes) try writer.writeByte('\'');
        try writer.writeAll(self.value[0..end]);
        if (end < self.value.len) try writer.writeAll("...");
        if (self.quotes) try writer.writeByte('\'');
    }
};

/// Whether the failing call has a text for `err` already: a step further out
/// that knows less leaves it.
pub fn has(err: anyerror) bool {
    const p = pending orelse return false;
    return std.mem.eql(u8, p.name, @errorName(err));
}

/// A binding call begins: a text an earlier call left is not this call's.
///
/// There is nearly never one, and to ask costs a load. A null that is written
/// over the record is written over all of its room, where the mode that ships
/// fills what is undefined: 56 instructions of each call into the platform.
pub inline fn beginBindingCall() void {
    if (pending != null) pending = null;
}

/// The text recorded for the error named `error_name`, or null; either way
/// the record is gone. Valid until the thread's next text.
pub fn take(error_name: []const u8) ?[]const u8 {
    const held = if (pending) |*p| p else return null;
    const mine = std.mem.eql(u8, held.name, error_name);
    // The text stays where it is until it is copied into the message.
    held.name = "";
    return if (mine) held.text else null;
}

/// What an error with no text of its own says: the sentence that Web IDL has
/// for the name (2.8.1's table of names, its "Description"), which Safari's
/// messages are; and for the two exceptions of JavaScript that a call throws,
/// what such a call has in common.
pub fn sentenceOf(error_name: []const u8) []const u8 {
    return sentences.get(error_name) orelse error_name;
}

const sentences = std.StaticStringMap([]const u8).initComptime(.{
    .{ "TypeError", "A value that was given is not of a type that can be used here." },
    .{ "RangeError", "A value that was given is not in the range that can be used here." },
    .{ "IndexSizeError", "The index is not in the allowed range." },
    .{ "HierarchyRequestError", "The operation would yield an incorrect node tree." },
    .{ "WrongDocumentError", "The object is in the wrong document." },
    .{ "InvalidCharacterError", "The string contains invalid characters." },
    .{ "NoModificationAllowedError", "The object can not be modified." },
    .{ "NotFoundError", "The object can not be found here." },
    .{ "NotSupportedError", "The operation is not supported." },
    .{ "InUseAttributeError", "The attribute is in use by another element." },
    .{ "InvalidStateError", "The object is in an invalid state." },
    .{ "SyntaxError", "The string did not match the expected pattern." },
    .{ "InvalidModificationError", "The object can not be modified in this way." },
    .{ "NamespaceError", "The operation is not allowed by Namespaces in XML." },
    .{ "InvalidAccessError", "The object does not support the operation or argument." },
    .{ "TypeMismatchError", "The type of the object does not match the expected type." },
    .{ "SecurityError", "The operation is insecure." },
    .{ "NetworkError", "A network error occurred." },
    .{ "AbortError", "The operation was aborted." },
    .{ "URLMismatchError", "The given URL does not match another URL." },
    .{ "QuotaExceededError", "The quota has been exceeded." },
    .{ "TimeoutError", "The operation timed out." },
    .{ "InvalidNodeTypeError", "The supplied node is incorrect or has an incorrect ancestor for this operation." },
    .{ "DataCloneError", "The object can not be cloned." },
    .{ "EncodingError", "The encoding operation (either encoded or decoding) failed." },
    .{ "NotReadableError", "The I/O read operation failed." },
    .{ "UnknownError", "The operation failed for an unknown transient reason (e.g. out of memory)." },
    .{ "ConstraintError", "A mutation operation in a transaction failed because a constraint was not satisfied." },
    .{ "DataError", "Provided data is inadequate." },
    .{ "TransactionInactiveError", "A request was placed against a transaction which is currently not active, or which is finished." },
    .{ "ReadOnlyError", "The mutating operation was attempted in a \"readonly\" transaction." },
    .{ "VersionError", "An attempt was made to open a database using a lower version than the existing version." },
    .{ "OperationError", "The operation failed for an operation-specific reason." },
    .{ "NotAllowedError", "The request is not allowed by the user agent or the platform in the current context, possibly because the user denied permission." },
});

/// What the failing member is, for the message's prefix.
pub const Member = struct {
    kind: Kind,
    interface_name: []const u8,
    /// The operation's or attribute's name; unused for a constructor.
    member_name: []const u8,

    pub const Kind = enum { operation, getter, setter, constructor };
};

/// The exception's message: Chrome's shape - "Failed to execute 'op' on
/// 'Interface': <text>", "Failed to read the 'attr' property from
/// 'Interface': <text>", "Failed to set the 'attr' property on 'Interface':
/// <text>", "Failed to construct 'Interface': <text>" - in `buf`; the text
/// alone when `buf` cannot hold it. The three browsers have no majority on
/// the prefix (Firefox writes "Interface.op: <text>", Safari the text alone)
/// and WebIDL leaves the message to the implementation, so it is Chrome's,
/// whose engine Crane's is and which programs match on (the integrator,
/// 2026-11-22; [ruling parse2-109]). The words of the texts are Crane's own.
pub fn message(buf: []u8, member: Member, text: []const u8) []const u8 {
    const written = switch (member.kind) {
        .operation => std.fmt.bufPrint(buf, "Failed to execute '{s}' on '{s}': {s}", .{ member.member_name, member.interface_name, text }),
        .getter => std.fmt.bufPrint(buf, "Failed to read the '{s}' property from '{s}': {s}", .{ member.member_name, member.interface_name, text }),
        .setter => std.fmt.bufPrint(buf, "Failed to set the '{s}' property on '{s}': {s}", .{ member.member_name, member.interface_name, text }),
        .constructor => std.fmt.bufPrint(buf, "Failed to construct '{s}': {s}", .{ member.interface_name, text }),
    };
    return written catch text;
}
