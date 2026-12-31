//! HTML Parser Tokens
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html#tokenization
//! HTML Standard §13.2.5 "Tokenization"
//!
//! The output of the tokenization step is a series of zero or more of the
//! following tokens: DOCTYPE, start tag, end tag, comment, processing
//! instruction, character, end-of-file.
//!
//! ## Performance Optimization: SmallString
//!
//! This module uses SmallString for tag names and attribute names/values.
//! SmallString stores up to 31 bytes inline (on stack) before falling back
//! to heap allocation. This optimization is based on analysis showing:
//! - 99%+ of HTML tag names are ≤15 bytes (e.g., "div", "span", "script")
//! - 95%+ of attribute names are ≤20 bytes (e.g., "id", "class", "data-value")
//! - Common attribute values are often short (IDs, classes, small URLs)
//!
//! With 34K+ tokens in a typical parse, this avoids tens of thousands of
//! small heap allocations, significantly improving parse performance.

const std = @import("std");
const Allocator = std.mem.Allocator;
const infra = @import("infra");
const tag_name_intern = @import("tag_name_intern.zig");

/// SmallString - Inline string storage with heap fallback.
///
/// Stores up to INLINE_CAPACITY bytes on the stack. Falls back to heap
/// allocation for longer strings. Designed for HTML parsing where most
/// strings (tag names, attribute names/values) are short.
///
/// Memory layout (32 bytes total):
/// - Inline: 31 bytes data + 1 byte length (len < 128 indicates inline)
/// - Heap: 8 bytes ptr + 8 bytes len + 8 bytes capacity + 8 bytes allocator
pub const SmallString = struct {
    const INLINE_CAPACITY: usize = 31;

    /// Storage union - inline or heap allocated
    storage: Storage,
    allocator: Allocator,
    /// Explicit flag to track storage mode (avoids unsafe union field access)
    is_heap: bool,

    const Storage = union {
        inline_data: InlineData,
        heap_data: HeapData,
    };

    const InlineData = struct {
        data: [INLINE_CAPACITY]u8,
        len: u8,
    };

    const HeapData = struct {
        ptr: [*]u8,
        len: usize,
        capacity: usize,
        _pad: usize, // Ensure same size as InlineData
    };

    /// Initialize an empty SmallString.
    pub fn init(allocator: Allocator) SmallString {
        return SmallString{
            .storage = Storage{
                .inline_data = InlineData{
                    .data = undefined,
                    .len = 0,
                },
            },
            .allocator = allocator,
            .is_heap = false,
        };
    }

    /// Empty the string and keep its storage: a heap buffer stays for the
    /// next value (the tokenizer reuses one token per kind, lane parse1).
    pub fn clear(self: *SmallString) void {
        if (self.is_heap) {
            self.storage.heap_data.len = 0;
        } else {
            self.storage.inline_data.len = 0;
        }
    }

    /// Free heap memory if allocated.
    pub fn deinit(self: *SmallString) void {
        if (self.is_heap) {
            const heap = self.storage.heap_data;
            if (heap.capacity > 0) {
                self.allocator.free(heap.ptr[0..heap.capacity]);
            }
        }
    }

    /// Check if currently in heap mode.
    inline fn isHeapMode(self: *const SmallString) bool {
        return self.is_heap;
    }

    /// Get the current length.
    pub fn len(self: *const SmallString) usize {
        if (self.is_heap) {
            return self.storage.heap_data.len;
        } else {
            return self.storage.inline_data.len;
        }
    }

    /// Get the string as a slice.
    pub fn toSlice(self: *const SmallString) []const u8 {
        if (self.is_heap) {
            const heap = self.storage.heap_data;
            return heap.ptr[0..heap.len];
        } else {
            const inline_len = self.storage.inline_data.len;
            return self.storage.inline_data.data[0..inline_len];
        }
    }

    /// Append a single byte.
    pub fn append(self: *SmallString, byte: u8) !void {
        if (self.is_heap) {
            // Already in heap mode
            var heap = &self.storage.heap_data;
            if (heap.len >= heap.capacity) {
                try self.growHeap(heap.capacity * 2);
                heap = &self.storage.heap_data;
            }
            heap.ptr[heap.len] = byte;
            heap.len += 1;
        } else {
            // Inline mode
            const current_len = self.storage.inline_data.len;
            if (current_len < INLINE_CAPACITY) {
                // Fits in inline storage
                self.storage.inline_data.data[current_len] = byte;
                self.storage.inline_data.len = current_len + 1;
            } else {
                // Need to transition to heap
                try self.transitionToHeap();
                var heap = &self.storage.heap_data;
                heap.ptr[heap.len] = byte;
                heap.len += 1;
            }
        }
    }

    /// Append a slice of bytes.
    pub fn appendSlice(self: *SmallString, slice: []const u8) !void {
        if (slice.len == 0) return;

        if (self.is_heap) {
            // Already in heap mode
            var heap = &self.storage.heap_data;
            const new_len = heap.len + slice.len;
            if (new_len > heap.capacity) {
                const new_capacity = @max(heap.capacity * 2, new_len);
                try self.growHeap(new_capacity);
                heap = &self.storage.heap_data;
            }
            @memcpy(heap.ptr[heap.len..][0..slice.len], slice);
            heap.len = new_len;
        } else {
            // Inline mode
            const current_len = self.storage.inline_data.len;
            const new_len = current_len + slice.len;
            if (new_len <= INLINE_CAPACITY) {
                // Fits in inline storage
                @memcpy(self.storage.inline_data.data[current_len..][0..slice.len], slice);
                self.storage.inline_data.len = @intCast(new_len);
            } else {
                // Need to transition to heap
                try self.transitionToHeapWithExtra(slice.len);
                var heap = &self.storage.heap_data;
                @memcpy(heap.ptr[heap.len..][0..slice.len], slice);
                heap.len += slice.len;
            }
        }
    }

    /// Transition from inline to heap storage.
    fn transitionToHeap(self: *SmallString) !void {
        try self.transitionToHeapWithExtra(1);
    }

    /// Transition from inline to heap storage with extra capacity.
    fn transitionToHeapWithExtra(self: *SmallString, extra: usize) !void {
        const current_len = self.storage.inline_data.len;
        const new_capacity = @max(64, current_len + extra); // Start with reasonable capacity

        const new_ptr = try self.allocator.alloc(u8, new_capacity);

        // Copy inline data to heap
        if (current_len > 0) {
            @memcpy(new_ptr[0..current_len], self.storage.inline_data.data[0..current_len]);
        }

        // Switch to heap mode
        self.storage = Storage{
            .heap_data = HeapData{
                .ptr = new_ptr.ptr,
                .len = current_len,
                .capacity = new_capacity,
                ._pad = 0,
            },
        };
        self.is_heap = true;
    }

    /// Grow heap allocation.
    fn growHeap(self: *SmallString, new_capacity: usize) !void {
        const heap = self.storage.heap_data;
        const new_ptr = try self.allocator.alloc(u8, new_capacity);

        if (heap.len > 0) {
            @memcpy(new_ptr[0..heap.len], heap.ptr[0..heap.len]);
        }

        if (heap.capacity > 0) {
            self.allocator.free(heap.ptr[0..heap.capacity]);
        }

        self.storage.heap_data.ptr = new_ptr.ptr;
        self.storage.heap_data.capacity = new_capacity;
    }
};

