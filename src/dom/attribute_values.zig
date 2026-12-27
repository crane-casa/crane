//! Attribute values as counted, interned per-Browser records (lane nd2
//! batch 2, A1; the integrator's decision of 2026-11-10 19:41 UTC, after
//! A1's first shape - value bytes packed in the element's attribute block -
//! was shown to dangle every value view when the block grew).
//!
//! An attribute's entry (dom.element_data) is {name id, value id}, 8 bytes,
//! and its value is ONE record its Browser shares among every attribute
//! that has that value now: the browsers' shape.
//!
//! - Blink: `Attribute` is a `QualifiedName name_` and an `AtomicString
//!   value_` (core/dom/attribute.h), and the parser makes every value an
//!   AtomicString whatever its length (html_token.h `GetValue()` ->
//!   literal_buffer.h `AsAtomicString()`), interned in the AtomicStringTable
//!   (platform/wtf/text/atomic_string_table.h: a HashSet of StringImpl* the
//!   string leaves when its last reference goes).
//! - WebKit: `Attribute` is a QualifiedName and an `AtomString m_value`
//!   (Source/WebCore/dom/Attribute.h:38-67), atomized at any length.
//! - Gecko: nsAttrValue atomizes ids, class lists, `lang`, `for`, `form`
//!   (Element::ParseAttribute, dom/base/Element.cpp) and, through
//!   ParseStringOrAtom, values of 1 to 12 characters
//!   (NS_ATTRVALUE_MAX_STRINGLENGTH_ATOM, nsAttrValue.h:99,
//!   nsAttrValue.cpp:1456-1466); any other value is a refcounted
//!   StringBuffer (nsAttrValue::SetTo, nsAttrValue.cpp:408), which a clone
//!   shares and which script's string can hand over without a copy.
//!
//! Every value is interned here, whatever its length: two of the three
//! browsers do (golden rule 2: the browsers differ and no newer spec is
//! involved, so the majority), and Gecko's limit does not carry over.
//! Gecko keeps a long value as a buffer it SHARES with the string it came
//! from - JS strings and the parser's are nsStringBuffers already - so an
//! atom would add a hash and a table entry to a copy it otherwise skips.
//! Crane copies every value it stores (V8's strings are not Crane's), so a
//! long value pays the copy anyway, and interning adds only the hash (one
//! pass over bytes just copied), an 8-byte record header, an 8-byte id slot
//! and one place of the table (8 bytes: its slot and half its hash) - while long
//! values repeat on the pages that matter: the class strings of
//! framework-built pages ("btn btn-primary ...": 17-28 distinct `class`
//! values in 2,011-3,010 on the React, Vue, Preact and jQuery pages,
//! tmp/redesign/nodedata/framework-pages.md table F and note 2) are mostly
//! longer than 12 bytes, and Gecko itself atomizes them as class lists.
//!
//! The rules are dom.element_name's (lane nd2 batch 1-fix): a record is
//! COUNTED - each attribute whose entry names it holds one reference, and a
//! holder that keeps a value across a point where script can run takes one
//! more for that span (`Hold`); the table is WEAK and the last release frees
//! the record at once, on the Browser's window agent's thread; the count is
//! checked for overflow and underflow in every build; records come from the
//! Browser's general allocator through its raw entry point (written in full
//! at once: review zig/report.md Z5), never the state arena. The empty value
//! is id 0 and has no record (Gecko stores "" without an allocation too).
//!
//! A value VIEW - the bytes a reader is handed - is the record's bytes:
//! stable while the record is counted, so a growth of the element's
//! attribute block (which moves ids, never bytes) cannot dangle it. A view
//! is valid until its attribute's value next changes or the attribute goes,
//! as it was when each value was its own allocation; a reader that only
//! reads within its own step borrows it, and a holder across a point where
//! script can run holds it (`Hold`).
//!
//! An id is the record's slot in a dense array (attribute_names.IdSlots),
//! reused from a free list; a Debug build stamps the slot's generation into
//! the id, so a stale id panics.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-attribute-value

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const infra = @import("infra");
const invariant = @import("invariant");
const hot = invariant.hot;
const attribute_names = @import("attribute_names.zig");
const element_name = @import("element_name.zig");
const PlaceTable = @import("place_table.zig").PlaceTable;
const CallText = @import("call_text.zig").CallText;
const Words = @import("call_text.zig").Words;

const debug_checks = builtin.mode == .debug;

/// An attribute value: 0 for the empty string, else a counted reference to
/// a record of its Browser's table.
///
/// Bits 30 and 31 are two facts of the value's bytes, so one record always
/// has one id and a class check reads them with no table load (lane nd2
/// batch 3): bit 31, the value is ONE token - not empty, no ASCII whitespace
/// - so its classes are itself (Blink's SpaceSplitString::Data::CreateVector
/// pushes the source atom itself when one token spans the string; WebKit's
/// TokenAtomStringInitializer reuses the key string the same way); bit 30,
/// it has no ASCII upper-case letter, so it is its own ASCII lowercase
/// (Blink's ContainsNoAsciiUpper, which SetClassFoldingCase checks before
/// folding). In a Debug build bits 22-29 are its slot's generation.
pub const ValueId = enum(u32) {
    empty = 0,
    /// A style attribute's value that CSSOM set and nobody has read: what its
    /// element's declaration block serializes to. Nothing counts it, and only
    /// dom.element_data's View meets it, which writes the text and puts its
    /// record's id in the entry for the first reader (`ElementData.writeOut`,
    /// GitHub #766).
    unwritten = 1 << 30,
    _,

    /// No value's, for a reader that says "none" in one word: past the last slot a table has (`limit`).
    pub const none: ValueId = @fromBackingInt(std.math.maxInt(u32));

    /// Whether it names a record: neither the empty value nor an unwritten
    /// one does, whose index bits are 0 (a record's are its slot + 1). One
    /// question for the two.
    pub inline fn hasRecord(self: ValueId) bool {
        return @backingInt(self) & index_mask != 0;
    }

    const one_token_bit: u32 = 1 << 31;
    const lowercase_bit: u32 = 1 << 30;
    const flag_bits: u32 = one_token_bit | lowercase_bit;
    const generation_shift = 22;
    const index_bits: u32 = if (debug_checks) generation_shift else 30;
    const index_mask: u32 = (@as(u32, 1) << index_bits) - 1;
    /// The slots a table may hold (slot + 1 must fit the index bits).
    pub const limit: usize = index_mask - 1;

    fn of(slot_index: u32, slot_generation: u8, flags: u32) ValueId {
        const stamp: u32 = if (debug_checks) @as(u32, slot_generation) << generation_shift else 0;
        return @fromBackingInt(@intCast(flags | stamp | (slot_index + 1)));
    }

    /// Its slot: the low bits less one. Subtracting before masking never
    /// borrows from the flags or the generation (slot + 1 is at least 1 and
    /// fits the index bits), and a caller that has ruled out .empty needs no
    /// underflow check.
    fn slot(self: ValueId) u32 {
        return (@backingInt(self) - 1) & index_mask;
    }

    fn generation(self: ValueId) u8 {
        return if (debug_checks) @truncate(@backingInt(self) >> generation_shift) else 0;
    }

    /// The value is one token: its classes are itself.
    pub fn isOneToken(self: ValueId) callconv(hot) bool {
        return @backingInt(self) & one_token_bit != 0;
    }

    /// The value has no ASCII upper-case letter (the empty value included).
    pub inline fn isLowercase(self: ValueId) bool {
        return self == .empty or @backingInt(self) & lowercase_bit != 0;
    }

    /// The two flags of `bytes`, at a record's creation: 16 bytes a step,
    /// as masks OR-ed together and reduced once (a byte-by-byte loop cost a
    /// new 300-B value ~4,300 instructions - the cost pair's matches-churn
    /// row, 2026-11-11; this is under one instruction a byte). A value
    /// under 16 bytes is read through a zero-padded copy (a zero byte is
    /// neither whitespace nor upper case), the last partial step through an
    /// overlapping load (OR-ing a byte twice changes nothing).
    ///
    /// Every load is inside `bytes`: under 16 bytes, only `bytes.len` bytes
    /// are copied (into `padded`, whose other bytes stay zero) and the copy is
    /// what is read; from 16 bytes on, each step reads `bytes[at..at + 16]`
    /// with `at + 16 <= bytes.len`, and the tail step `bytes[len - 16..len]`
    /// starts at `len - 16 >= 0` - both slices bounds-checked in safe builds
    /// (the bug-finding runner's, the tests'). The vectors are portable
    /// (@Vector: NEON on aarch64, SSE2 on x86-64); the unit test compares
    /// both against a byte-by-byte reading on each pool host.
    fn flagsOf(bytes: []const u8) u32 {
        const V = @Vector(16, u8);
        var whitespace: V = @splat(0);
        var upper: V = @splat(0);
        if (bytes.len < 16) {
            var padded: [16]u8 = @splat(0);
            @memcpy(padded[0..bytes.len], bytes);
            scan(padded, &whitespace, &upper);
        } else {
            var at: usize = 0;
            while (at + 16 <= bytes.len) : (at += 16) scan(bytes[at..][0..16].*, &whitespace, &upper);
            if (at != bytes.len) scan(bytes[bytes.len - 16 ..][0..16].*, &whitespace, &upper);
        }
        const one_token = bytes.len != 0 and @reduce(.Or, whitespace) == 0;
        const lowercase = @reduce(.Or, upper) == 0;
        return (if (one_token) one_token_bit else 0) | (if (lowercase) lowercase_bit else 0);
    }

    /// OR into the masks 0xFF for each of `chunk`'s bytes that is Infra's
    /// ASCII whitespace (SPACE, or 0x09-0x0D but VT 0x0B) or an ASCII upper
    /// case letter.
    inline fn scan(chunk: [16]u8, whitespace: *@Vector(16, u8), upper: *@Vector(16, u8)) void {
        const V = @Vector(16, u8);
        const v: V = chunk;
        const ones: V = @splat(0xFF);
        const zeros: V = @splat(0);
        const space = @select(u8, v == @as(V, @splat(' ')), ones, zeros);
        const controls = @select(u8, (v -% @as(V, @splat(0x09))) < @as(V, @splat(5)), ones, zeros);
        const vt = @select(u8, v == @as(V, @splat(0x0B)), ones, zeros);
        whitespace.* |= space | (controls & ~vt);
        upper.* |= @select(u8, (v -% @as(V, @splat('A'))) < @as(V, @splat(26)), ones, zeros);
    }
};

/// Infra's ASCII whitespace: TAB, LF, FF, CR, SPACE - not VT (lesson
/// spec-compliance-infra-ascii-whitespace-is-not-std-ascii-iswhitespace).
fn isAsciiWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0C;
}

/// The longest value a record holds: its length shares 32 bits with its
/// id's two flags. A longer one is error.OutOfMemory, as one past 4 GiB
/// was before.
pub const max_value_bytes: usize = (1 << 30) - 1;

