//! Header List - WHATWG Fetch Standard
//!
//! A header list is a list of zero or more headers. It is essentially a
//! specialized multimap: an ordered list of key-value pairs with potentially
//! duplicate keys.
//!
//! Spec: https://fetch.spec.whatwg.org/#concept-header-list

const std = @import("std");
const invariant = @import("invariant");
const sorting = @import("sorting");
const Allocator = std.mem.Allocator;
const parsing = @import("parsing.zig");

/// A header is a tuple that consists of a name and value.
/// Spec: https://fetch.spec.whatwg.org/#concept-header
pub const Header = struct {
    /// Header name, in the case it was given: a header list compares names
    /// byte-case-insensitively and keeps their case (Fetch "append" reuses
    /// the case of a name already in the list); only "sort and combine"
    /// lowercases them.
    name: []const u8,
    /// Header value
    value: []const u8,

    /// Create a header with owned copies of name and value, in one block:
    /// the name, and right behind it the value. Nobody frees one of them.
    pub fn init(allocator: Allocator, name: []const u8, value: []const u8) !Header {
        const bytes = try allocator.alloc(u8, name.len + value.len);
        @memcpy(bytes[0..name.len], name);
        @memcpy(bytes[name.len..], value);
        return .{ .name = bytes[0..name.len], .value = bytes[name.len..] };
    }

    /// Free the header's owned memory
    pub fn deinit(self: *Header, allocator: Allocator) void {
        invariant.assert(self.value.ptr == self.name.ptr + self.name.len, @src());
        allocator.free(self.name.ptr[0 .. self.name.len + self.value.len]);
    }

    /// Another value for the same name. As it was where there is no memory.
    fn setValue(self: *Header, allocator: Allocator, value: []const u8) !void {
        const changed = try Header.init(allocator, self.name, value);
        self.deinit(allocator);
        self.* = changed;
    }

    /// Clone this header
    pub fn clone(self: Header, allocator: Allocator) !Header {
        return Header.init(allocator, self.name, self.value);
    }
};