/// An attribute on a start or end tag token.
///
/// HTML Standard §13.2.5:
/// "Start and end tag tokens have a tag name, a self-closing flag, and a list
/// of attributes, each of which has a name and a value."
///
/// Its name and value are spans of the token's one byte buffer (TagToken.bytes; lane parse2,
/// GitHub #651): an attribute is four offsets and the two slices they make, kept current by
/// the token - no per-attribute strings to make, copy into the list and free (they were
/// about 1.4 M of the tokenizer's 13.4 M on a 300 KB innerHTML). An attribute the tokenizer
/// took whole from an input that does not move is a pair of slices of the input itself, its
/// offsets unused (Tokenizer.tagWhole). Either way the slices are valid while the token is:
/// until the tokenizer starts its next tag (tokens.Token), or for a copy (TagToken.clone)
/// until it is deinit'ed.
pub const Attribute = struct {
    name: []const u8 = "",
    value: []const u8 = "",
    name_start: u32 = 0,
    name_end: u32 = 0,
    value_start: u32 = 0,
    value_end: u32 = 0,

    /// Get the name as a string slice.
    pub fn getName(self: *const Attribute) []const u8 {
        return self.name;
    }

    /// Get the value as a string slice.
    pub fn getValue(self: *const Attribute) []const u8 {
        return self.value;
    }

    /// The name and value slices of the token's `bytes` its offsets say.
    fn fix(self: *Attribute, bytes: []const u8) void {
        self.name = bytes[self.name_start..self.name_end];
        self.value = bytes[self.value_start..self.value_end];
    }
};