/// One value: this 8-byte header, then its bytes, in one block. Its id and
/// hash are not kept: its place in the table has its slot and half its hash,
/// and the table hashes a record's bytes again only to take it out (a long
/// value's hash is one pass over them); 8 bytes a record less matter more - most values
/// are short (crane-layout.md: 20-54% of them 1-8 bytes), and a record of up
/// to 8 bytes fits malloc's 16-byte class.
pub const Value = extern struct {
    /// The attributes whose entries name it, and the holders that took one
    /// (`Hold`); or, once nobody has it, `parked_bit` and its place among the
    /// ones that wait (`Table.Parking`). Written only by its table, on its
    /// Browser's window agent's thread.
    references: u32,
    /// Its length in bytes (bits 0-29) and its id's two flags (bits 30-31,
    /// `ValueId`'s).
    len_and_flags: u32,

    comptime {
        std.debug.assert(@sizeOf(Value) == 8);
    }

    const parked_bit: u32 = 1 << 31;

    /// Whether nobody has it: it waits to be had again, or to be freed.
    pub inline fn isParked(self: *const Value) bool {
        return self.references >= parked_bit;
    }

    /// How many attributes and holders have it.
    pub fn count(self: *const Value) u32 {
        return if (self.isParked()) 0 else self.references;
    }

    inline fn retain(self: *Value) void {
        if (self.references >= parked_bit - 1) @panic("an attribute value record's count overflowed, or nobody has it");
        self.references += 1;
    }

    /// Its length in bytes.
    pub fn len(self: *const Value) callconv(hot) u32 {
        return self.len_and_flags & ~ValueId.flag_bits;
    }

    fn flags(self: *const Value) u32 {
        return self.len_and_flags & ValueId.flag_bits;
    }

    /// Whether a class read can give it a ClassNames: not when it is ONE
    /// token with no upper-case letter - its classes are itself and its
    /// fold is itself, so a list would hold nothing (`makeClassNames` is
    /// never asked for one). A plain attribute write (`el.id = 'x'`,
    /// `data-k`) then parks, revives and frees its record with no lookup of
    /// the lists (the cost pair's setter and set/get rows, 2026-11-11).
    inline fn mayHaveClassNames(self: *const Value) bool {
        return self.flags() != ValueId.flag_bits;
    }

    /// Its bytes, borrowed while it is counted.
    pub inline fn bytes(self: *const Value) []const u8 {
        const base: [*]const u8 = @ptrCast(self);
        return base[@sizeOf(Value)..][0..self.len()];
    }

    fn blockSize(self: *const Value) usize {
        return @sizeOf(Value) + self.len();
    }
};

/// What class reads make of a value, once: Blink's SpaceSplitString::Data
/// (core/dom/space_split_string.{h,cc}, one per AtomicString in a shared
/// map) and WebKit's SpaceSplitStringData (Source/WebCore/dom/
/// SpaceSplitString.{h,cpp}, one per AtomString in spaceSplitStringTable).
/// Here it is the value record's own: its table keeps it by the record's
/// slot (`Table.class_names`), makes it on the record's first class read -
/// the class selector, classList, getElementsByClassName - and frees it with
/// the record; a parked record keeps it, so a value that is had again comes
/// back with its tokens.
///
/// Its tokens are DOM's ordered set parser over the value (split on ASCII
/// whitespace, each token once, in first-seen order: Blink's CreateVector
/// with its HashSet past the second token), each a COUNTED reference to that
/// token's own record - the same table, as Blink's tokens are AtomicStrings
/// of the AtomicStringTable its values are. A one-token value has none
/// (`ValueId.isOneToken`: its token is itself). After a quirks-mode read it
/// also counts the record of the value ASCII-lowercased (Blink's
/// ElementData::SetClassFoldingCase, WebKit's ShouldFoldCase::Yes), whose
/// own tokens are the folded ones.
pub const ClassNames = extern struct {
    /// How many tokens follow.
    len: u32,
    /// The ASCII-lowercase value's record, counted; .empty until a
    /// quirks-mode read needs it (a value with no upper-case letter is its
    /// own).
    folded: ValueId,

    comptime {
        std.debug.assert(@sizeOf(ClassNames) == 8);
    }

    /// The tokens, each a counted one-token record.
    pub fn tokens(self: *const ClassNames) []const ValueId {
        const base: [*]const u8 = @ptrCast(self);
        const first: [*]const ValueId = @ptrCast(@alignCast(base + @sizeOf(ClassNames)));
        return first[0..self.len];
    }

    fn blockSize(len: usize) usize {
        return @sizeOf(ClassNames) + len * @sizeOf(ValueId);
    }
};

/// The hash the table finds a value by. A value of `Words.most` bytes or fewer - an id, a class token, an enumerated state:
/// most of them - is two words and one multiplication (`Words.hash`); the general function, which reads through a length's
/// every case and mixes twice, was 140 instructions of each look-up (lane sel667 round 7). A longer value is Wyhash's.
pub fn hashOf(bytes: []const u8) u64 {
    if (bytes.len > Words.most) return std.hash.Wyhash.hash(0, bytes);
    return Words.of(bytes.ptr, bytes.len).hash(bytes.len);
}

/// Whether two texts are the same bytes: short ones by their words. The general function is out of line and takes 45
/// instructions to compare two ids.
pub inline fn sameText(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    if (a.len > Words.most) return std.mem.eql(u8, a, b);
    return Words.of(a.ptr, a.len).same(.of(b.ptr, b.len));
}

/// A record's place in the table that finds it by its text (place_table.zig): the record's slot, beside the half of its
/// text's hash that the place is chosen by. A look-up reads one line of these where std's map had it read two - a byte a
/// place, then the slot - and reads a record only when the hashes are the same; and a table that grows, or that takes a key
/// out, reads no record at all.
const Place = extern struct {
    slot: u32,
    hash: u32,

    pub const free: Place = .{ .slot = std.math.maxInt(u32), .hash = 0 };

    pub inline fn isFree(self: Place) bool {
        return self.slot == free.slot;
    }

    pub inline fn home(self: Place) u32 {
        return self.hash;
    }
};

/// The half of `hashOf` the table keeps, by which a table that finds a value by its text chooses its place (this one, and
/// dom.tree_ordered_map's).
pub inline fn halfOf(hash: u64) u32 {
    return @truncate(hash);
}

/// What a look-up asks of a place: whether its record's text is the wanted one, `Words` for a
/// short one or its bytes. The record it found and its slot are its answer: they are read once.
fn Wanted(comptime Text: type) type {
    return struct {
        table: *const Table,
        hash: u32,
        length: usize,
        text: Text,
        found: *Found,

        /// The wanted text, `Words` for one that has them.
        inline fn of(table: *const Table, hash: u32, length: usize, text: Text, found: *Found) @This() {
            return .{ .table = table, .hash = hash, .length = length, .text = text, .found = found };
        }

        pub inline fn is(self: @This(), place: *const Place) bool {
            if (place.hash != self.hash) return false;
            const value = self.table.recordAt(place.slot);
            if (value.len() != self.length) return false;
            const bytes = value.bytes();
            if (!(if (Text == Words) self.text.same(.of(bytes.ptr, self.length)) else std.mem.eql(u8, bytes, self.text))) return false;
            self.found.* = .{ .slot = place.slot, .value = value };
            return true;
        }
    };
}

/// What a removal asks of a place: whether it is the slot's.
const IsSlot = struct {
    slot: u32,

    pub inline fn is(self: IsSlot, place: *const Place) bool {
        return place.slot == self.slot;
    }
};

const Found = struct { slot: u32, value: *Value };