/// A header list is a list of zero or more headers.
/// Spec: https://fetch.spec.whatwg.org/#concept-header-list
pub const HeaderList = struct {
    allocator: Allocator,
    entries: std.ArrayListUnmanaged(Header),
    /// Moves with every change of the list, each of which goes through a
    /// function of this file: what was made of it is still so while the number
    /// is the same (a Headers object's sorted list, one for a whole
    /// iteration).
    changes: u32 = 0,

    /// HTTP tab or space bytes (0x09 or 0x20)
    const HTTP_TAB_OR_SPACE = [_]u8{ 0x09, 0x20 };

    /// Create a new empty header list
    pub fn init(allocator: Allocator) HeaderList {
        return .{
            .allocator = allocator,
            .entries = .empty,
        };
    }

    /// Free all memory associated with this header list
    pub fn deinit(self: *HeaderList) void {
        for (self.entries.items) |*header| {
            header.deinit(self.allocator);
        }
        self.entries.deinit(self.allocator);
    }

    /// Check if list contains a header name (byte-case-insensitive match).
    ///
    /// Spec: "A header list `list` contains a header name `name` if `list`
    /// contains a header whose name is a byte-case-insensitive match for `name`."
    pub fn contains(self: *const HeaderList, name: []const u8) bool {
        for (self.entries.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) {
                return true;
            }
        }
        return false;
    }

    /// Get combined value of all headers with name, separated by `, `.
    ///
    /// Spec: "Return the values of all headers in `list` whose name is a
    /// byte-case-insensitive match for `name`, separated from each other
    /// by 0x2C 0x20, in order."
    ///
    /// Returns null if no header with name exists.
    /// Caller owns returned memory.
    pub fn get(self: *const HeaderList, allocator: Allocator, name: []const u8) !?[]const u8 {
        var values: std.ArrayListUnmanaged([]const u8) = .empty;
        defer values.deinit(allocator);

        for (self.entries.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) {
                try values.append(allocator, header.value);
            }
        }

        if (values.items.len == 0) {
            return null;
        }

        // Join with ", " (0x2C 0x20)
        return try std.mem.join(allocator, ", ", values.items);
    }

    /// Get the first value for a header name (non-allocating).
    ///
    /// Returns the value of the first header whose name matches (case-insensitive).
    /// Returns null if no header with that name exists.
    /// Does NOT allocate - returns a reference to the stored value.
    pub fn getFirstValue(self: *const HeaderList, name: []const u8) ?[]const u8 {
        for (self.entries.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) {
                return header.value;
            }
        }
        return null;
    }

    /// Get all values for Set-Cookie headers (never combined).
    ///
    /// Set-Cookie headers are special and must not be combined per spec.
    /// Returns a list of all Set-Cookie values.
    /// Caller owns returned memory.
    pub fn getSetCookie(self: *const HeaderList, allocator: Allocator) ![]const []const u8 {
        var values: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer {
            for (values.items) |v| allocator.free(v);
            values.deinit(allocator);
        }

        for (self.entries.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "set-cookie")) {
                try values.append(allocator, try allocator.dupe(u8, header.value));
            }
        }

        return try values.toOwnedSlice(allocator);
    }

    /// Get, decode (isomorphic), and split a header value on commas.
    ///
    /// Spec: https://fetch.spec.whatwg.org/#concept-header-list-get-decode-split
    ///
    /// Returns null if header doesn't exist.
    /// Caller owns returned memory.
    pub fn getDecodeSplit(self: *const HeaderList, allocator: Allocator, name: []const u8) !?[]const []const u8 {
        const value = try self.get(allocator, name) orelse return null;
        defer allocator.free(value);

        return try getDecodeSplitValue(allocator, value);
    }

    /// Get, decode, and split a header value.
    ///
    /// Spec: https://fetch.spec.whatwg.org/#concept-header-list-get-decode-split
    /// This implements the algorithm at step 3 onwards.
    pub fn getDecodeSplitValue(allocator: Allocator, value: []const u8) ![]const []const u8 {
        // Step 1: Let `input` be the result of isomorphic decoding `value`.
        // (In Zig, bytes are already the "decoded" representation)
        const input = value;

        var values: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer {
            for (values.items) |v| allocator.free(v);
            values.deinit(allocator);
        }

        // Step 2: Let `position` be a position variable for `input`
        var position: usize = 0;

        // Step 4: Let `temporaryValue` be the empty string
        var temporary_value: std.ArrayListUnmanaged(u8) = .empty;
        defer temporary_value.deinit(allocator);

        // Step 5: While true
        while (true) {
            // Step 5.1: Collect sequence of code points that are not " or ,
            while (position < input.len and input[position] != '"' and input[position] != ',') {
                try temporary_value.append(allocator, input[position]);
                position += 1;
            }

            // Step 5.2: If position is not past end and code point is "
            if (position < input.len and input[position] == '"') {
                // Step 5.2.1 uses extract-value=false: retain quotes and escapes.
                const quoted = try parsing.collectHttpQuotedString(allocator, input, &position, false);
                defer allocator.free(quoted);
                try temporary_value.appendSlice(allocator, quoted);

                // If position is not past end, continue
                if (position < input.len) {
                    continue;
                }
            }

            // Step 5.3: Remove HTTP tab or space from start and end
            const trimmed = trimHttpWhitespace(temporary_value.items);

            // Step 5.4: Append temporaryValue to values
            {
                const copy = try allocator.dupe(u8, trimmed);
                errdefer allocator.free(copy);
                try values.append(allocator, copy);
            }

            // Step 5.5: Set temporaryValue to empty string
            temporary_value.clearRetainingCapacity();

            // Step 5.6: If position is past end, return values
            if (position >= input.len) {
                return try values.toOwnedSlice(allocator);
            }

            // Step 5.7: Assert code point is ,
            std.debug.assert(input[position] == ',');

            // Step 5.8: Advance position by 1
            position += 1;
        }
    }

    /// Append a header to the list.
    ///
    /// Spec: "If `list` contains `name`, then set `name` to the first such
    /// header's name. This reuses the casing of the name of the header
    /// already in `list`, if any."
    pub fn append(self: *HeaderList, name: []const u8, value: []const u8) !void {
        // Step 1: If list contains name, reuse existing casing
        var actual_name = name;
        for (self.entries.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) {
                actual_name = header.name;
                break;
            }
        }

        // Step 2: Append (name, value) to list
        const header = try Header.init(self.allocator, actual_name, value);
        errdefer {
            var h = header;
            h.deinit(self.allocator);
        }
        try self.entries.append(self.allocator, header);
        self.changes +%= 1;
    }

    /// Take out the header at `index`, which is the caller's then (freed with
    /// the list's allocator).
    pub fn takeAt(self: *HeaderList, index: usize) Header {
        self.changes +%= 1;
        return self.entries.orderedRemove(index);
    }

    /// Take out the header at `index`.
    pub fn removeAt(self: *HeaderList, index: usize) void {
        var removed = self.takeAt(index);
        removed.deinit(self.allocator);
    }

    /// Take out every header.
    pub fn clear(self: *HeaderList) void {
        for (self.entries.items) |*header| header.deinit(self.allocator);
        self.entries.clearAndFree(self.allocator);
        self.changes +%= 1;
    }

    /// Delete all headers with the given name.
    ///
    /// Spec: "Remove all headers whose name is a byte-case-insensitive match
    /// for `name` from `list`."
    pub fn delete(self: *HeaderList, name: []const u8) void {
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (std.ascii.eqlIgnoreCase(self.entries.items[i].name, name)) {
                self.removeAt(i);
            } else {
                i += 1;
            }
        }
    }

    /// Set a header, replacing any existing headers with the same name.
    ///
    /// Spec: "If `list` contains `name`, then set the value of the first
    /// such header to `value` and remove the others. Otherwise, append
    /// (`name`, `value`) to `list`."
    pub fn set(self: *HeaderList, name: []const u8, value: []const u8) !void {
        var found_first = false;
        var i: usize = 0;

        while (i < self.entries.items.len) {
            if (std.ascii.eqlIgnoreCase(self.entries.items[i].name, name)) {
                if (!found_first) {
                    try self.entries.items[i].setValue(self.allocator, value);
                    self.changes +%= 1;
                    found_first = true;
                    i += 1;
                } else {
                    // Remove subsequent matching headers
                    self.removeAt(i);
                }
            } else {
                i += 1;
            }
        }

        // If not found, append
        if (!found_first) {
            try self.append(name, value);
        }
    }

    /// Combine a header value with existing value using `, `.
    ///
    /// Spec: "If `list` contains `name`, then set the value of the first such
    /// header to its value, followed by 0x2C 0x20, followed by `value`.
    /// Otherwise, append (`name`, `value`) to `list`."
    pub fn combine(self: *HeaderList, name: []const u8, value: []const u8) !void {
        for (self.entries.items) |*header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) {
                // Combine: existing value + ", " + new value
                const combined = try std.mem.concat(self.allocator, u8, &.{ header.value, ", ", value });
                defer self.allocator.free(combined);
                try header.setValue(self.allocator, combined);
                self.changes +%= 1;
                return;
            }
        }

        // Not found, append
        try self.append(name, value);
    }

    /// Sort and combine the header list.
    ///
    /// Spec: https://fetch.spec.whatwg.org/#concept-header-list-sort-and-combine
    ///
    /// Special handling for Set-Cookie: values are NOT combined.
    /// Returns a new header list. Caller owns returned memory.
    pub fn sortAndCombine(self: *const HeaderList, allocator: Allocator) !HeaderList {
        // 1. Let headers be an empty list of headers with the key being the name and value the value.
        var headers = HeaderList.init(allocator);
        errdefer headers.deinit();
        // 2. Let names be the result of convert header names to a sorted-lowercase set with all the names of the headers in list. (The
        //    headers themselves, by the lowercased bytes of their names; those of one name side by side, in the order of the list.)
        const all = self.entries.items;
        var few: [32]*const Header = undefined;
        const by_name = if (all.len <= few.len) few[0..all.len] else try allocator.alloc(*const Header, all.len);
        defer if (all.len > few.len) allocator.free(by_name);
        for (by_name, all) |*place, *header| place.* = header;
        sorting.stable(*const Header, by_name, {}, struct {
            fn isBefore(_: void, a: *const Header, b: *const Header) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.isBefore);
        // 3. For each name of names:
        try headers.entries.ensureTotalCapacityPrecise(allocator, all.len);
        var at: usize = 0;
        while (at < by_name.len) {
            var end = at + 1;
            // 3.1. If name is `set-cookie`, then each value of it is a header of its own.
            if (!std.ascii.eqlIgnoreCase(by_name[at].name, "set-cookie")) {
                // 3.2. Otherwise, let value be the result of getting name from list.
                while (end < by_name.len and std.ascii.eqlIgnoreCase(by_name[end].name, by_name[at].name)) end += 1;
            }
            // Append (name, value) to headers.
            headers.entries.appendAssumeCapacity(try joined(allocator, by_name[at..end]));
            at = end;
        }
        // 4. Return headers.
        return headers;
    }

    /// One header of `same`, headers of one name: the name lowercased, and their values, `, ` before each but the first.
    fn joined(allocator: Allocator, same: []const *const Header) Allocator.Error!Header {
        const name_len = same[0].name.len;
        var size = name_len + 2 * (same.len - 1);
        for (same) |header| size += header.value.len;
        const bytes = try allocator.alloc(u8, size);
        _ = std.ascii.lowerString(bytes[0..name_len], same[0].name);
        var at = name_len;
        for (same, 0..) |header, i| {
            if (i != 0) {
                bytes[at..][0..2].* = ", ".*;
                at += 2;
            }
            @memcpy(bytes[at..][0..header.value.len], header.value);
            at += header.value.len;
        }
        return .{ .name = bytes[0..name_len], .value = bytes[name_len..] };
    }

    /// Create a deep copy of this header list.
    pub fn clone(self: *const HeaderList, allocator: Allocator) !HeaderList {
        var new_list = HeaderList.init(allocator);
        errdefer new_list.deinit();

        for (self.entries.items) |header| {
            const new_header = try header.clone(allocator);
            errdefer {
                var h = new_header;
                h.deinit(allocator);
            }
            try new_list.entries.append(allocator, new_header);
        }

        return new_list;
    }

    /// Get the number of headers in the list
    pub fn len(self: *const HeaderList) usize {
        return self.entries.items.len;
    }

    /// Check if the list is empty
    pub fn isEmpty(self: *const HeaderList) bool {
        return self.entries.items.len == 0;
    }

    /// Iterator over headers
    pub fn iterator(self: *const HeaderList) []const Header {
        return self.entries.items;
    }

    // =========================================================================
    // Helper functions
    // =========================================================================

    /// Trim HTTP tab or space (0x09, 0x20) from start and end of value.
    fn trimHttpWhitespace(value: []const u8) []const u8 {
        var start: usize = 0;
        var end: usize = value.len;

        while (start < end and (value[start] == 0x09 or value[start] == 0x20)) {
            start += 1;
        }

        while (end > start and (value[end - 1] == 0x09 or value[end - 1] == 0x20)) {
            end -= 1;
        }

        return value[start..end];
    }
};

