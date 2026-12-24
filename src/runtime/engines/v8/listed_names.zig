//! The supported property names a collection's indexed enumerator listed behind its indices (lane bind621, GitHub #741).
//!
//! WebIDL 3.9.6 [[OwnPropertyKeys]]: the supported property indices, then the visible supported property names, then the
//! object's own properties. V8's collector (15.7.112.43 src/objects/keys.cc, KeyAccumulator::CollectOwnKeys) asks the
//! INDEXED interceptor's enumerator, then lists the own strings and symbols (CollectOwnPropertyNames), and asks the
//! NAMED interceptor's enumerator last: the names came after script's own properties. So the indexed enumerator answers
//! the names too, behind the indices: AddKeys takes a String there as it takes a Number, and the named enumerator's
//! names, listed a second time, change nothing (the keys are an ordered set). Except for a name that is an array index
//! (`<p 7=x>`): AddKeys makes it a Number there, and a String of the named enumerator's would be a second key, so that
//! one leaves such a name out (GitHub #966).
//!
//! A collection asked for its enumerable keys only (Object.keys, for-in, JSON.stringify) goes another way:
//! KeyAccumulator::FilterForEnumerableProperties goes over the answered array from its first element, CHECKs that each
//! is a Number - a String there ends the process - and asks the query interceptor for its attributes. It reads the array
//! as it goes, and the first element is index 0 (names are listed behind an index only: `list` says no to none). So the
//! query for index 0 takes the names out of the array before the collector comes to them, writing index 0 over each
//! (the same key again), and the named enumerator answers them, where the collector filters them as names.
//!
//! Nothing of script's runs between the enumerator and that query, or between it and the named enumerator, which ends
//! this either way. An exception that ends the collection between them leaves the array to the next one.
//!
//! What V8 does with the array is not in its API's words: tests/v8/bind621_collection_keys_test.zig holds every reader
//! of keys to it, and is the first file to run at a V8 update.
//!
//! The browsers: Blink answers V8's own order, names last (its named enumerator; OwnPropertyKeys.html fails two
//! subtests there). WebKit's generated getOwnPropertyNames and Gecko's DOMProxyHandler::ownPropertyKeys list the names
//! before the own properties, as here.

const std = @import("std");
const v8 = @import("ffi.zig");

pub const ListedNames = struct {
    /// The enumerator's answer, OWNED (v8_Array_Dispose), while a query may come for it.
    answer: ?*v8.Array = null,
    /// How many indices it starts with, and how many elements it has.
    indices: u32 = 0,
    length: u32 = 0,

    /// `answer`, TAKEN: `indices` indices, and then names. An answer with no index before its names ends the process here
    /// in every build mode, where V8 would end it at a name.
    pub fn list(self: *ListedNames, answer: *v8.Array, indices: u32, length: u32) void {
        if (indices == 0) @panic("a collection's names are listed behind an index only (listed_names.zig)");
        self.end();
        self.* = .{ .answer = answer, .indices = indices, .length = length };
    }

    /// The query interceptor is asked about index 0: the collector is about to filter the answer (or script asks, with
    /// nothing listed).
    pub inline fn beforeQuery(self: *ListedNames, isolate: *v8.Isolate) void {
        if (self.answer != null) self.takeOut(isolate);
    }

    noinline fn takeOut(self: *ListedNames, isolate: *v8.Isolate) void {
        defer self.end();
        const context = v8.v8_Isolate_GetCurrentContext(isolate) orelse @panic("a key collection with no context (listed_names.zig)");
        defer v8.v8_Context_Dispose(context);
        const zero = v8.v8_Integer_New(isolate, 0);
        defer v8.v8_Value_Dispose(@ptrCast(zero));
        for (self.indices..self.length) |i| {
            if (!v8.v8_Array_Set(self.answer.?, context, @intCast(i), @ptrCast(zero))) @panic("a listed name could not be taken out (listed_names.zig)");
        }
    }

    /// The names are listed, or will not be: the answer is the collector's alone.
    pub inline fn end(self: *ListedNames) void {
        const answer = self.answer orelse return;
        self.* = .{};
        v8.v8_Array_Dispose(answer);
    }
};