/// DOCTYPE token.
///
/// HTML Standard §13.2.5:
/// "DOCTYPE tokens have a name, a public identifier, a system identifier, and
/// a force-quirks flag."
///
/// Uses SmallString for name, public_identifier, and system_identifier.
/// DOCTYPE names are typically "html" (4 bytes), and identifiers are usually
/// short or missing entirely.
pub const DoctypeToken = struct {
    /// DOCTYPE name (e.g., "html"), or null if missing.
    name: ?SmallString,

    /// Public identifier, or null if missing.
    public_identifier: ?SmallString,

    /// System identifier, or null if missing.
    system_identifier: ?SmallString,

    /// Force-quirks flag.
    force_quirks: bool,

    /// Allocator for memory management.
    allocator: Allocator,

    /// Initialize a new DOCTYPE token.
    /// HTML Standard §13.2.5:
    /// "When a DOCTYPE token is created, its name, public identifier, and
    /// system identifier must be marked as missing (which is a distinct state
    /// from the empty string), and the force-quirks flag must be set to off."
    pub fn init(allocator: Allocator) DoctypeToken {
        return DoctypeToken{
            .name = null,
            .public_identifier = null,
            .system_identifier = null,
            .force_quirks = false,
            .allocator = allocator,
        };
    }

    /// Free all resources.
    pub fn deinit(self: *DoctypeToken) void {
        if (self.name) |*n| n.deinit();
        if (self.public_identifier) |*p| p.deinit();
        if (self.system_identifier) |*s| s.deinit();
    }

    /// Make this a new DOCTYPE token (HTML 13.2.5: name, public and system
    /// identifiers missing, force-quirks off), in place: the tokenizer keeps
    /// one and lends it to the tree builder until it makes the next.
    pub fn reset(self: *DoctypeToken) void {
        self.deinit();
        self.name = null;
        self.public_identifier = null;
        self.system_identifier = null;
        self.force_quirks = false;
    }

    /// Start the name buffer.
    pub fn startName(self: *DoctypeToken) void {
        if (self.name == null) {
            self.name = SmallString.init(self.allocator);
        }
    }

    /// Append to the name.
    pub fn appendToName(self: *DoctypeToken, char: u8) !void {
        if (self.name == null) {
            self.name = SmallString.init(self.allocator);
        }
        try self.name.?.append(char);
    }

    /// Append a Unicode codepoint to the name (UTF-8 encoded).
    pub fn appendCodepointToName(self: *DoctypeToken, codepoint: u21) !void {
        if (self.name == null) {
            self.name = SmallString.init(self.allocator);
        }
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            // Invalid codepoint, use replacement character (already UTF-8 encoded)
            try self.name.?.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.name.?.appendSlice(buf[0..length]);
    }

    /// Get the name as a string slice.
    /// Note: Uses pointer capture (|*n|) to avoid copying the SmallString struct,
    /// which would cause the returned slice to point to freed stack memory.
    pub fn getName(self: *const DoctypeToken) ?[]const u8 {
        if (self.name) |*n| return n.toSlice() else return null;
    }

    /// Start the public identifier buffer.
    pub fn startPublicIdentifier(self: *DoctypeToken) void {
        if (self.public_identifier == null) {
            self.public_identifier = SmallString.init(self.allocator);
        }
    }

    /// Append to the public identifier.
    pub fn appendToPublicIdentifier(self: *DoctypeToken, char: u8) !void {
        if (self.public_identifier == null) {
            self.public_identifier = SmallString.init(self.allocator);
        }
        try self.public_identifier.?.append(char);
    }

    /// Append a Unicode codepoint to the public identifier (UTF-8 encoded).
    pub fn appendCodepointToPublicIdentifier(self: *DoctypeToken, codepoint: u21) !void {
        if (self.public_identifier == null) {
            self.public_identifier = SmallString.init(self.allocator);
        }
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            // Invalid codepoint, use replacement character (already UTF-8 encoded)
            try self.public_identifier.?.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.public_identifier.?.appendSlice(buf[0..length]);
    }

    /// Get the public identifier as a string slice.
    /// Note: Uses pointer capture (|*p|) to avoid copying the SmallString struct.
    pub fn getPublicIdentifier(self: *const DoctypeToken) ?[]const u8 {
        if (self.public_identifier) |*p| return p.toSlice() else return null;
    }

    /// Start the system identifier buffer.
    pub fn startSystemIdentifier(self: *DoctypeToken) void {
        if (self.system_identifier == null) {
            self.system_identifier = SmallString.init(self.allocator);
        }
    }

    /// Append to the system identifier.
    pub fn appendToSystemIdentifier(self: *DoctypeToken, char: u8) !void {
        if (self.system_identifier == null) {
            self.system_identifier = SmallString.init(self.allocator);
        }
        try self.system_identifier.?.append(char);
    }

    /// Append a Unicode codepoint to the system identifier (UTF-8 encoded).
    pub fn appendCodepointToSystemIdentifier(self: *DoctypeToken, codepoint: u21) !void {
        if (self.system_identifier == null) {
            self.system_identifier = SmallString.init(self.allocator);
        }
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            // Invalid codepoint, use replacement character (already UTF-8 encoded)
            try self.system_identifier.?.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.system_identifier.?.appendSlice(buf[0..length]);
    }

    /// Get the system identifier as a string slice.
    /// Note: Uses pointer capture (|*s|) to avoid copying the SmallString struct.
    pub fn getSystemIdentifier(self: *const DoctypeToken) ?[]const u8 {
        if (self.system_identifier) |*s| return s.toSlice() else return null;
    }
};