/// A Browser's attribute values (its BrowserScope's `.attribute_values`
/// table, made on first use): one COUNTED record per distinct non-empty
/// value an attribute of the Browser has now. WEAK: a record's last release
/// removes it, frees it and frees its slot. Its window agent's thread only,
/// so no lock.
pub const Table = struct {
    allocator: std.mem.Allocator,
    /// Where each record is found by its text.
    records: Records = .{},
    ids: attribute_names.IdSlots(Value) = .{},
    /// The bytes of the records alive (headers included): a measurement.
    bytes_held: usize = 0,
    /// Its Browser's DOM memory (runtime.BrowserScope.dom_memory, what V8
    /// schedules its collections by), which counts every record and every
    /// ClassNames block from its making to its free, parked or not, each at
    /// runtime.gc.ExternalMemory.blockBytes of its block (lane vm1: an
    /// element with a 4 KB attribute was its State block alone to V8). A
    /// record is shared by every attribute with its value, so it is counted
    /// here, once, and no node's or tree's sum has it. Null for a table with
    /// no Browser (a unit test's): nothing is counted. Set once, by the
    /// scope's first value (`firstTable`).
    memory: ?*runtime.gc.ExternalMemory = null,
    /// The PARKED records: their last reference went, and they wait here,
    /// still in the map, for a value that comes back (oldest first). See
    /// `Parking`.
    parked: Parking = .{},
    /// Each record's ClassNames by its slot, made on its first class read
    /// (null: none yet). Grown on demand to the highest slot read; a freed
    /// record's goes with it.
    class_names: std.ArrayListUnmanaged(?*ClassNames) = .empty,
    /// The slots whose record a class selector's operand names (a compiled
    /// selector keeps the id with no count: `operandOf`). A set bit is
    /// cleared, and `operand_frees` moves, when that record is freed.
    operand_slots: std.DynamicBitSetUnmanaged = .{},
    /// How many records a class selector's operand named were freed: a
    /// selector's cached id is valid while this has not moved since it was
    /// read. 64 bits, never reset and never narrowed - a wrap would make a
    /// stale id look valid. Only those records move it, so the values a
    /// page churns (style, data-*, aria writes, freed at once past the
    /// cap of what may wait) leave every selector's ids valid.
    operand_frees: u64 = 0,
    /// The classes that SVG animations give elements (SVG Animations 2 2.6),
    /// each by the address of its element's data (dom.element_data), which
    /// does not move: what selectors match there in the place of the class
    /// attribute (GitHub #140). An entry goes with its element, or before.
    animated_classes: std.AutoHashMapUnmanaged(usize, ValueId) = .empty,
    animated_guard: infra.tombstones.TombstoneGuard = .{},
    /// Measurements: the passes class reads made over class values' bytes
    /// (a split, or a byte compare), and the ClassNames alive and their
    /// bytes.
    class_scans: usize = 0,
    class_lists: usize = 0,
    class_bytes: usize = 0,
    /// Debug: the records read by their slot (`recordAt`), for the tests
    /// that pin how many reads a step takes.
    slot_reads: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// Debug: the lookups of a slot's ClassNames (`classNamesAt`), for the
    /// tests that pin which steps look.
    class_names_reads: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// Debug: the look-ups of a value by its bytes (`find`), for the tests
    /// that bound how many a style update makes (GitHub #315).
    finds: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// Debug: the walks of the map an attribute's write makes - to find a
    /// value, to place a new one, to take one out - for the test that a new
    /// value takes one.
    map_walks: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// The records made and freed since the table began: a cached look-up's
    /// miss holds while none is made, its hit while none is freed
    /// (`findForStyle`). 64 bits, never reset and never narrowed.
    records_made: u64 = 0,
    records_freed: u64 = 0,
    /// The style engine's class-name look-ups of the update running now
    /// (`findForStyle`, GitHub #315): each selector class name is looked up
    /// once per update, not once per check. Keyed by the name's bytes'
    /// address - a selector's, alive and in place for the whole update (no
    /// script runs and no sheet changes inside one) - with the length kept
    /// to check. Live only between `beginStyleLookups` and the matching
    /// `endStyleLookups`; emptied at the outermost begin, its capacity kept.
    style_lookups: std.AutoHashMapUnmanaged(usize, StyleLookup) = .empty,
    style_lookup_depth: u32 = 0,

    const StyleLookup = struct {
        len: usize,
        /// The record found, or null: no record had these bytes.
        id: ?ValueId,
        /// `records_freed` for a hit, `records_made` for a miss, when found.
        stamp: u64,
    };

    const Records = PlaceTable(Place);

    /// Up to this many places an emptied table keeps its storage.
    const kept_places = 64;

    /// Where a record whose count reached zero waits, bounded, before it is
    /// freed (the integrator's ruling, 2026-11-10 21:41 UTC). A value an
    /// attribute cycles through - `el.id = i & 1 ? 'x' : 'y'`, a classList
    /// toggle, setAttribute over a handful of values - would otherwise go
    /// through a free, a map removal, a malloc and a map insert on every
    /// change (the cost pair measured +18-26% against main's dupe and free).
    /// Gecko is the precedent: an nsDynamicAtom whose count reaches zero
    /// stays in its table, and only past kAtomGCThreshold unused atoms (10,000;
    /// 20 in DEBUG) are they swept (xpcom/ds/nsAtom.h:177-193,
    /// nsAtomTable.cpp:547). Blink and WebKit free an AtomString at its last
    /// reference, at once. Crane takes Gecko's reuse and none of its sweep:
    /// at most `max_records` records and `max_bytes` bytes wait; a record of
    /// more than `max_record_bytes` never waits (a page cannot park
    /// megabytes); where there is no room the OLDEST is freed - one, synchronously,
    /// on the owning thread - and the table's end frees the rest. A record
    /// that waits is never counted: an intern that finds it takes it out.
    const Parking = struct {
        /// The records' slots, each linked to the next older and the next
        /// younger one, in a ring that the first entry closes: it is of no
        /// record, and stands between the youngest and the oldest. So one that
        /// comes or goes is linked in and out with no question where it stands,
        /// which an `el.id = 'x' / 'y'` toggle does at every write (GitHub #1834).
        /// A record knows its place here (`Value.references`), and an attribute
        /// that goes round 256 values pays what one with two of them does: one is
        /// the attribute's, and the others wait (GitHub #1125).
        entries: [1 + max_records]Entry = first,
        /// The first of the places that are free, linked by `younger`.
        left: At = 1,
        len: usize = 0,
        /// The parked records' bytes, headers included.
        bytes: usize = 0,

        pub const max_records = 255;
        pub const max_bytes = 16 * 1024;
        pub const max_record_bytes = 256;

        const Entry = struct { slot: u32, older: At, younger: At };

        /// An index into `entries`, which each is.
        const At = u8;

        comptime {
            std.debug.assert(1 + max_records == std.math.maxInt(At) + 1);
        }

        /// An empty ring, and every place free.
        const first: [1 + max_records]Entry = blk: {
            var out: [1 + max_records]Entry = undefined;
            for (&out, 0..) |*entry, i| entry.* = .{ .slot = 0, .older = 0, .younger = if (i == 0) 0 else @truncate(i + 1) };
            break :blk out;
        };

        fn oldest(self: *const Parking) At {
            return self.entries[0].younger;
        }

        /// The youngest from here on. The place it has.
        fn append(self: *Parking, slot: u32) callconv(hot) At {
            if (self.len >= max_records) @panic("the parked attribute values have no room");
            const at = self.left;
            const youngest = self.entries[0].older;
            self.left = self.entries[at].younger;
            self.entries[at] = .{ .slot = slot, .older = youngest, .younger = 0 };
            self.entries[youngest].younger = at;
            self.entries[0].older = at;
            self.len += 1;
            return at;
        }

        /// The record at `at` leaves; the others stay where they are. Its slot.
        fn remove(self: *Parking, at: At) callconv(hot) u32 {
            if (self.len == 0) @panic("a parked attribute value where none is");
            const entry = self.entries[at];
            self.entries[entry.older].younger = entry.younger;
            self.entries[entry.younger].older = entry.older;
            self.entries[at].younger = self.left;
            self.left = at;
            self.len -= 1;
            return entry.slot;
        }
    };

    pub fn init(allocator: std.mem.Allocator) Table {
        return .{ .allocator = allocator };
    }

    /// The class that selectors match on the element whose data (dom.
    /// element_data) is at `data`: `value` from now on, which an SVG animation
    /// gives. The table keeps a reference of its own, and lets go of the one
    /// it kept for the element before.
    pub fn animateClass(self: *Table, data: usize, value: ValueId) error{OutOfMemory}!void {
        const found = self.animated_classes.getPtr(data) orelse added: {
            self.animated_guard.beforeInsert(&self.animated_classes);
            const entry = try self.animated_classes.getOrPutValue(self.allocator, data, .empty);
            break :added entry.value_ptr;
        };
        const before = found.*;
        found.* = value;
        self.retain(value);
        self.release(before);
    }

    /// The class that `animateClass` gave the element whose data is at `data`.
    pub fn animatedClass(self: *const Table, data: usize) ValueId {
        return self.animated_classes.get(data) orelse invariant.fail(@src(), "an element's list says that its class is animated, and the table has none for it");
    }

    /// The element whose data is at `data` has its attribute's class again, or goes.
    pub fn stopAnimatingClass(self: *Table, data: usize) void {
        const entry = self.animated_classes.fetchRemove(data) orelse invariant.fail(@src(), "an element's animated class ends that never began");
        self.animated_guard.noteRemoval(&self.animated_classes);
        self.release(entry.value);
    }

    /// A block of `bytes` was made: the Browser's DOM memory has it.
    inline fn noteMade(self: *Table, bytes: usize) void {
        if (self.memory) |memory| memory.add(runtime.gc.ExternalMemory.blockBytes(bytes));
    }

    /// A block of `bytes` that `noteMade` counted is about to be freed.
    inline fn noteFreed(self: *Table, bytes: usize) void {
        if (self.memory) |memory| memory.sub(runtime.gc.ExternalMemory.blockBytes(bytes));
    }

    /// The table's end, with its Browser's scope: every record still in it
    /// (an engine-less test's element no teardown reached), the map, the
    /// slots.
    pub fn deinit(self: *Table) void {
        for (self.records.items()) |place| if (!place.isFree()) destroy(self.allocator, self.ids.get(place.slot));
        // Every record is gone: the lists' references with them.
        for (self.class_names.items) |names| if (names) |n| destroyClassNames(self.allocator, n);
        self.class_names.deinit(self.allocator);
        self.animated_classes.deinit(self.allocator);
        self.operand_slots.deinit(self.allocator);
        self.style_lookups.deinit(self.allocator);
        self.records.deinit(self.allocator);
        self.ids.deinit(self.allocator);
    }

    /// How many distinct values the table holds, the parked included.
    pub fn count(self: *const Table) usize {
        return self.records.count;
    }

    /// How many records an attribute or a holder counts now.
    pub fn liveCount(self: *const Table) usize {
        return self.records.count - self.parked.len;
    }

    /// The parked records and their bytes (headers included).
    pub fn parkedRecords(self: *const Table) usize {
        return self.parked.len;
    }

    pub fn parkedBytes(self: *const Table) usize {
        return self.parked.bytes;
    }

    /// The record `id` names, checked: a freed slot, or (Debug) a slot freed
    /// and reused since the id was handed out, panics.
    pub inline fn get(self: *const Table, id: ValueId) *const Value {
        const slot = id.slot();
        if (debug_checks and self.ids.generation(slot) != id.generation()) @panic("a stale attribute value id");
        return self.recordAt(slot);
    }

    /// Debug builds: whether `id` still names the record it was handed out
    /// for. A caller that compares an id it did not hold a reference for asks
    /// this: its slot reused, the id is another value's outside Debug.
    pub fn isCurrent(self: *const Table, id: ValueId) bool {
        const slot = id.slot();
        return self.ids.isLive(slot) and self.ids.generation(slot) == id.generation();
    }

    /// The record in `slot` (counted in Debug: `slot_reads`).
    inline fn recordAt(self: *const Table, slot: u32) *Value {
        if (debug_checks) @constCast(self).slot_reads += 1;
        return self.ids.get(slot);
    }

    /// The id of `bytes`' record, parked or counted, without a reference;
    /// null when there is none (and .empty for "").
    pub inline fn find(self: *const Table, bytes: []const u8) ?ValueId {
        const id = self.numberOf(bytes);
        return if (id == ValueId.none) null else id;
    }

    /// `find` for a value an attribute has, or a holder: a parked record is none's. A query compares the values of
    /// attributes with it to its end, and no attribute changes while it runs, so a value none has is no match. The id of
    /// a parked record would be no number to compare with: a class name the query asks for next may have that record
    /// freed, and the tokens of a value it reads are records made in the slots that come free.
    pub inline fn findCounted(self: *const Table, bytes: []const u8) ?ValueId {
        const id = self.numberOf(bytes);
        if (id == ValueId.none) return null;
        return if (id == .empty or !self.recordAt(id.slot()).isParked()) id else null;
    }

    /// `find`, with `.none` for no record: one word, the answer of a function
    /// that is not in line.
    pub noinline fn numberOf(self: *const Table, bytes: []const u8) ValueId {
        if (debug_checks) @constCast(self).finds += 1;
        if (bytes.len == 0) return .empty;
        if (bytes.len <= Words.most) return self.numberOfText(Words, .of(bytes.ptr, bytes.len), bytes.len, Words.of(bytes.ptr, bytes.len).hash(bytes.len));
        return self.numberOfText([]const u8, bytes, bytes.len, hashOf(bytes));
    }

    /// `find`, with the half of the text's hash that a table placed by a value's text is asked by (dom.tree_ordered_map): it is
    /// worked out once.
    pub noinline fn findHashed(self: *const Table, bytes: []const u8) Hashed {
        if (debug_checks) @constCast(self).finds += 1;
        const hash = hashOf(bytes);
        const id: ValueId = if (bytes.len == 0)
            .empty
        else if (bytes.len <= Words.most)
            self.numberOfText(Words, .of(bytes.ptr, bytes.len), bytes.len, hash)
        else
            self.numberOfText([]const u8, bytes, bytes.len, hash);
        return .{ .id = id, .half = halfOf(hash) };
    }

    /// A value's number, `.none` for no record, and half of its text's hash.
    pub const Hashed = extern struct { id: ValueId, half: u32 };

    /// `numberOf` in line, for the text `text` of `length` bytes whose hash is `hash`.
    inline fn numberOfText(self: *const Table, comptime Text: type, text: Text, length: usize, hash: u64) ValueId {
        var found: Found = undefined;
        const half = halfOf(hash);
        if (self.records.find(half, Wanted(Text).of(self, half, length, text, &found)) == null) return .none;
        return ValueId.of(found.slot, self.ids.generation(found.slot), found.value.flags());
    }

    /// `find` for a reader that asks for the same `bytes` again and again, and has in `kept` the id it was given last
    /// (.empty at first; never one of other bytes). The id counts nothing, so its record may be gone, and its slot another
    /// value's: the bytes in the slot decide, one compare, which no lapse of time or of a generation can make wrong.
    /// `.empty` for no record, as for "": the maps have no element under it.
    pub inline fn recall(self: *const Table, bytes: []const u8, kept: *ValueId) ValueId {
        if (kept.* != .empty) {
            const slot = kept.slot();
            if (self.ids.isLive(slot)) {
                const value = self.recordAt(slot);
                if (sameText(value.bytes(), bytes)) return ValueId.of(slot, self.ids.generation(slot), value.flags());
            }
        }
        const id = self.numberOf(bytes);
        if (id == ValueId.none) return .empty;
        kept.* = id;
        return id;
    }

    /// `recall` for a call's text, whose number is kept with it: in line for a short one, whose words the call has at hand.
    pub inline fn recallText(self: *const Table, text: *CallText) ValueId {
        if (text.len == 0 or text.len > Words.most) return self.recall(text.bytes(), &text.value);
        if (text.value != .empty) {
            const slot = text.value.slot();
            if (self.ids.isLive(slot)) {
                const value = self.recordAt(slot);
                if (text.is(value.bytes())) return ValueId.of(slot, self.ids.generation(slot), value.flags());
            }
        }
        if (debug_checks) @constCast(self).finds += 1;
        const id = self.numberOfText(Words, text.words, text.len, text.words.hash(text.len));
        if (id == ValueId.none) return .empty;
        text.value = id;
        return id;
    }

    /// The style engine's matching enters an update: its class-name
    /// look-ups are kept until the matching `endStyleLookups`
    /// (`findForStyle`). Updates nest by a count; the outermost begin
    /// empties the map, keeping its capacity, so no update allocates once
    /// the map has grown to the names a page's sheets check.
    pub fn beginStyleLookups(self: *Table) void {
        if (self.style_lookup_depth == 0) self.style_lookups.clearRetainingCapacity();
        self.style_lookup_depth += 1;
    }

    /// The end of the update `beginStyleLookups` began; the look-ups stop
    /// being kept when the outermost one ends.
    pub fn endStyleLookups(self: *Table) void {
        if (debug_checks and self.style_lookup_depth == 0) @panic("a style look-up update ended that never began");
        self.style_lookup_depth -|= 1;
    }

    /// `find` for a style rule's class name, `name` a compiled selector's
    /// bytes (GitHub #315): inside an update, looked up once and kept. A kept
    /// hit holds while no record has been freed since (its slot could hold
    /// another value now: an id carries no generation outside Debug); a
    /// kept miss holds while no record has been made since (an element's
    /// token list made in the update may make the name's record). Outside an
    /// update, or with no memory to keep it, the plain look-up.
    pub fn findForStyle(self: *Table, name: []const u8) ?ValueId {
        if (self.style_lookup_depth == 0) return self.find(name);
        const key = @intFromPtr(name.ptr);
        if (self.style_lookups.get(key)) |kept| if (kept.len == name.len) {
            if (kept.id) |id| {
                if (kept.stamp == self.records_freed) return id;
            } else if (kept.stamp == self.records_made) return null;
        };
        const found = self.find(name);
        self.style_lookups.put(self.allocator, key, .{
            .len = name.len,
            .id = found,
            .stamp = if (found != null) self.records_freed else self.records_made,
        }) catch {};
        return found;
    }

    /// `id`'s bytes.
    pub inline fn bytesOf(self: *const Table, id: ValueId) []const u8 {
        if (id == .empty) return "";
        return self.get(id).bytes();
    }

    /// A counted reference to the record of `bytes`, made the first time
    /// they are asked for; .empty for "". The caller keeps it until its
    /// `release`.
    pub inline fn intern(self: *Table, bytes: []const u8) error{OutOfMemory}!ValueId {
        const id = self.numberFor(bytes);
        return if (id == ValueId.none) error.OutOfMemory else id;
    }

    /// `intern`, with `.none` for no memory: one word, the answer of a
    /// function in a register. An error union is two, written to the
    /// caller's stack in parts and read back whole at once, which no store
    /// buffer forwards: a trace of `el.id = x` found the read waiting for
    /// its store (lane ins653).
    fn numberFor(self: *Table, bytes: []const u8) ValueId {
        if (bytes.len == 0) return .empty;
        if (bytes.len <= Words.most) {
            const words: Words = .of(bytes.ptr, bytes.len);
            return self.numberForText(Words, words, bytes, halfOf(words.hash(bytes.len)));
        }
        return self.numberForText([]const u8, bytes, bytes, halfOf(hashOf(bytes)));
    }

    /// `numberFor` for the text `text`, whose bytes are `bytes`.
    inline fn numberForText(self: *Table, comptime Text: type, text: Text, bytes: []const u8, hash: u32) ValueId {
        var found: Found = undefined;
        if (debug_checks) self.map_walks += 1;
        // One walk: it ends at the value's place, or at the one a new value takes.
        const place = self.records.findOrFree(self.allocator, hash, Wanted(Text).of(self, hash, bytes.len, text, &found)) catch return .none;
        // One read of the record - the compare's: its count and its id's flags.
        if (!place.isFree()) return self.takeAgain(found.slot, found.value);
        // The place stays free while the record is made: nothing in between asks the table.
        const slot = self.recordOf(bytes) catch return .none;
        place.* = .{ .slot = slot, .hash = hash };
        self.records.took(place);
        const value = self.ids.get(slot);
        self.bytes_held += value.blockSize();
        self.noteMade(value.blockSize());
        self.records_made +%= 1;
        return ValueId.of(slot, self.ids.generation(slot), value.flags());
    }

    /// `intern` of a text that is passed again and again, which has in `kept` the id it was given last, as `recall`'s
    /// readers have: the bytes in the slot decide, so an id whose slot went to another value is looked for again.
    pub inline fn internAgain(self: *Table, bytes: []const u8, kept: *ValueId) error{OutOfMemory}!ValueId {
        if (kept.* != .empty) {
            const slot = kept.slot();
            if (self.ids.isLive(slot)) {
                const value = self.ids.get(slot);
                if (sameText(value.bytes(), bytes)) return self.takeAgain(slot, value);
            }
        }
        const id = try self.intern(bytes);
        kept.* = id;
        return id;
    }

    /// One reference more to a value a look-up found.
    inline fn takeAgain(self: *Table, slot: u32, value: *Value) ValueId {
        // A parked record comes back, with its id.
        if (value.isParked()) self.unpark(slot, value);
        value.retain();
        return ValueId.of(slot, self.ids.generation(slot), value.flags());
    }

    /// A new record of `bytes`, with one reference, in a slot of its own; in no map yet.
    fn recordOf(self: *Table, bytes: []const u8) error{OutOfMemory}!u32 {
        const value = try create(self.allocator, bytes);
        errdefer destroy(self.allocator, value);
        return self.ids.take(self.allocator, value, ValueId.limit);
    }

    /// One more reference to `id` (none for .empty), checked for overflow in
    /// every build.
    pub fn retain(self: *Table, id: ValueId) void {
        if (id == .empty) return;
        const value: *Value = @constCast(self.get(id));
        value.retain();
    }

    /// `retain` for a caller that kept `id` without a reference (module `retainIf`).
    fn retainIf(self: *Table, id: ValueId, bytes: []const u8) bool {
        if (!self.isCurrent(id)) return false;
        const value = self.recordAt(id.slot());
        // `intern` takes a parked one out of those that wait.
        if (value.isParked() or !std.mem.eql(u8, value.bytes(), bytes)) return false;
        self.retain(id);
        return true;
    }

    /// Drop one reference to `id` (none for .empty); the last parks the
    /// record (`Parking`), or frees it now when it is too big to wait.
    pub fn release(self: *Table, id: ValueId) void {
        if (id == .empty) return;
        const value: *Value = @constCast(self.get(id));
        if (value.isParked()) @panic("an attribute value record released more often than it was kept");
        value.references -= 1;
        if (value.references != 0) return;
        self.park(id.slot(), value);
    }

    /// A record whose count reached zero: parked, or freed now when it is
    /// too big to wait. Where there is no room the oldest is freed first
    /// (`Parking`). A record's size here is its block and its ClassNames'
    /// (which it keeps while parked), so the bounds hold both.
    fn park(self: *Table, slot: u32, value: *Value) void {
        const size = self.parkedSize(slot, value);
        if (size > Parking.max_record_bytes) return self.free(slot, value);
        // A freed record's list releases its tokens, which can park (and
        // evict) in turn: the loop asks again each time round.
        while (self.parked.len == Parking.max_records or self.parked.bytes + size > Parking.max_bytes) {
            const oldest = self.parked.remove(self.parked.oldest());
            const evicted: *Value = self.recordAt(oldest);
            self.parked.bytes -= self.parkedSize(oldest, evicted);
            evicted.references = 0;
            self.free(oldest, evicted);
        }
        value.references = Value.parked_bit | self.parked.append(slot);
        self.parked.bytes += size;
    }

    /// What a parked record weighs: its block and its ClassNames. A parked
    /// record's ClassNames never change (only a counted record is read as
    /// classes: `classNames`), so parking and unparking agree.
    fn parkedSize(self: *const Table, slot: u32, value: *const Value) usize {
        if (!value.mayHaveClassNames()) return value.blockSize();
        const names = self.classNamesAt(slot) orelse return value.blockSize();
        return value.blockSize() + ClassNames.blockSize(names.len);
    }

    /// A parked record an intern found: nobody's still, and it waits no longer.
    fn unpark(self: *Table, slot: u32, value: *Value) void {
        if (self.parked.remove(@intCast(value.references - Value.parked_bit)) != slot) @panic("a parked attribute value record has another one's place");
        value.references = 0;
        self.parked.bytes -= self.parkedSize(slot, value);
    }

    /// Free a record with no reference: out of the map (which hashes its
    /// bytes to find its slot) first, then the slot, then the block - and
    /// then its ClassNames, whose tokens' releases may park or free other
    /// records, against a table that no longer has this one.
    fn free(self: *Table, slot: u32, value: *Value) void {
        if (debug_checks and value.references != 0) @panic("a counted attribute value record freed");
        const names = if (value.mayHaveClassNames()) self.takeClassNames(slot) else null;
        if (slot < self.operand_slots.bit_length and self.operand_slots.isSet(slot)) {
            // A class selector's cached id named this record: every such id
            // is stale from now on (`operand_frees`).
            self.operand_slots.unset(slot);
            self.operand_frees +%= 1;
        }
        if (debug_checks) self.map_walks += 1;
        const place = self.records.find(halfOf(hashOf(value.bytes())), IsSlot{ .slot = slot }) orelse @panic("a released attribute value record was not in its Browser's table");
        self.records.remove(place);
        self.ids.give(slot);
        self.records_freed +%= 1;
        self.bytes_held -= value.blockSize();
        self.noteFreed(value.blockSize());
        destroy(self.allocator, value);
        self.afterRemove();
        if (names) |n| self.releaseClassNames(n);
    }

    // ------------------------------------------------------------------
    // Class reads (lane nd2 batch 3)
    // ------------------------------------------------------------------

    /// `slot`'s ClassNames, if a class read made them.
    fn classNamesAt(self: *const Table, slot: u32) callconv(hot) ?*ClassNames {
        if (debug_checks) @constCast(self).class_names_reads += 1;
        if (slot >= self.class_names.items.len) return null;
        return self.class_names.items[slot];
    }

    /// Take `slot`'s ClassNames out of the table (its record is going).
    fn takeClassNames(self: *Table, slot: u32) ?*ClassNames {
        const names = self.classNamesAt(slot) orelse return null;
        self.class_names.items[slot] = null;
        self.class_lists -= 1;
        self.class_bytes -= ClassNames.blockSize(names.len);
        // Its free follows at once (`free`, the one caller).
        self.noteFreed(ClassNames.blockSize(names.len));
        return names;
    }

    /// Let go of a ClassNames' references and free it.
    fn releaseClassNames(self: *Table, names: *ClassNames) void {
        // The block is out of the table: the releases (which can free other
        // records and their lists) never reach it.
        for (names.tokens()) |token| self.release(token);
        self.release(names.folded);
        destroyClassNames(self.allocator, names);
    }

    /// The ClassNames of value `id` (a counted record), made on its first
    /// class read: Blink's SpaceSplitString::Data::Create, WebKit's
    /// SpaceSplitStringData::create - the value split once, whatever reads it
    /// after. In line: a class test of a value of several tokens reads its
    /// list on every element (lane sel667 round 5, GitHub #689).
    pub fn classNames(self: *Table, id: ValueId) callconv(hot) error{OutOfMemory}!*const ClassNames {
        if (self.classNamesAt(id.slot())) |names| return names;
        return self.makeClassNames(id);
    }

    /// DOM's ordered set parser over `id`'s bytes ("split on ASCII
    /// whitespace", then each token appended unless the set has it), every
    /// token interned. Interning never frees a record, so the bytes being
    /// split - the record's own - stay put throughout.
    noinline fn makeClassNames(self: *Table, id: ValueId) error{OutOfMemory}!*ClassNames {
        const slot = id.slot();
        const value = self.get(id);
        // Only a counted record is read as classes (an element's value, a
        // DOMTokenList's own): a parked record's size must not change.
        if (debug_checks and value.isParked()) @panic("a class read of a value no attribute holds");
        // Checked in every build: park, revive and free skip the lists of a
        // value that may have none (`Value.mayHaveClassNames`), so a list
        // made for one would outlive its record. Every caller asks only for
        // a value of several tokens or with an upper-case letter.
        if (!value.mayHaveClassNames()) @panic("a token list asked for a lowercase one-token value");
        if (slot >= self.class_names.items.len) try self.class_names.appendNTimes(self.allocator, null, slot + 1 - self.class_names.items.len);
        self.class_scans += 1;

        var tokens: std.ArrayListUnmanaged(ValueId) = .empty;
        defer tokens.deinit(self.allocator);
        errdefer for (tokens.items) |token| self.release(token);
        // Past `small_set` tokens a set finds the duplicates (Blink's
        // CreateVector keeps a HashSet once a second distinct token comes),
        // so a value of n tokens splits in O(n).
        const small_set = 8;
        var seen: std.AutoHashMapUnmanaged(ValueId, void) = .empty;
        defer seen.deinit(self.allocator);
        if (!id.isOneToken()) {
            var it = std.mem.tokenizeAny(u8, value.bytes(), " \t\n\r\x0C");
            while (it.next()) |text| {
                const token = try self.intern(text);
                const duplicate = if (tokens.items.len < small_set)
                    std.mem.indexOfScalar(ValueId, tokens.items, token) != null
                else blk: {
                    if (seen.count() == 0) for (tokens.items) |t| try seen.put(self.allocator, t, {});
                    break :blk (try seen.getOrPut(self.allocator, token)).found_existing;
                };
                if (duplicate) {
                    self.release(token);
                    continue;
                }
                tokens.append(self.allocator, token) catch |err| {
                    self.release(token);
                    return err;
                };
            }
        }
        const size = ClassNames.blockSize(tokens.items.len);
        const memory = self.allocator.rawAlloc(size, .of(ClassNames), @returnAddress()) orelse return error.OutOfMemory;
        const names: *ClassNames = @ptrCast(@alignCast(memory));
        names.* = .{ .len = @intCast(tokens.items.len), .folded = .empty };
        @memcpy(@constCast(names.tokens()), tokens.items);
        tokens.clearRetainingCapacity();
        self.class_names.items[slot] = names;
        self.class_lists += 1;
        self.class_bytes += size;
        self.noteMade(size);
        return names;
    }

    /// Whether value `id`'s classes include `token` - a one-token record's
    /// id (or .empty, which no class is). id == id: a one-token value is its
    /// own class, any other value's are its list's (Blink's
    /// Data::Contains, a scan of the vector).
    pub fn hasToken(self: *Table, id: ValueId, token: ValueId) error{OutOfMemory}!bool {
        // The same record: a class only if it is one token (a value of
        // several is no token of itself; .empty is none).
        if (id == token) return id.isOneToken();
        if (id.isOneToken() or id == .empty) return false;
        const names = try self.classNames(id);
        return std.mem.indexOfScalar(ValueId, names.tokens(), token) != null;
    }

    /// `hasToken` in a quirks-mode document: `folded_token` is the class
    /// name ASCII-lowercased (`operandOf(.., true)`), compared with the
    /// tokens of `id` ASCII-lowercased (`foldedOf`) - Blink's
    /// SetClassFoldingCase and CSSSelector::SetValue(value,
    /// match_lower_case), then the same identity compare.
    pub fn hasFoldedToken(self: *Table, id: ValueId, folded_token: ValueId) error{OutOfMemory}!bool {
        if (id == .empty) return false;
        return self.hasToken(try self.foldedOf(id), folded_token);
    }

    /// `hasFoldedToken` where `folded`, a document in quirks mode, else
    /// `hasToken`. Most classes are written in lower case, whose fold is
    /// themselves.
    pub inline fn hasClass(self: *Table, id: ValueId, token: ValueId, folded: bool) error{OutOfMemory}!bool {
        return self.hasToken(if (folded and !id.isLowercase()) try self.foldedOf(id) else id, token);
    }

    /// The record of `id`'s value ASCII-lowercased: itself when it has no
    /// upper-case letter, else made on the first quirks-mode read and
    /// counted by `id`'s ClassNames (Blink's ContainsNoAsciiUpper check,
    /// then ToAsciiLower).
    pub fn foldedOf(self: *Table, id: ValueId) error{OutOfMemory}!ValueId {
        if (id.isLowercase()) return id;
        const names: *ClassNames = @constCast(try self.classNames(id));
        if (names.folded != .empty) return names.folded;
        var buffer: [256]u8 = undefined;
        var scratch: std.heap.BufferFirstAllocator = .init(&buffer, self.allocator);
        const allocator = scratch.allocator();
        const bytes = self.get(id).bytes();
        const lower = try allocator.alloc(u8, bytes.len);
        defer allocator.free(lower);
        _ = std.ascii.lowerString(lower, bytes);
        // Interning never frees, so `names` stays this record's.
        names.folded = try self.intern(lower);
        return names.folded;
    }

    /// A class name's id for a check of many elements' tokens (a class
    /// selector's operand, getElementsByClassName's names), with NO count
    /// kept - .empty when the name can be no token (empty, or holding ASCII
    /// whitespace: Blink's token vector never holds such a name, so `.a\ b`
    /// matches no element), null when it cannot be kept as an id (too long
    /// to wait: compare bytes). `folded` (quirks mode): the name
    /// ASCII-lowercased.
    ///
    /// The record is made if it is missing and then released: parked when no
    /// attribute has it - so a token list made later finds this record and
    /// this id - and marked (`operand_slots`), so its free moves
    /// `operand_frees`. A caller keeps the id only while `operand_frees` has
    /// not moved; a caller that reads no other record's value in between
    /// (getElementsByClassName's refill) may use it at once.
    pub fn operandOf(self: *Table, name: []const u8, folded: bool) error{OutOfMemory}!?ValueId {
        if (name.len == 0) return .empty;
        const flags = ValueId.flagsOf(name);
        if (flags & ValueId.one_token_bit == 0) return .empty;
        // Past the cap of what may wait the record would be freed at its
        // release (room left for a ClassNames block a one-token record can
        // have: its folded record's link).
        if (@sizeOf(Value) + name.len + @sizeOf(ClassNames) > Parking.max_record_bytes) return null;
        var buffer: [Parking.max_record_bytes]u8 = undefined;
        const text = if (folded and flags & ValueId.lowercase_bit == 0) std.ascii.lowerString(buffer[0..name.len], name) else name;
        const id = try self.intern(text);
        const slot = id.slot();
        if (slot >= self.operand_slots.bit_length) {
            self.operand_slots.resize(self.allocator, @max(slot + 1, self.operand_slots.bit_length * 2), false) catch |err| {
                self.release(id);
                return err;
            };
        }
        self.operand_slots.set(slot);
        // Parked (a one-token record has no ClassNames, so it fits the
        // per-record cap checked above) or still counted elsewhere: it
        // stays until a free moves `operand_frees`.
        self.release(id);
        return id;
    }

    /// The table after a removal (dom.element_name.Table's rule: WTF's
    /// HashTable shrinks below a sixth full).
    fn afterRemove(self: *Table) void {
        const live = self.records.count;
        if (self.records.len <= kept_places) return;
        if (live == 0) return self.records.deinit(self.allocator);
        if (live * 6 < self.records.len) {
            // Half full; with no memory for it, it stays as it is.
            self.records.resize(self.allocator, std.math.ceilPowerOfTwoAssert(u32, @max(live * 2, Records.least))) catch {};
        }
    }
};