/// Normalize a header value by removing leading/trailing HTTP whitespace.
///
/// Spec: "To normalize a byte sequence `potentialValue`, remove any leading
/// and trailing HTTP whitespace bytes from `potentialValue`."
pub fn normalize(value: []const u8) []const u8 {
    return HeaderList.trimHttpWhitespace(value);
}

// =============================================================================
// Tests
// =============================================================================

test "HeaderList: init and deinit" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try std.testing.expect(list.isEmpty());
    try std.testing.expectEqual(@as(usize, 0), list.len());
}

test "HeaderList: append and contains" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Content-Type", "text/html");
    try std.testing.expect(list.contains("Content-Type"));
    try std.testing.expect(list.contains("content-type")); // case-insensitive
    try std.testing.expect(list.contains("CONTENT-TYPE")); // case-insensitive
    try std.testing.expect(!list.contains("Accept"));
}

test "HeaderList: append keeps a name's case, reusing the case of one already in the list" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Content-Type", "text/html");
    // Fetch "append" step 1: "If list contains name, then set name to the
    // first such header's name."
    try list.append("CONTENT-TYPE", "text/plain");
    try list.append("X-Custom", "1");

    try std.testing.expectEqual(@as(usize, 3), list.len());
    try std.testing.expectEqualStrings("Content-Type", list.entries.items[0].name);
    try std.testing.expectEqualStrings("Content-Type", list.entries.items[1].name);
    try std.testing.expectEqualStrings("X-Custom", list.entries.items[2].name);
    // Sort and combine lowercases.
    var sorted = try list.sortAndCombine(allocator);
    defer sorted.deinit();
    try std.testing.expectEqualStrings("content-type", sorted.entries.items[0].name);
    try std.testing.expectEqualStrings("x-custom", sorted.entries.items[1].name);
}