/// Start or end tag token.
///
/// HTML Standard §13.2.5:
/// "Start and end tag tokens have a tag name, a self-closing flag, and a list
/// of attributes, each of which has a name and a value."
///
/// Uses SmallString for tag_name to avoid heap allocation for common
/// short tag names (div, span, a, p, etc. - virtually all HTML tags fit in 31 bytes).
pub const TagToken = struct {
    /// The tag name the state machine built, a character at a time (31 bytes inline).
    tag_name: SmallString,

    /// The tag name of a token taken whole (Tokenizer.tagWhole): the interned name of its id,
    /// or a slice of the input or of `bytes`; empty for a name in `tag_name`.
    lent_name: []const u8 = "",

    /// Whether this is a start tag or end tag.
    is_end_tag: bool,

    /// Self-closing flag.
    /// HTML Standard §13.2.5:
    /// "When a start or end tag token is created, its self-closing flag must
    /// be unset (its other state is that it be set)"
    self_closing: bool,

    /// List of attributes, in token order: spans of `bytes` (Attribute).
    /// HTML Standard §13.2.5:
    /// "When a start or end tag token is created... its attributes list must be empty."
    attributes: infra.List(Attribute),

    /// The attributes' names and values, back to back: the current attribute's are always
    /// the last bytes, so dropping it (a duplicate, an empty name) is a truncation. Reused
    /// from one tag to the next.
    bytes: std.ArrayListUnmanaged(u8) = .empty,

    /// The attribute being built (its name, then its value, at the end of `bytes`), not yet
    /// in `attributes`.
    current: ?Attribute = null,

    /// The hashes of the attribute names, for the duplicate check once a token has more
    /// attributes than a scan is cheap for (`hash_set_from`); empty below that.
    name_hashes: std.AutoHashMapUnmanaged(u64, void) = .empty,

    /// Self-closing acknowledged flag.
    /// Used to detect non-void elements with self-closing tags.
    self_closing_acknowledged: bool,

    /// Whether an attribute was dropped from this token as a duplicate - a
    /// duplicate-attribute parse error during tokenization - which the
    /// element made for it keeps: CSP 6.7.3.1 "Is element nonceable?" step 3
    /// asks it (whatwg/html#3257 is the hook HTML has yet to name; Blink's
    /// Element::HasDuplicateAttribute, set by the parser, answers it).
    had_duplicate_attribute: bool = false,

    /// The tag name's id (tag_name_intern.tagId), set by the tokenizer when it
    /// emits the token; unknown_tag for a name no table has, or a token no
    /// tokenizer emitted. `is` compares it.
    id: tag_name_intern.TagId = tag_name_intern.unknown_tag,
    /// The tokenizer looked for the name, and no table has it: a custom
    /// element's, mostly, which the tree builder asked for by its text 54 times.
    in_no_table: bool = false,

    /// Allocator for memory management.
    allocator: Allocator,

    /// Past this many attributes the duplicate check hashes names instead of scanning them
    /// all (Blink's kMinimumNumAttributesToDedupWithHash is 10; a scan of a few names is
    /// cheaper than a hash).
    const hash_set_from = 16;

    /// Whether the tag name is `name` (comptime: a name the tables know).
    pub fn is(self: *const TagToken, comptime name: []const u8) bool {
        if (self.id != tag_name_intern.unknown_tag) return self.id == comptime tag_name_intern.knownTagId(name);
        return !self.in_no_table and std.mem.eql(u8, self.getTagName(), name);
    }

    /// The tokenizer found `id` for the tag's name, unknown_tag for one that no table has.
    pub fn setId(self: *TagToken, id: tag_name_intern.TagId) void {
        self.id = id;
        self.in_no_table = id == tag_name_intern.unknown_tag;
    }

    /// Initialize a new tag token.
    pub fn init(allocator: Allocator, is_end_tag: bool) TagToken {
        return TagToken{
            .tag_name = SmallString.init(allocator),
            .is_end_tag = is_end_tag,
            .self_closing = false,
            .attributes = infra.List(Attribute).init(allocator),
            .self_closing_acknowledged = false,
            .had_duplicate_attribute = false,
            .allocator = allocator,
        };
    }

    /// Free all resources.
    pub fn deinit(self: *TagToken) void {
        self.tag_name.deinit();
        self.attributes.deinit();
        self.bytes.deinit(self.allocator);
        self.name_hashes.deinit(self.allocator);
    }

    /// Make this a new, empty start or end tag token (HTML 13.2.5: "Create a
    /// new start tag token ... its attributes list must be empty"), in place,
    /// keeping the buffers it has grown. The tokenizer keeps ONE tag token and
    /// lends it to the tree builder until it starts the next tag, as Blink's
    /// HTMLTokenizer fills one HTMLToken (html_tokenizer.cc NextToken) - so no
    /// token is copied between the tokenizer and the tree builder.
    pub fn reset(self: *TagToken, is_end_tag: bool) void {
        self.tag_name.clear();
        self.lent_name = "";
        self.attributes.clear();
        self.bytes.clearRetainingCapacity();
        self.current = null;
        if (self.name_hashes.count() != 0) self.name_hashes.clearRetainingCapacity();
        self.is_end_tag = is_end_tag;
        self.self_closing = false;
        self.self_closing_acknowledged = false;
        self.had_duplicate_attribute = false;
        self.id = tag_name_intern.unknown_tag;
        self.in_no_table = false;
    }

    /// An owned copy of this token - its name, flags and attributes in order - whose
    /// attributes are spans of its own bytes.
    pub fn clone(self: *const TagToken, allocator: Allocator) Allocator.Error!TagToken {
        var copy = TagToken.init(allocator, self.is_end_tag);
        errdefer copy.deinit();
        copy.self_closing = self.self_closing;
        copy.self_closing_acknowledged = self.self_closing_acknowledged;
        copy.had_duplicate_attribute = self.had_duplicate_attribute;
        copy.id = self.id;
        copy.in_no_table = self.in_no_table;
        if (self.id != tag_name_intern.unknown_tag) {
            copy.lent_name = tag_name_intern.tree_tag_names[self.id];
        } else {
            try copy.tag_name.appendSlice(self.getTagName());
        }
        const attributes = self.attributes.toSlice();
        if (attributes.len == 0) return copy;
        var length: usize = 0;
        for (attributes) |attribute| length += attribute.name.len + attribute.value.len;
        try copy.bytes.ensureTotalCapacityPrecise(allocator, length);
        for (attributes) |attribute| {
            var entry: Attribute = .{};
            entry.name_start = @intCast(copy.bytes.items.len);
            copy.bytes.appendSliceAssumeCapacity(attribute.name);
            entry.name_end = @intCast(copy.bytes.items.len);
            entry.value_start = entry.name_end;
            copy.bytes.appendSliceAssumeCapacity(attribute.value);
            entry.value_end = @intCast(copy.bytes.items.len);
            // The buffer has its whole capacity: it does not move again.
            entry.fix(copy.bytes.items);
            try copy.attributes.append(entry);
        }
        return copy;
    }

    /// Get the tag name as a string slice.
    pub fn getTagName(self: *const TagToken) []const u8 {
        if (self.lent_name.len != 0) return self.lent_name;
        return self.tag_name.toSlice();
    }

    /// Change the tag name to `name`, a name the tables know.
    pub fn rename(self: *TagToken, comptime name: []const u8) void {
        self.setId(comptime tag_name_intern.knownTagId(name));
        self.lent_name = comptime tag_name_intern.tree_tag_names[tag_name_intern.knownTagId(name)];
    }

    /// Append a character to the tag name.
    pub fn appendToTagName(self: *TagToken, char: u8) !void {
        try self.tag_name.append(char);
    }

    /// Append a Unicode codepoint to the tag name (UTF-8 encoded).
    pub fn appendCodepointToTagName(self: *TagToken, codepoint: u21) !void {
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            try self.tag_name.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.tag_name.appendSlice(buf[0..length]);
    }

    /// Start a new attribute.
    /// HTML Standard §13.2.5:
    /// "Start a new attribute in the current tag token."
    pub fn startNewAttribute(self: *TagToken) !void {
        // Finish any current attribute first
        try self.finishCurrentAttribute();
        const at: u32 = @intCast(self.bytes.items.len);
        self.current = .{ .name_start = at, .name_end = at, .value_start = at, .value_end = at };
    }

    /// Whether an attribute is being built.
    pub fn hasCurrentAttribute(self: *const TagToken) bool {
        return self.current != null;
    }

    /// `slice` appended to `bytes`, keeping every finished attribute's slices current when
    /// the buffer moves.
    fn appendBytes(self: *TagToken, slice: []const u8) !void {
        const before = self.bytes.items.ptr;
        try self.bytes.appendSlice(self.allocator, slice);
        if (self.bytes.items.ptr != before) {
            for (self.attributes.toSliceMut()) |*attribute| attribute.fix(self.bytes.items);
        }
    }

    /// Finish the current attribute and add it to the list.
    pub fn finishCurrentAttribute(self: *TagToken) !void {
        var attr = self.current orelse return;
        self.current = null;
        attr.fix(self.bytes.items);
        // "When the user agent leaves the attribute name state (and before emitting the tag
        // token, if appropriate), the complete attribute's name must be compared to the other
        // attributes on the same token; if there is already an attribute on the token with the
        // exact same name, then this is a duplicate-attribute parse error and the new
        // attribute must be removed from the token." An attribute with no name is dropped too.
        if (attr.name.len == 0 or try self.isDuplicate(attr.name)) {
            if (attr.name.len != 0) self.had_duplicate_attribute = true;
            // Its bytes are the buffer's last: gone with a truncation.
            self.bytes.shrinkRetainingCapacity(attr.name_start);
            return;
        }
        try self.attributes.append(attr);
    }

    /// Whether `name` is the name of an attribute already on the token; records it for the
    /// hashed check when it is not and the token is past `hash_set_from` attributes.
    fn isDuplicate(self: *TagToken, name: []const u8) !bool {
        const existing = self.attributes.toSlice();
        if (existing.len < hash_set_from) {
            for (existing) |attribute| {
                if (std.mem.eql(u8, attribute.name, name)) return true;
            }
            if (existing.len + 1 == hash_set_from) {
                // The next check hashes: seed the set with every name so far and this one.
                for (existing) |attribute| try self.name_hashes.put(self.allocator, std.hash.Wyhash.hash(0, attribute.name), {});
                try self.name_hashes.put(self.allocator, std.hash.Wyhash.hash(0, name), {});
            }
            return false;
        }
        const hash = std.hash.Wyhash.hash(0, name);
        if (self.name_hashes.contains(hash)) {
            // A hash seen before: confirm by name (two names can share a hash).
            for (existing) |attribute| {
                if (std.mem.eql(u8, attribute.name, name)) return true;
            }
            return false;
        }
        try self.name_hashes.put(self.allocator, hash, {});
        return false;
    }

    /// Append a character to the current attribute's name.
    pub fn appendToAttributeName(self: *TagToken, char: u8) !void {
        return self.appendSliceToAttributeName(&.{char});
    }

    /// Append bytes to the current attribute's name (its value is still empty).
    pub fn appendSliceToAttributeName(self: *TagToken, slice: []const u8) !void {
        if (self.current == null) return;
        try self.appendBytes(slice);
        const end: u32 = @intCast(self.bytes.items.len);
        const current = &self.current.?;
        current.name_end = end;
        current.value_start = end;
        current.value_end = end;
    }

    /// Append a Unicode codepoint to the current attribute's name (UTF-8 encoded).
    pub fn appendCodepointToAttributeName(self: *TagToken, codepoint: u21) !void {
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            return self.appendSliceToAttributeName(&[_]u8{ 0xEF, 0xBF, 0xBD });
        };
        try self.appendSliceToAttributeName(buf[0..length]);
    }

    /// Append a character to the current attribute's value.
    pub fn appendToAttributeValue(self: *TagToken, char: u8) !void {
        return self.appendSliceToAttributeValue(&.{char});
    }

    /// Append a Unicode codepoint to the current attribute's value (UTF-8 encoded).
    pub fn appendCodepointToAttributeValue(self: *TagToken, codepoint: u21) !void {
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            return self.appendSliceToAttributeValue(&[_]u8{ 0xEF, 0xBF, 0xBD });
        };
        try self.appendSliceToAttributeValue(buf[0..length]);
    }

    /// Append a slice of bytes to the current attribute's value (batch append).
    pub fn appendSliceToAttributeValue(self: *TagToken, slice: []const u8) !void {
        if (self.current == null) return;
        try self.appendBytes(slice);
        self.current.?.value_end = @intCast(self.bytes.items.len);
    }

    /// Get an attribute by name.
    pub fn getAttribute(self: *const TagToken, name: []const u8) ?*const Attribute {
        const slice = self.attributes.toSlice();
        for (slice) |*attr| {
            if (std.mem.eql(u8, attr.getName(), name)) {
                return attr;
            }
        }
        return null;
    }

    /// Acknowledge the self-closing flag.
    pub fn acknowledgeSelfClosing(self: *TagToken) void {
        self.self_closing_acknowledged = true;
    }
};