/// One record: header and bytes in one block, through the allocator's raw
/// entry point (written in full at once; Z5). Its one reference is the
/// caller's.
fn create(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!*Value {
    if (bytes.len > max_value_bytes) return error.OutOfMemory;
    const total = @sizeOf(Value) + bytes.len;
    const memory = allocator.rawAlloc(total, .of(Value), @returnAddress()) orelse return error.OutOfMemory;
    const value: *Value = @ptrCast(@alignCast(memory));
    value.* = .{ .references = 1, .len_and_flags = @as(u32, @intCast(bytes.len)) | ValueId.flagsOf(bytes) };
    const kept = memory[@sizeOf(Value)..total];
    // Most values are a few bytes, which take fewer instructions than the call that copies them.
    if (bytes.len <= Words.most) _ = Words.copy(kept.ptr, bytes.ptr, bytes.len) else @memcpy(kept, bytes);
    return value;
}

/// Free a record's block; Debug poisons it first (the raw entry point does
/// not), so a view read after its record went reads 0xAA.
fn destroy(allocator: std.mem.Allocator, value: *const Value) void {
    const block: [*]u8 = @ptrCast(@constCast(value));
    const memory = block[0..value.blockSize()];
    if (debug_checks) @memset(memory, 0xAA);
    allocator.rawFree(memory, .of(Value), @returnAddress());
}

/// Free a ClassNames block (its references let go already, or every record
/// gone with the table); Debug poisons it.
fn destroyClassNames(allocator: std.mem.Allocator, names: *ClassNames) void {
    const block: [*]u8 = @ptrCast(names);
    const memory = block[0..ClassNames.blockSize(names.len)];
    if (debug_checks) @memset(memory, 0xAA);
    allocator.rawFree(memory, .of(ClassNames), @returnAddress());
}

// ============================================================================
// A Browser's values, through its scope
// ============================================================================

/// A counted reference to `bytes` in `scope`'s table (.empty for ""), which
/// the caller keeps until its `release`.
pub inline fn intern(scope: *runtime.BrowserScope, bytes: []const u8) error{OutOfMemory}!ValueId {
    const id = numberFor(scope, bytes);
    return if (id == ValueId.none) error.OutOfMemory else id;
}

/// `intern`, with `.none` for no memory: `Table.numberFor`'s one word.
fn numberFor(scope: *runtime.BrowserScope, bytes: []const u8) ValueId {
    if (bytes.len == 0) return .empty;
    element_name.checkOwnerThread(scope);
    // Every attribute write's call, kept small enough to need no frame: the
    // table is made out of line (`firstTable`), so this is a load and a jump
    // to Table.numberFor. Batch 3's class reads gave the table's function
    // three more callers and the compiler stopped inlining it here; with the
    // table's making inlined too, each write paid two frames and two stack
    // checks (~35 instructions; the cost pair's setter row, 2026-11-11).
    // Forcing it inline here instead copied its body, and the copies' new
    // callers pushed the lookup and the unpark out of line in both.
    const table = scope.existingTable(.attribute_values, Table) orelse firstTable(scope) catch return .none;
    return table.numberFor(bytes);
}

/// `intern` of a text a script passes (dom.CallText), which keeps the number it had.
pub inline fn internText(scope: *runtime.BrowserScope, text: *@import("call_text.zig").CallText) error{OutOfMemory}!ValueId {
    if (text.len == 0) return .empty;
    element_name.checkOwnerThread(scope);
    const table = scope.existingTable(.attribute_values, Table) orelse try firstTable(scope);
    return table.internAgain(text.bytes(), &text.value);
}

/// `scope`'s values table, made on its first value: out of line, as it runs
/// once per Browser (`intern`).
noinline fn firstTable(scope: *runtime.BrowserScope) error{OutOfMemory}!*Table {
    const table = try scope.table(.attribute_values, Table);
    // Its records are the Browser's DOM memory from the first one.
    table.memory = &scope.dom_memory;
    return table;
}

/// One more reference to `id` in `scope`'s table.
pub fn retain(scope: *runtime.BrowserScope, id: ValueId) void {
    if (!id.hasRecord()) return;
    element_name.checkOwnerThread(scope);
    scope.existingTable(.attribute_values, Table).?.retain(id);
}

/// `retain` for a caller that kept `id` and no reference to it, so that its record may have been let
/// go of since: takes one only when the record `id` names still has a holder and is that of `bytes`.
/// False, and nothing taken, otherwise: the record is parked, or its slot is free or another
/// value's by now, which an id does not show outside Debug.
pub fn retainIf(scope: *runtime.BrowserScope, id: ValueId, bytes: []const u8) bool {
    if (id == .empty) return bytes.len == 0;
    element_name.checkOwnerThread(scope);
    const table = scope.existingTable(.attribute_values, Table) orelse return false;
    return table.retainIf(id, bytes);
}

/// Drop a reference `intern` or `retain` gave. After the scope's tables
/// ended (its end freed every record) it touches nothing.
pub fn release(scope: *runtime.BrowserScope, id: ValueId) void {
    if (!id.hasRecord()) return;
    const table = scope.existingTable(.attribute_values, Table) orelse return;
    element_name.checkOwnerThread(scope);
    table.release(id);
}

/// `scope`'s table, if it has made one: what a reader decodes ids with.
pub fn tableOf(scope: *runtime.BrowserScope) ?*const Table {
    return scope.existingTable(.attribute_values, Table);
}

/// `scope`'s table for a CLASS read (the class selector, classList,
/// getElementsByClassName), if it has made one - writable, because a class
/// read makes a value's ClassNames on its first read (`Table.classNames`)
/// and a class name's record (`Table.operandOf`): a cache Blink's and
/// WebKit's class reads fill the same way (SpaceSplitString::Data::Create
/// inserts into its shared map). Only on the Browser's window agent's
/// thread, as every table write.
pub fn classTable(scope: *runtime.BrowserScope) ?*Table {
    const table = scope.existingTable(.attribute_values, Table) orelse return null;
    element_name.checkOwnerThread(scope);
    return table;
}

/// The element whose data is at `data` has its attribute's class again, or
/// goes. After the scope's tables ended it touches nothing.
pub fn stopAnimatingClass(scope: *runtime.BrowserScope, data: usize) void {
    const table = classTable(scope) orelse return;
    table.stopAnimatingClass(data);
}

/// `id`'s bytes in `table` ("" for .empty; any other id needs the table its
/// element's Browser made).
pub inline fn bytesIn(table: ?*const Table, id: ValueId) []const u8 {
    if (!id.hasRecord()) {
        if (debug_checks and id == .unwritten) @panic("a style attribute's value read before it was written (element_data.View.entryAt)");
        return "";
    }
    return table.?.get(id).bytes();
}

/// A reference a holder takes on a value for a span in which script can
/// run (the change steps, an event dispatch): `const held = Hold.take(scope,
/// id); defer held.end();`. Its bytes stay valid until `end`, whatever the
/// script does to the attribute.
pub const Hold = struct {
    scope: *runtime.BrowserScope,
    id: ValueId,

    pub fn take(scope: *runtime.BrowserScope, id: ValueId) Hold {
        retain(scope, id);
        return .{ .scope = scope, .id = id };
    }

    /// The held bytes.
    pub fn bytes(self: Hold) []const u8 {
        return bytesIn(tableOf(self.scope), self.id);
    }

    pub fn end(self: Hold) void {
        release(self.scope, self.id);
    }
};

// ============================================================================
// Tests
// ============================================================================

/// Every parked record knows its place, the links go both ways, and the bytes
/// add up (the ruling's condition: no counted record is among them).
fn expectParkingSound(table: *const Table) !void {
    const parked = &table.parked;
    var bytes: usize = 0;
    var at = parked.oldest();
    try std.testing.expectEqual(@as(Table.Parking.At, 0), parked.entries[at].older);
    for (0..parked.len) |_| {
        const entry = parked.entries[at];
        const value = table.ids.get(entry.slot);
        try std.testing.expectEqual(Value.parked_bit | @as(u32, at), value.references);
        try std.testing.expectEqual(at, parked.entries[entry.younger].older);
        bytes += table.parkedSize(entry.slot, value);
        at = entry.younger;
    }
    try std.testing.expectEqual(@as(Table.Parking.At, 0), at);
    try std.testing.expectEqual(bytes, table.parkedBytes());
    try std.testing.expect(table.parkedRecords() <= Table.Parking.max_records);
    try std.testing.expect(table.parkedBytes() <= Table.Parking.max_bytes);
}

test "a value is interned once per Browser; its last release parks it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();

    try std.testing.expectEqual(ValueId.empty, try intern(&scope, ""));
    try std.testing.expect(tableOf(&scope) == null);

    const a = try intern(&scope, "btn btn-primary btn-large");
    try std.testing.expect(try intern(&scope, "btn btn-primary btn-large") == a);
    const table = tableOf(&scope).?;
    try std.testing.expectEqual(@as(u32, 2), table.get(a).references);
    try std.testing.expectEqualStrings("btn btn-primary btn-large", bytesIn(table, a));
    try std.testing.expectEqual(@as(usize, 8 + "btn btn-primary btn-large".len), table.bytes_held);
    // Case and length count.
    const b = try intern(&scope, "BTN btn-primary btn-large");
    try std.testing.expect(b != a);
    try std.testing.expectEqual(@as(usize, 2), table.liveCount());

    release(&scope, a);
    try std.testing.expectEqual(@as(usize, 2), table.liveCount());
    release(&scope, a);
    try std.testing.expectEqual(@as(usize, 1), table.liveCount());
    try std.testing.expectEqual(@as(usize, 1), table.parkedRecords());
    try expectParkingSound(table);
    release(&scope, b);
    try std.testing.expectEqual(@as(usize, 0), table.liveCount());
    try std.testing.expectEqual(@as(usize, 2), table.parkedRecords());
    release(&scope, .empty);
}