test "HeaderList: get combines values with comma-space" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "text/html");
    try list.append("Accept", "application/json");

    const value = try list.get(allocator, "Accept") orelse unreachable;
    defer allocator.free(value);

    try std.testing.expectEqualStrings("text/html, application/json", value);
}

test "HeaderList: get returns null for non-existent header" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    const value = try list.get(allocator, "Accept");
    try std.testing.expect(value == null);
}

test "HeaderList: delete removes all matching headers" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "text/html");
    try list.append("Content-Type", "text/plain");
    try list.append("Accept", "application/json");

    list.delete("Accept");

    try std.testing.expectEqual(@as(usize, 1), list.len());
    try std.testing.expect(!list.contains("Accept"));
    try std.testing.expect(list.contains("Content-Type"));
}

test "HeaderList: set replaces first and removes others" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "text/html");
    try list.append("Accept", "application/json");
    try list.append("Content-Type", "text/plain");

    try list.set("Accept", "application/xml");

    try std.testing.expectEqual(@as(usize, 2), list.len());

    const value = try list.get(allocator, "Accept") orelse unreachable;
    defer allocator.free(value);
    try std.testing.expectEqualStrings("application/xml", value);
}

test "HeaderList: set appends if not found" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.set("Accept", "text/html");

    try std.testing.expectEqual(@as(usize, 1), list.len());
    try std.testing.expect(list.contains("Accept"));
}