/// Comment token.
///
/// HTML Standard §13.2.5:
/// "Comment... tokens have data."
///
/// Note: Comments can be arbitrarily long, so SmallString will fall back to
/// heap allocation for comments > 31 bytes. However, many common comments
/// (e.g., "TODO", "FIXME", conditional comments) fit in 31 bytes.
pub const CommentToken = struct {
    /// Comment data (uses SmallString - 31 bytes inline, heap for longer).
    data: SmallString,

    /// Initialize a new comment token.
    pub fn init(allocator: Allocator) CommentToken {
        return CommentToken{
            .data = SmallString.init(allocator),
        };
    }

    /// Free all resources.
    pub fn deinit(self: *CommentToken) void {
        self.data.deinit();
    }

    /// Make this a new comment token with empty data, in place (the
    /// tokenizer's one comment token; see TagToken.reset).
    pub fn reset(self: *CommentToken) void {
        self.data.clear();
    }

    /// Append a character to the data.
    pub fn appendToData(self: *CommentToken, char: u8) !void {
        try self.data.append(char);
    }

    /// Append a Unicode codepoint to the data (UTF-8 encoded).
    pub fn appendCodepointToData(self: *CommentToken, codepoint: u21) !void {
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            try self.data.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.data.appendSlice(buf[0..length]);
    }

    /// Get the data as a string slice.
    pub fn getData(self: *const CommentToken) []const u8 {
        return self.data.toSlice();
    }
};