test "a parked record comes back with its id and a count of one, and waits no longer" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const x = try intern(&scope, "x");
    release(&scope, x);
    const table = tableOf(&scope).?;
    try std.testing.expectEqual(@as(usize, 1), table.parkedRecords());
    const again = try intern(&scope, "x");
    try std.testing.expectEqual(x, again);
    try std.testing.expectEqual(@as(u32, 1), table.get(again).references);
    try std.testing.expectEqual(@as(usize, 0), table.parkedRecords());
    try std.testing.expectEqual(@as(usize, 0), table.parkedBytes());
    try expectParkingSound(table);
    release(&scope, again);
}

test "a found value is read by its slot once: no second read for its id's flags or its count" {
    // The one read is the lookup's compare: the found path takes its count
    // and its id's flags from the record the compare read, not from its slot
    // again (a second read after eqlBytes reloads the slot array with its
    // checks: ~10 instructions an attribute write, the cost pair 2026-11-11).
    if (!debug_checks) return error.SkipZigTest;
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const first = try intern(&scope, "x");
    const table = (classTable(&scope)).?;
    // Counted: the found path of a value an attribute holds.
    var reads = table.slot_reads;
    const again = try table.intern("x");
    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(reads + 1, table.slot_reads);
    // Parked: the found path that takes it out of those that wait.
    table.release(again);
    table.release(first);
    reads = table.slot_reads;
    const back = try table.intern("x");
    try std.testing.expectEqual(first, back);
    try std.testing.expectEqual(reads + 1, table.slot_reads);
    table.release(back);
}

