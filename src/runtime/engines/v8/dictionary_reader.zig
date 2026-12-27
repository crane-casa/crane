//! The members of one ECMAScript object being converted to a WebIDL
//! dictionary (3.2.18), read from it in as few calls into the adapter as the
//! conversion's order allows (node650, GitHub #650).
//!
//! 3.2.18 step 4 reads and converts one member before it reads the next, and
//! a getter, a Proxy or a `valueOf` sees that order. But most conversions
//! cannot be seen: an undefined member is not present, ToBoolean runs no
//! script, ToNumber's result is converted by arithmetic, a callback function
//! is one that is callable, and an `any` is what it is. Those members are
//! read one after another by one call (`v8_Dictionary_Read`), which stops at
//! the first member whose conversion can run script or fail - a value to
//! convert here, an [EnforceRange] or restricted number - and is asked again
//! for the members after it once that one has converted. An options object
//! that names two of seven booleans takes one call, where each member took a
//! call, a scope, two handles and a look-up of its key; an underlying source
//! of three functions takes one too (lane str652).
//!
//! What a member costs that the object has not: nothing much. The adapter asks
//! a plain object for the names it has, keeps the answer for the objects made
//! like it, and reads from them what script gave and no more (v8_wrapper.cpp
//! "WHAT AN OPTIONS OBJECT GIVES", GitHub #843). Nothing here knows: the
//! members come in the same order with the same states.
//!
//! Blink reads a dictionary the same way in its generated FillMembers
//! (bindings/core/v8/generated_dictionary_helper.h, GetDictionaryMemberFromV8Object):
//! Locals in one scope, the keys an array of v8::Eternal<v8::Name> found once
//! by the static name array's address (V8PerIsolateData::
//! FindOrCreateEternalNameCache). Gecko's generated <Dict>::Init reads each
//! with JS_GetPropertyById from pinned ids (<Dict>Atoms), and WebKit's
//! convertDictionary<T> each with JSObject::get from an atomized name.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const v8 = @import("ffi.zig");
const CallFrame = @import("call_frame.zig").CallFrame;

pub const DictionaryReader = struct {
    isolate: *v8.Isolate,
    dictionary: *const v8.Dictionary,
    /// `dictionary.count` of them, the caller's; those before `end` are read.
    reads: [*]v8.MemberRead,
    end: usize = 0,
    /// Those before this one have been handed over (`member`).
    handed: usize = 0,
    source: Source,

    /// Where the object is.
    pub const Source = union(enum) {
        value: struct { value: *v8.Value, context: *v8.Context },
        /// Argument `index` of a binding call: read in the call, with no
        /// handle of its own.
        argument: struct { info: *const v8.FunctionCallbackInfo, index: c_int, frame: *CallFrame },
    };

    /// What the value is.
    pub const Given = enum { undefined, null, object };

    /// 3.2.18 step 1, "If jsDict is not undefined, null or an Object, then
    /// throw a TypeError", and the object's first members. Undefined and null
    /// are a dictionary whose every member is undefined (step 4.1.4.2): there
    /// is no object to read.
    pub fn open(self: *DictionaryReader) error{TypeError}!Given {
        const count: usize = @intCast(self.dictionary.count);
        const end = self.readFrom(0);
        if (end >= 0) {
            self.end = @intCast(end);
            return .object;
        }
        if (end == v8.dictionary_is_refused) return error.TypeError;
        for (self.reads[0..count]) |*read| read.state = .undefined;
        self.end = count;
        return if (end == v8.dictionary_is_null) .null else .undefined;
    }

    /// Member `index`, read now if it was not: the members are asked for in
    /// order, each when those before it have converted. Its handle, if it has
    /// one, is the caller's.
    pub fn member(self: *DictionaryReader, index: usize) callconv(hot) v8.MemberRead {
        if (index == self.end) {
            const end = self.readFrom(index);
            // The value was an object when it was opened.
            invariant.assert(end > @as(c_int, @intCast(index)), @src());
            self.end = @intCast(end);
        }
        self.handed = index + 1;
        return self.reads[index];
    }

    /// The conversion ended early: the handles of the members read and not
    /// handed over go. A member read on past is certain to convert, but the
    /// memory for a copy of its text can run out.
    pub fn release(self: *DictionaryReader) void {
        for (self.reads[self.handed..self.end], self.dictionary.members[self.handed..self.end]) |read, asked| {
            const has_handle = switch (read.state) {
                .value, .string => true,
                .null => asked.kind == .value or asked.kind == .callback,
                else => false,
            };
            if (has_handle) v8.v8_Value_Dispose(read.value.handle);
        }
    }

    /// The context the members' values convert in: the caller's, or the
    /// binding call's current one, made when a member first asks; null when
    /// V8 has none.
    pub fn context(self: *DictionaryReader) ?*v8.Context {
        return switch (self.source) {
            .value => |at| at.context,
            .argument => |at| at.frame.currentContext(),
        };
    }

    fn readFrom(self: *DictionaryReader, first: usize) c_int {
        return switch (self.source) {
            .value => |at| v8.v8_Dictionary_Read(self.isolate, at.value, at.context, self.dictionary, @intCast(first), self.reads),
            .argument => |at| v8.v8_FunctionCallbackInfo_ReadDictionary(at.info, at.index, self.dictionary, @intCast(first), self.reads),
        };
    }
};