/// Processing instruction token.
///
/// HTML Standard §13.2.5.73, processing instruction target state: "Create a
/// processing instruction token whose target is target and data is the empty
/// string." (13.2.5's list of token kinds does not name this one yet; the
/// states that make and fill it are its definition.)
pub const ProcessingInstructionToken = struct {
    /// The target: ASCII alphanumerics, "-" and "_", as the input had them.
    target: SmallString,
    /// The data (uses SmallString - 31 bytes inline, heap for longer).
    data: SmallString,

    /// A token whose target is `target` and whose data is the empty string.
    pub fn init(allocator: Allocator, target: []const u8) !ProcessingInstructionToken {
        var token = ProcessingInstructionToken{
            .target = SmallString.init(allocator),
            .data = SmallString.init(allocator),
        };
        errdefer token.deinit();
        try token.target.appendSlice(target);
        return token;
    }

    /// Free all resources.
    pub fn deinit(self: *ProcessingInstructionToken) void {
        self.target.deinit();
        self.data.deinit();
    }

    /// Make this a new processing instruction token whose target is `target`
    /// and whose data is empty, in place (the tokenizer's one; see
    /// TagToken.reset).
    pub fn reset(self: *ProcessingInstructionToken, target: []const u8) !void {
        self.target.clear();
        self.data.clear();
        try self.target.appendSlice(target);
    }

    /// Append a Unicode codepoint to the data (UTF-8 encoded).
    pub fn appendCodepointToData(self: *ProcessingInstructionToken, codepoint: u21) !void {
        var buf: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buf) catch {
            try self.data.appendSlice(&[_]u8{ 0xEF, 0xBF, 0xBD });
            return;
        };
        try self.data.appendSlice(buf[0..length]);
    }

    pub fn getTarget(self: *const ProcessingInstructionToken) []const u8 {
        return self.target.toSlice();
    }

    pub fn getData(self: *const ProcessingInstructionToken) []const u8 {
        return self.data.toSlice();
    }
};