test "a value that is its own classes and its own fold never looks for a token list" {
    if (!debug_checks) return error.SkipZigTest;
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    // A token list made for another value first, so the lists' array is
    // longer than the slots below: a lookup would read it.
    const classes = try intern(&scope, "a b");
    defer release(&scope, classes);
    const table = classTable(&scope).?;
    _ = try table.classNames(classes);
    try std.testing.expect(table.class_names.items.len > 0);
    // el.id = 'x' / 'y': a release parks, an intern unparks - neither has a
    // list to weigh (a lowercase one-token value has none: `makeClassNames`).
    const x = try intern(&scope, "x");
    var reads = table.class_names_reads;
    release(&scope, x);
    const back = try intern(&scope, "x");
    try std.testing.expectEqual(x, back);
    release(&scope, back);
    try std.testing.expectEqual(reads, table.class_names_reads);
    // A value over the cap is freed at its release: no list to take.
    const long: [Table.Parking.max_record_bytes + 1]u8 = @splat('z');
    reads = table.class_names_reads;
    release(&scope, try intern(&scope, &long));
    try std.testing.expect(table.find(&long) == null);
    try std.testing.expectEqual(reads, table.class_names_reads);
    // Control: a value with an upper-case letter can have a list (its
    // folded record's), so it looks each time that it comes or goes.
    const upper = try intern(&scope, "X");
    reads = table.class_names_reads;
    release(&scope, upper);
    release(&scope, try intern(&scope, "X"));
    try std.testing.expect(table.class_names_reads > reads);
    try expectParkingSound(table);
}

test "a parked record leaves from anywhere, and the rest keep their order" {
    // Held against a list that does the same, as they grow to all that may wait and go down again.
    const Parked = struct { slot: u32, at: Table.Parking.At };
    var parked: Table.Parking = .{};
    var order: std.ArrayList(Parked) = .empty;
    defer order.deinit(std.testing.allocator);
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();
    var fullest: usize = 0;
    for (0..12_000) |step| {
        const more: u8 = if (step / 2_000 % 2 == 0) 8 else 2;
        if (order.items.len == 0 or order.items.len < Table.Parking.max_records and random.uintLessThan(u8, 10) < more) {
            const slot: u32 = @intCast(step);
            try order.append(std.testing.allocator, .{ .slot = slot, .at = parked.append(slot) });
        } else {
            const index = switch (random.uintLessThan(u8, 4)) {
                0 => 0,
                1 => order.items.len - 1,
                else => random.uintLessThan(usize, order.items.len),
            };
            const gone = order.orderedRemove(index);
            try std.testing.expectEqual(gone.slot, parked.remove(gone.at));
        }
        fullest = @max(fullest, order.items.len);
        try std.testing.expectEqual(order.items.len, parked.len);
        if (step % 16 != 0) continue;
        var at = parked.oldest();
        for (order.items) |expected| {
            try std.testing.expectEqual(expected.slot, parked.entries[at].slot);
            at = parked.entries[at].younger;
        }
    }
    try std.testing.expectEqual(Table.Parking.max_records, fullest);
}