test "HeaderList: combine appends to existing value" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "text/html");
    try list.combine("Accept", "application/json");

    const value = try list.get(allocator, "Accept") orelse unreachable;
    defer allocator.free(value);
    try std.testing.expectEqualStrings("text/html, application/json", value);
}

test "HeaderList: combine appends if not found" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.combine("Accept", "text/html");

    try std.testing.expectEqual(@as(usize, 1), list.len());
    const value = try list.get(allocator, "Accept") orelse unreachable;
    defer allocator.free(value);
    try std.testing.expectEqualStrings("text/html", value);
}

test "HeaderList: getSetCookie returns separate values" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Set-Cookie", "a=1");
    try list.append("Set-Cookie", "b=2");
    try list.append("Content-Type", "text/html");

    const cookies = try list.getSetCookie(allocator);
    defer {
        for (cookies) |c| allocator.free(c);
        allocator.free(cookies);
    }

    try std.testing.expectEqual(@as(usize, 2), cookies.len);
    try std.testing.expectEqualStrings("a=1", cookies[0]);
    try std.testing.expectEqualStrings("b=2", cookies[1]);
}

test "HeaderList: every change moves its number, and a read does not" {
    var list = HeaderList.init(std.testing.allocator);
    defer list.deinit();
    const Change = struct {
        fn moved(of: *const HeaderList, last: *u32) !void {
            try std.testing.expect(of.changes != last.*);
            last.* = of.changes;
        }
    };
    var last = list.changes;
    try list.append("b", "2");
    try Change.moved(&list, &last);
    try list.append("a", "1");
    try Change.moved(&list, &last);
    try list.set("a", "3");
    try Change.moved(&list, &last);
    try list.combine("a", "4");
    try Change.moved(&list, &last);
    var sorted = try list.sortAndCombine(std.testing.allocator);
    defer sorted.deinit();
    list.delete("none");
    try std.testing.expect(list.contains("a") and list.changes == last);
    list.delete("a");
    try Change.moved(&list, &last);
    list.removeAt(0);
    try Change.moved(&list, &last);
    list.clear();
    try Change.moved(&list, &last);
    try std.testing.expect(list.isEmpty());
}