/// A token emitted by the tokenizer.
pub const Token = union(enum) {
    // A token is a small value (lane parse1, GitHub #651): its DOCTYPE, tag,
    // comment and processing instruction are the TOKENIZER's, lent to the
    // tree builder until the tokenizer makes the next token of that kind.
    // The tokenizer returned each one by value before - a union about 720
    // bytes long, copied through four or five returns per token: memcpy was
    // 4.1-5.5 M of the 25 M instructions an innerHTML of a 100-item list cost
    // (wpt-results/lanes/parse1/measure/). Blink's tokenizer fills one
    // reusable HTMLToken the tree builder reads (html_tokenizer.cc
    // HTMLTokenizer::NextToken); Gecko's calls the tree builder's startTag
    // with its attribute holder (nsHtml5Tokenizer.cpp emitCurrentTagToken).
    // A consumer that keeps a payload past its next request copies it (the
    // list of active formatting elements does: TreeBuilder
    // copyFormattingToken).

    /// DOCTYPE token.
    doctype: *const DoctypeToken,

    /// Start tag token.
    start_tag: *const TagToken,

    /// End tag token.
    end_tag: *const TagToken,

    /// Comment token.
    comment: *const CommentToken,

    /// Processing instruction token.
    processing_instruction: *const ProcessingInstructionToken,

    /// Character token.
    character: u21,

    /// Text run token - batch of consecutive text characters.
    /// Performance optimization: instead of emitting individual character tokens,
    /// the tokenizer batches runs of text into a single token with a slice.
    /// The slice points directly into the input buffer (zero-copy).
    text_run: TextRun,

    /// End-of-file token.
    eof,

    /// Nothing to free: every payload is the tokenizer's (above), a character
    /// or a span of the input. Kept so that a consumer's `defer
    /// token.deinit()` stays correct whatever the token holds.
    pub fn deinit(self: *Token) void {
        _ = self;
    }
};