test "a short value's hash is of every byte and of its length" {
    // Over every length the short form has, one more, and one changed byte at each place: all apart, in the low bits a map
    // of 4,096 places reads as well as in the whole.
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen.deinit(std.testing.allocator);
    var made: usize = 0;
    var buffer: [17]u8 = @splat('a');
    for (0..buffer.len + 1) |length| {
        try seen.put(std.testing.allocator, hashOf(buffer[0..length]), {});
        made += 1;
        for (0..length) |at| {
            defer buffer[at] = 'a';
            for ("bz\x00\xff") |byte| {
                buffer[at] = byte;
                try seen.put(std.testing.allocator, hashOf(buffer[0..length]), {});
                made += 1;
            }
        }
    }
    try std.testing.expectEqual(made, seen.count());
    // The names a page counts: 4,096 of them take about 2,589 of 4,096 places (1 - 1/e) when they are spread as at random.
    var taken: [4096]bool = @splat(false);
    var places: usize = 0;
    var text: [24]u8 = undefined;
    for (0..taken.len) |i| {
        const place = hashOf(try std.fmt.bufPrint(&text, "row-{d}", .{i})) % taken.len;
        places += @intFromBool(!taken[@intCast(place)]);
        taken[@intCast(place)] = true;
    }
    try std.testing.expect(places > 2450);
}

test "two texts are the same when their lengths and every byte of them are" {
    var a: [20]u8 = undefined;
    for (&a, 0..) |*byte, i| byte.* = @intCast('a' + i);
    var b = a;
    for (0..a.len + 1) |length| {
        try std.testing.expect(sameText(a[0..length], b[0..length]));
        for (0..a.len + 1) |other| if (other != length) try std.testing.expect(!sameText(a[0..length], b[0..other]));
        for (0..b.len) |at| {
            b[at] ^= 0x20;
            defer b[at] = a[at];
            try std.testing.expectEqual(at >= length, sameText(a[0..length], b[0..length]));
        }
    }
}

test "a new value is looked for and placed in one walk of the map" {
    // The look-up that misses ends at the slot the value then takes: a
    // second walk to it cost as much again, 160 of the 640 instructions of
    // `el.id = 'row-' + i` that made its value's record (lane sel667 round 7).
    if (!debug_checks) return error.SkipZigTest;
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const kept = try intern(&scope, "kept");
    defer release(&scope, kept);
    const table = classTable(&scope).?;
    var buffer: [24]u8 = undefined;
    // Past the table's growths, and past all that may wait: each made, parked
    // and, in the end, freed by one walk each.
    for (0..2 * Table.Parking.max_records) |i| {
        const walks = table.map_walks;
        const id = try intern(&scope, try std.fmt.bufPrint(&buffer, "row-{d}", .{i}));
        try std.testing.expectEqual(walks + 1, table.map_walks);
        release(&scope, id);
        try std.testing.expectEqual(walks + 1 + @intFromBool(i >= Table.Parking.max_records), table.map_walks);
    }
    try expectParkingSound(table);
}

test "where there is no room the oldest parked record is freed, and one from the middle may come back" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const kept = try intern(&scope, "kept");
    defer release(&scope, kept);
    const table = classTable(&scope).?;
    var buffer: [24]u8 = undefined;
    // Three times as many as wait after the first ones, so each place has had several.
    for (0..4 * Table.Parking.max_records) |i| release(&scope, try intern(&scope, try std.fmt.bufPrint(&buffer, "row-{d}", .{i})));
    try std.testing.expectEqual(Table.Parking.max_records, table.parkedRecords());
    // The newest of them are there, the ones before them gone.
    for (0..4 * Table.Parking.max_records) |i| {
        const there = table.find(try std.fmt.bufPrint(&buffer, "row-{d}", .{i})) != null;
        try std.testing.expectEqual(i >= 3 * Table.Parking.max_records, there);
    }
    // One from the middle comes back, and the rest still leave oldest first.
    const back = try intern(&scope, try std.fmt.bufPrint(&buffer, "row-{d}", .{3 * Table.Parking.max_records + 100}));
    defer release(&scope, back);
    try expectParkingSound(table);
    try std.testing.expectEqual(Table.Parking.max_records - 1, table.parkedRecords());
    for (0..2) |i| release(&scope, try intern(&scope, try std.fmt.bufPrint(&buffer, "new-{d}", .{i})));
    try std.testing.expect(table.find(try std.fmt.bufPrint(&buffer, "row-{d}", .{3 * Table.Parking.max_records})) == null);
    try std.testing.expect(table.find(try std.fmt.bufPrint(&buffer, "row-{d}", .{3 * Table.Parking.max_records + 1})) != null);
    try expectParkingSound(table);
}

test "a value there is no memory for leaves no place in the map" {
    // The place is found before the record is made, and stays free with none, whichever allocation failed.
    var failures: usize = 0;
    for (0..64) |fail_index| {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_index });
        var table = Table.init(failing.allocator());
        defer table.deinit();
        var buffer: [24]u8 = undefined;
        var held: usize = 0;
        for (0..40) |i| {
            const text = try std.fmt.bufPrint(&buffer, "row-{d}", .{i});
            _ = table.intern(text) catch {
                failures += 1;
                try std.testing.expectEqual(held, table.count());
                try std.testing.expect(table.find(text) == null);
                // Memory is back: the same value is made.
                failing.fail_index = std.math.maxInt(usize);
                _ = try table.intern(text);
            };
            held += 1;
            try std.testing.expectEqual(held, table.count());
            try std.testing.expectEqualStrings(text, table.bytesOf(table.find(text).?));
        }
    }
    try std.testing.expect(failures >= 40);
}

test "a value id's slot ignores its flags and generation" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    // Every flag combination: one token and lowercase, one token with an
    // upper-case letter, several tokens, several with an upper-case letter.
    const values = [_][]const u8{ "x", "X", "x y", "X y" };
    var ids: [values.len]ValueId = undefined;
    for (values, &ids) |text, *id| id.* = try intern(&scope, text);
    defer for (ids) |id| release(&scope, id);
    const table = tableOf(&scope).?;
    for (values, ids) |text, id| {
        try std.testing.expectEqualStrings(text, table.bytesOf(id));
        try std.testing.expectEqual(id, table.find(text).?);
    }
    try std.testing.expect(ids[0].isOneToken() and ids[0].isLowercase());
    try std.testing.expect(ids[1].isOneToken() and !ids[1].isLowercase());
    try std.testing.expect(!ids[2].isOneToken() and ids[2].isLowercase());
    try std.testing.expect(!ids[3].isOneToken() and !ids[3].isLowercase());
}

test "a million distinct values end at the table's size plus at most what may wait" {
    // The churn tests' allocator (tests/test_runner/poisoning.zig
    // ChurnAllocator: poisoned frees and the leak check, no stack traces):
    // std.testing.allocator's capture at every allocation and free made this
    // test 73 s on chat2 against 8 s on server1.
    var churn = @import("root").poisoning.ChurnAllocator.init("attribute_values: a million distinct values");
    errdefer churn.deinit() catch {};
    {
        var scope = runtime.BrowserScope.init(churn.allocator());
        defer scope.deinit();
        try millionDistinctValues(&scope);
    }
    try churn.deinit();
}

fn millionDistinctValues(scope: *runtime.BrowserScope) !void {
    const keep = try intern(scope, "kept");
    const table = tableOf(scope).?;
    const start = table.count();
    var buffer: [24]u8 = undefined;
    for (0..1_000_000) |i| release(scope, try intern(scope, try std.fmt.bufPrint(&buffer, "value {d}", .{i})));
    try std.testing.expect(table.count() <= start + Table.Parking.max_records);
    try std.testing.expectEqual(@as(usize, 1), table.liveCount());
    try std.testing.expect(table.ids.len() <= start + Table.Parking.max_records + 1);
    try expectParkingSound(table);
    release(scope, keep);
}

test "what waits is bounded by bytes, and a record over the per-record cap is freed at once" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var big: [Table.Parking.max_record_bytes]u8 = undefined;
    @memset(&big, 'b');
    const id = try intern(&scope, &big);
    const table = tableOf(&scope).?;
    release(&scope, id);
    // 8 + 256 bytes > the cap: freed, never parked.
    try std.testing.expectEqual(@as(usize, 0), table.count());
    try std.testing.expectEqual(@as(usize, 0), table.parkedRecords());
    // 200-byte values: the 16 KiB bound parks 78 of them, not 256.
    var value: [200]u8 = undefined;
    for (0..300) |i| {
        @memset(&value, 'a' + @as(u8, @intCast(i % 26)));
        value[0] = @intCast(i & 0xFF);
        value[1] = @intCast(i >> 8);
        release(&scope, try intern(&scope, &value));
    }
    try std.testing.expectEqual(@as(usize, Table.Parking.max_bytes / 208), table.parkedRecords());
    try expectParkingSound(table);
}

test "a hold keeps a value's bytes across the release of its attribute's reference" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const id = try intern(&scope, "old");
    const held = Hold.take(&scope, id);
    release(&scope, id);
    try std.testing.expectEqualStrings("old", held.bytes());
    held.end();
    try std.testing.expectEqual(@as(usize, 0), tableOf(&scope).?.liveCount());
}

test "values that come and go keep ids dense and the table small" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var live: [64]ValueId = undefined;
    var buffer: [24]u8 = undefined;
    for (&live, 0..) |*slot, i| slot.* = try intern(&scope, try std.fmt.bufPrint(&buffer, "v{d}", .{i}));
    const table = tableOf(&scope).?;
    for (64..50_064) |i| {
        const at = i % live.len;
        release(&scope, live[at]);
        live[at] = try intern(&scope, try std.fmt.bufPrint(&buffer, "v{d}", .{i}));
        if (i % 1000 == 0 and !table.records.isSound()) return error.AValueIsOutOfPlace;
    }
    // The live values and, at most, the ones that wait.
    try std.testing.expect(table.ids.len() <= 64 + Table.Parking.max_records + 1);
    try std.testing.expect(table.records.len <= 512);
    for (live) |id| release(&scope, id);
    try std.testing.expectEqual(@as(usize, 0), table.liveCount());
    try expectParkingSound(table);
}

// ----------------------------------------------------------------------------
// Class reads (lane nd2 batch 3)
// ----------------------------------------------------------------------------

/// The live ClassNames bytes add up, and the counters agree with the slots.
fn expectClassNamesSound(table: *const Table) !void {
    var lists: usize = 0;
    var bytes: usize = 0;
    for (table.class_names.items, 0..) |names, slot| {
        const n = names orelse continue;
        try std.testing.expect(table.ids.isLive(@intCast(slot)));
        for (n.tokens()) |token| {
            try std.testing.expect(token.isOneToken());
            try std.testing.expect(table.get(token).references > 0);
        }
        lists += 1;
        bytes += ClassNames.blockSize(n.len);
    }
    try std.testing.expectEqual(lists, table.class_lists);
    try std.testing.expectEqual(bytes, table.class_bytes);
}