test "HeaderList: sortAndCombine sorts and combines (except Set-Cookie)" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Content-Type", "text/html");
    try list.append("Accept", "text/html");
    try list.append("Set-Cookie", "a=1");
    try list.append("Accept", "application/json");
    try list.append("Set-Cookie", "b=2");

    var sorted = try list.sortAndCombine(allocator);
    defer sorted.deinit();

    // Should be sorted: accept, content-type, set-cookie, set-cookie
    try std.testing.expectEqual(@as(usize, 4), sorted.len());

    try std.testing.expectEqualStrings("accept", sorted.entries.items[0].name);
    try std.testing.expectEqualStrings("text/html, application/json", sorted.entries.items[0].value);

    try std.testing.expectEqualStrings("content-type", sorted.entries.items[1].name);
    try std.testing.expectEqualStrings("text/html", sorted.entries.items[1].value);

    try std.testing.expectEqualStrings("set-cookie", sorted.entries.items[2].name);
    try std.testing.expectEqualStrings("a=1", sorted.entries.items[2].value);

    try std.testing.expectEqualStrings("set-cookie", sorted.entries.items[3].name);
    try std.testing.expectEqualStrings("b=2", sorted.entries.items[3].value);
}

test "HeaderList: sort and combine asks for one block a header, and one for the list" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();
    for ([_][2][]const u8{ .{ "X-Request-Id", "1" }, .{ "Accept", "text/html" }, .{ "Content-Type", "text/css" }, .{ "ACCEPT", "*/*" }, .{ "authorization", "Bearer x" } }) |pair| try list.append(pair[0], pair[1]);
    var counting: std.testing.FailingAllocator = .init(allocator, .{});
    var sorted = try list.sortAndCombine(counting.allocator());
    defer sorted.deinit();
    try std.testing.expectEqual(@as(usize, 5), counting.allocations);
    for (sorted.entries.items, [_][2][]const u8{ .{ "accept", "text/html, */*" }, .{ "authorization", "Bearer x" }, .{ "content-type", "text/css" }, .{ "x-request-id", "1" } }) |header, want| {
        try std.testing.expectEqualStrings(want[0], header.name);
        try std.testing.expectEqualStrings(want[1], header.value);
    }
}