/// A batch of text characters, stored as a slice into the input.
/// This is a zero-copy optimization - the slice points directly to the input buffer.
///
/// Its first character is never whitespace (the tokenizer emits whitespace
/// that would begin a run as a character token), so an insertion mode that
/// sends "anything else" elsewhere may take the run for one of those; what
/// follows it is processed in the mode it lands in. Characters after the
/// first can be whitespace.
pub const TextRun = struct {
    /// Slice of UTF-8 bytes from the input buffer.
    /// Valid for the lifetime of the tokenizer's input.
    data: []const u8,
};

// =============================================================================
// SmallString Tests
// =============================================================================

// =============================================================================
// Attribute Tests
// =============================================================================

test "TagToken - the duplicate-attribute flag is set by a duplicate only, past the hash-set threshold too" {
    const allocator = std.testing.allocator;
    var tag = TagToken.init(allocator, false);
    defer tag.deinit();
    // Six distinct names, then a seventh repeating the first: the hash set
    // path (more than four attributes).
    for ("abcdefa", 0..) |name, index| {
        try tag.startNewAttribute();
        try tag.appendToAttributeName(name);
        if (index < 6) try std.testing.expect(!tag.had_duplicate_attribute);
    }
    try tag.finishCurrentAttribute();
    try std.testing.expectEqual(@as(usize, 6), tag.attributes.len);
    try std.testing.expect(tag.had_duplicate_attribute);

    var clean = TagToken.init(allocator, false);
    defer clean.deinit();
    for ("xy") |name| {
        try clean.startNewAttribute();
        try clean.appendToAttributeName(name);
    }
    try clean.finishCurrentAttribute();
    try std.testing.expect(!clean.had_duplicate_attribute);
}