test "a value's id says whether it is one token and whether it has an upper-case letter" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const cases = [_]struct { []const u8, bool, bool }{
        .{ "card", true, true },
        .{ "Card", true, false },
        .{ "a b", false, true },
        .{ " a", false, true },
        .{ "a\x0Bb", true, true }, // VT is no ASCII whitespace
        .{ "a\x0Cb", false, true },
        .{ "\t", false, true },
        .{ "\u{C9}cole", true, true }, // only ASCII letters are upper case here
    };
    for (cases) |case| {
        const id = try intern(&scope, case[0]);
        defer release(&scope, id);
        try std.testing.expectEqual(case[1], id.isOneToken());
        try std.testing.expectEqual(case[2], id.isLowercase());
        try std.testing.expectEqualStrings(case[0], tableOf(&scope).?.bytesOf(id));
        // The same record, the same id, flags and all.
        try std.testing.expectEqual(id, tableOf(&scope).?.find(case[0]).?);
    }
    try std.testing.expect(ValueId.empty.isLowercase());
    try std.testing.expect(!ValueId.empty.isOneToken());
}

test "a value's flags agree with a byte-by-byte reading at every length and position, VT and the tail included" {
    const specials = [_]u8{ ' ', '\t', '\n', 0x0B, 0x0C, '\r', 'A', 'Z', '@', '[', 0x08, 0x0E, 0x00, 0xC9 };
    var buffer: [70]u8 = undefined;
    for (0..buffer.len + 1) |len| {
        @memset(buffer[0..len], 'q');
        try std.testing.expectEqual(reference(buffer[0..len]), ValueId.flagsOf(buffer[0..len]));
        for (0..len) |at| for (specials) |c| {
            @memset(buffer[0..len], 'q');
            buffer[at] = c;
            try std.testing.expectEqual(reference(buffer[0..len]), ValueId.flagsOf(buffer[0..len]));
        };
    }
}

/// The flags by the definition: Infra's ASCII whitespace, ASCII upper case.
fn reference(bytes: []const u8) u32 {
    var one_token = bytes.len != 0;
    var lowercase = true;
    for (bytes) |c| {
        if (isAsciiWhitespace(c)) one_token = false;
        if (c >= 'A' and c <= 'Z') lowercase = false;
    }
    return (if (one_token) ValueId.one_token_bit else 0) | (if (lowercase) ValueId.lowercase_bit else 0);
}

test "a value is split once by DOM's ordered set parser; its tokens are counted records, let go with it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const id = try intern(&scope, " b\ta b\n\x0Cc\r a ");
    const table = (classTable(&scope)).?;
    const names = try table.classNames(id);
    try std.testing.expectEqual(@as(usize, 3), names.tokens().len);
    for (names.tokens(), [_][]const u8{ "b", "a", "c" }) |token, want| try std.testing.expectEqualStrings(want, table.bytesOf(token));
    try std.testing.expectEqual(@as(usize, 1), table.class_scans);
    // Read again: the same block, no new pass.
    try std.testing.expectEqual(names, try table.classNames(id));
    try std.testing.expectEqual(@as(usize, 1), table.class_scans);
    try std.testing.expect(try table.hasToken(id, table.find("a").?));
    try std.testing.expect(!try table.hasToken(id, table.find(" b\ta b\n\x0Cc\r a ").?));
    try std.testing.expect(!try table.hasToken(id, .empty));
    // The value and its three tokens are counted.
    try std.testing.expectEqual(@as(usize, 4), table.liveCount());
    try expectClassNamesSound(table);
    // Its last release parks it with its list; the tokens stay counted.
    release(&scope, id);
    try std.testing.expectEqual(@as(usize, 3), table.liveCount());
    try std.testing.expectEqual(@as(usize, 1), table.class_lists);
    try expectParkingSound(table);
    try expectClassNamesSound(table);
}

test "a value of only whitespace has no tokens; a one-token value is its own" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const blank = try intern(&scope, " \t ");
    defer release(&scope, blank);
    const one = try intern(&scope, "solo");
    defer release(&scope, one);
    const table = (classTable(&scope)).?;
    try std.testing.expectEqual(@as(usize, 0), (try table.classNames(blank)).tokens().len);
    try std.testing.expect(try table.hasToken(one, one));
    try std.testing.expect(!try table.hasToken(blank, one));
    // A one-token value needs no list for an identical-to read.
    try std.testing.expectEqual(@as(usize, 1), table.class_lists);
}

test "quirks reads: the folded record is made once, counted by the value's list" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const id = try intern(&scope, "Foo BAR baz");
    const table = (classTable(&scope)).?;
    const foo = (try table.operandOf("FOO", true)).?;
    try std.testing.expectEqualStrings("foo", table.bytesOf(foo));
    try std.testing.expect(try table.hasFoldedToken(id, foo));
    try std.testing.expect(try table.hasFoldedToken(id, (try table.operandOf("bar", true)).?));
    try std.testing.expect(!try table.hasToken(id, (try table.operandOf("foo", false)).?));
    const folded = try table.foldedOf(id);
    try std.testing.expectEqualStrings("foo bar baz", table.bytesOf(folded));
    try std.testing.expectEqual(folded, try table.foldedOf(id));
    // A lowercase value is its own fold.
    try std.testing.expectEqual(folded, try table.foldedOf(folded));
    try expectClassNamesSound(table);
    release(&scope, id);
    try expectParkingSound(table);
}

test "a class name with whitespace is no operand; one too long to park is compared as bytes" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const keep = try intern(&scope, "x");
    defer release(&scope, keep);
    const table = (classTable(&scope)).?;
    try std.testing.expectEqual(ValueId.empty, (try table.operandOf("a b", false)).?);
    try std.testing.expectEqual(ValueId.empty, (try table.operandOf("", false)).?);
    var long: [Table.Parking.max_record_bytes]u8 = undefined;
    @memset(&long, 'q');
    try std.testing.expect((try table.operandOf(&long, false)) == null);
    // A short name's record stays (parked) after the call.
    const id = (try table.operandOf("short", false)).?;
    try std.testing.expectEqual(id, table.find("short").?);
}

test "freeing a record an operand names moves operand_frees; freeing any other does not" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const keep = try intern(&scope, "x");
    defer release(&scope, keep);
    const table = (classTable(&scope)).?;
    const name = (try table.operandOf("named", false)).?;
    _ = name;
    // A long value freed at its release is no operand.
    var long: [400]u8 = undefined;
    @memset(&long, 'L');
    release(&scope, try intern(&scope, &long));
    try std.testing.expectEqual(@as(u64, 0), table.operand_frees);
    // As many as it takes until "named" is freed.
    var buffer: [24]u8 = undefined;
    var i: usize = 0;
    while (table.find("named") != null) : (i += 1) release(&scope, try intern(&scope, try std.fmt.bufPrint(&buffer, "v{d}", .{i})));
    try std.testing.expectEqual(@as(u64, 1), table.operand_frees);
    try expectParkingSound(table);
}

test "a value of 20,000 tokens, most of them repeats, splits into its distinct tokens" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var text: std.ArrayListUnmanaged(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    for (0..20_000) |i| {
        var buffer: [16]u8 = undefined;
        try text.appendSlice(std.testing.allocator, try std.fmt.bufPrint(&buffer, "t{d} ", .{i % 500}));
    }
    const id = try intern(&scope, text.items);
    defer release(&scope, id);
    const table = (classTable(&scope)).?;
    const names = try table.classNames(id);
    try std.testing.expectEqual(@as(usize, 500), names.tokens().len);
    try std.testing.expectEqualStrings("t499", table.bytesOf(names.tokens()[499]));
    try expectClassNamesSound(table);
}

test "a freed record's list lets its tokens go, and a cascade among those that wait keeps them sound" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const table = blk: {
        const k = try intern(&scope, "k");
        release(&scope, k);
        break :blk (classTable(&scope)).?;
    };
    // 300 parked values, each with a list of four tokens of its own.
    var buffer: [64]u8 = undefined;
    for (0..300) |i| {
        const id = try intern(&scope, try std.fmt.bufPrint(&buffer, "a{d} b{d} c{d} d{d}", .{ i, i, i, i }));
        _ = try table.classNames(id);
        release(&scope, id);
        try expectParkingSound(table);
    }
    try expectClassNamesSound(table);
    try std.testing.expect(table.parkedRecords() <= Table.Parking.max_records);
}

// GitHub #315: the style engine's class-name look-ups kept for one update
// (`Table.findForStyle`). A selector's class name is the key, by its bytes'
// address: these tests keep each name in a buffer of their own, as a
// compiled selector does.

test "a style update keeps a miss until a record is made: an element's token list made mid-update makes the name found" {
    var table = Table.init(std.testing.allocator);
    defer table.deinit();
    const selector_name: [1]u8 = "x".*;
    table.beginStyleLookups();
    defer table.endStyleLookups();
    // No element has `x` yet: a miss, kept - the second look-up reads no
    // table.
    try std.testing.expect(table.findForStyle(&selector_name) == null);
    const after_first = table.finds;
    try std.testing.expect(table.findForStyle(&selector_name) == null);
    try std.testing.expectEqual(after_first, table.finds);
    // An element's value made and split in the same update: its token `x`
    // is a record now, so the kept miss no longer holds.
    const value = try table.intern("x y");
    defer table.release(value);
    _ = try table.classNames(value);
    const found = table.findForStyle(&selector_name) orelse return error.TestUnexpectedResult;
    try std.testing.expect(try table.hasToken(value, found));
}

test "a style update's kept hit holds no longer than its record: freed and its slot reused, the old name finds nothing" {
    var table = Table.init(std.testing.allocator);
    defer table.deinit();
    // Forced: a value past the cap of what may wait is freed at its last
    // release, not parked (`release`, `Table.Parking.max_record_bytes`), and the
    // next record takes the slot it freed (IdSlots' free list), so a kept id
    // would name another value - in a release build, with no generation in
    // the id, the very same id.
    var old_name: [Table.Parking.max_record_bytes + 40]u8 = undefined;
    @memset(&old_name, 'o');
    var new_name: [Table.Parking.max_record_bytes + 40]u8 = undefined;
    @memset(&new_name, 'n');
    table.beginStyleLookups();
    defer table.endStyleLookups();
    const old = try table.intern(&old_name);
    const kept = table.findForStyle(&old_name) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(old, kept);
    table.release(old);
    try std.testing.expectEqual(@as(usize, 0), table.parkedRecords());
    const reused = try table.intern(&new_name);
    defer table.release(reused);
    try std.testing.expectEqual(old.slot(), reused.slot());
    // The old name has no record now: the kept hit is not used.
    try std.testing.expect(table.findForStyle(&old_name) == null);
    try std.testing.expect(!(try table.hasToken(reused, table.findForStyle(&old_name) orelse .empty)));
}

test "style look-ups nest by a count: an inner update's end keeps the outer's look-ups, the outermost begin empties them" {
    var table = Table.init(std.testing.allocator);
    defer table.deinit();
    const selector_name: [1]u8 = "z".*;
    table.beginStyleLookups();
    _ = table.findForStyle(&selector_name);
    table.beginStyleLookups();
    table.endStyleLookups();
    // Still the outer update: the kept miss is read, no table look-up.
    const finds = table.finds;
    _ = table.findForStyle(&selector_name);
    try std.testing.expectEqual(finds, table.finds);
    table.endStyleLookups();
    // Outside an update: the plain look-up every time.
    _ = table.findForStyle(&selector_name);
    try std.testing.expectEqual(finds + 1, table.finds);
    try std.testing.expectEqual(@as(u32, 0), table.style_lookup_depth);
}