test "HeaderList: sort and combine gives what its steps say, for lists of any names" {
    const allocator = std.testing.allocator;
    var random: std.Random.DefaultPrng = .init(0x650);
    const names = [_][]const u8{ "a", "A", "b", "B-c", "b-C", "b_c", "set-cookie", "Set-Cookie", "SET-COOKIE", "x", "x-1", "X-1", "x-10", "zz", "Z" };
    for (0..200) |round| {
        var list = HeaderList.init(allocator);
        defer list.deinit();
        for (0..random.random().uintLessThan(usize, if (round % 4 == 0) 80 else 12)) |i| {
            var room: [8]u8 = undefined;
            try list.append(names[random.random().uintLessThan(usize, names.len)], std.fmt.bufPrint(&room, "v{d}", .{i}) catch unreachable);
        }
        var sorted = try list.sortAndCombine(allocator);
        defer sorted.deinit();
        // The steps as they are written: the set of the names, sorted, and of each what "get" gives.
        var at: usize = 0;
        for ([_][]const u8{ "a", "b", "b-c", "b_c", "set-cookie", "x", "x-1", "x-10", "z", "zz" }) |name| {
            if (std.mem.eql(u8, name, "set-cookie")) {
                for (list.entries.items) |header| if (std.ascii.eqlIgnoreCase(header.name, name)) {
                    try std.testing.expectEqualStrings(name, sorted.entries.items[at].name);
                    try std.testing.expectEqualStrings(header.value, sorted.entries.items[at].value);
                    at += 1;
                };
                continue;
            }
            const value = try list.get(allocator, name) orelse continue;
            defer allocator.free(value);
            try std.testing.expectEqualStrings(name, sorted.entries.items[at].name);
            try std.testing.expectEqualStrings(value, sorted.entries.items[at].value);
            at += 1;
        }
        try std.testing.expectEqual(at, sorted.len());
    }
}

test "HeaderList: clone creates independent copy" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "text/html");

    var cloned = try list.clone(allocator);
    defer cloned.deinit();

    // Modify original
    list.delete("Accept");

    // Cloned should be unaffected
    try std.testing.expect(cloned.contains("Accept"));
    try std.testing.expect(!list.contains("Accept"));
}

test "HeaderList: getDecodeSplit basic" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("A", "nosniff,");

    const values = try list.getDecodeSplit(allocator, "A") orelse unreachable;
    defer {
        for (values) |v| allocator.free(v);
        allocator.free(values);
    }

    try std.testing.expectEqual(@as(usize, 2), values.len);
    try std.testing.expectEqualStrings("nosniff", values[0]);
    try std.testing.expectEqualStrings("", values[1]);
}

test "HeaderList: getDecodeSplit with quotes" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("A", "\"1,2\", 3");

    const values = try list.getDecodeSplit(allocator, "A") orelse unreachable;
    defer {
        for (values) |v| allocator.free(v);
        allocator.free(values);
    }

    try std.testing.expectEqual(@as(usize, 2), values.len);
    try std.testing.expectEqualStrings("\"1,2\"", values[0]);
    try std.testing.expectEqualStrings("3", values[1]);
}

test "HeaderList: getDecodeSplit returns null for missing header" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    const values = try list.getDecodeSplit(allocator, "B");
    try std.testing.expect(values == null);
}

test "normalize: removes HTTP whitespace" {
    try std.testing.expectEqualStrings("value", normalize("  value  "));
    try std.testing.expectEqualStrings("value", normalize("\tvalue\t"));
    try std.testing.expectEqualStrings("value", normalize(" \t value \t "));
    try std.testing.expectEqualStrings("", normalize("   "));
    try std.testing.expectEqualStrings("a b c", normalize("  a b c  "));
}

test "HeaderList: empty value handling" {
    const allocator = std.testing.allocator;
    var list = HeaderList.init(allocator);
    defer list.deinit();

    try list.append("Accept", "");

    const value = try list.get(allocator, "Accept") orelse unreachable;
    defer allocator.free(value);
    try std.testing.expectEqualStrings("", value);
}
