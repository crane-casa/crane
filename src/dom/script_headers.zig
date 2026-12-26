//! The headers that script gives: Fetch's "append", "set" and "delete" on a Headers object and its "fill" (src/fetch/webidl/headers.zig has the
//! steps), for Headers and for the members `headers` of RequestInit and ResponseInit, with what the exception says of a pair that a header list
//! does not take (GitHub #1359). They stand here, and not with the steps, because the `fetch` module reaches no runtime and so no exception's
//! text.

const std = @import("std");
const fetch = @import("fetch");
const typedefs = @import("typedefs");
const exception_text = @import("runtime").exception_text;

const steps = fetch.webidl.headers;
const validation = fetch.internal.validation;
const HeaderList = fetch.internal.HeaderList;
const HeaderGuard = fetch.internal.HeaderGuard;

/// Fetch "append" (name, value) to a Headers object: `list` with `guard`.
///
/// Spec: https://fetch.spec.whatwg.org/#concept-headers-append
pub fn append(allocator: std.mem.Allocator, list: *HeaderList, guard: HeaderGuard, name: []const u8, value: []const u8) !void {
    steps.append(allocator, list, guard, name, value) catch |err| return refused(err, name, value);
}

/// Headers.prototype.set's steps.
pub fn set(list: *HeaderList, guard: HeaderGuard, name: []const u8, value: []const u8) !void {
    steps.set(list, guard, name, value) catch |err| return refused(err, name, value);
}

/// Headers.prototype.delete's.
pub fn delete(list: *HeaderList, guard: HeaderGuard, name: []const u8) !void {
    steps.delete(list, guard, name) catch |err| return refused(err, name, "");
}

/// Fetch "fill" a Headers object with a HeadersInit.
///
/// Spec: https://fetch.spec.whatwg.org/#concept-headers-fill
pub fn fill(allocator: std.mem.Allocator, list: *HeaderList, guard: HeaderGuard, object: typedefs.HeadersInit) !void {
    switch (object) {
        // 1. If object is a sequence, then for each header of object:
        .sequence_byte_string_sequence => |pairs| for (pairs) |pair| {
            // 1.1. If header's size is not 2, then throw a TypeError.
            if (pair.len != 2) return exception_text.failWith(error.TypeError, "Each header of the sequence is a name and a value, and one has {d} strings.", .{pair.len});
            // 1.2. Append (header[0], header[1]) to headers.
            try append(allocator, list, guard, pair[0], pair[1]);
        },
        // 2. Otherwise, object is a record, then for each key → value of object, append (key, value) to headers.
        .byte_string_byte_string_record => |entries| for (entries) |entry| try append(allocator, list, guard, entry.key, entry.value),
    }
}

/// "If name is not a header name, then throw a TypeError."
pub inline fn checkName(name: []const u8) error{TypeError}!void {
    if (!validation.isValidHeaderName(name)) return notAHeader(error.TypeError, name, "");
}

/// `err` for a pair of which the name, or else the value, is none of a header.
pub noinline fn notAHeader(comptime err: anytype, name: []const u8, value: []const u8) @TypeOf(err) {
    if (!validation.isValidHeaderName(name)) return exception_text.failWith(err, "{f} is not a valid header name.", .{exception_text.quoted(name)});
    return exception_text.failWith(err, "{f} is not a valid header value.", .{exception_text.quoted(value)});
}

/// Which of the reasons of "validate" it was.
noinline fn refused(err: anytype, name: []const u8, value: []const u8) @TypeOf(err) {
    if (err != error.TypeError) return err;
    if (validation.isValidHeaderName(name) and validation.isValidHeaderValue(steps.normalizeValue(value)))
        return exception_text.fail(error.TypeError, "These headers cannot be changed.");
    return notAHeader(error.TypeError, name, value);
}
