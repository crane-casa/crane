//! Per-rule reuse of selector matching between the elements of a document
//! (lane sel667, GitHub #667, [rulings sel667-23, -27]).
//!
//! Most elements of a page repeat an earlier element's match inputs: the
//! same name, class and attributes under the same ancestors. Their PATH is
//! interned here: an element's parent's path, its name record (namespace
//! included), and what the selectors of the active sheets can tell of its
//! attributes (`Mentions`), in the attributes' order: which of those that a
//! selector names it has, which of its classes a selector names, its ID where
//! one names that, and the value of an attribute whose value many ask for,
//! `lang`'s where one asks for a language. Two elements of one path answer
//! every type, class, ID, attribute, :root, :link, :lang(), :is(), :where()
//! and :not() the same way, on themselves and on their ancestors - but for a
//! value that few selectors ask for.
//!
//! The first element of a path records, for each candidate rule, whether it
//! matched and whether its match read anything but the path
//! (`StateReads.beyond_path`: an allowlist - a sibling combinator, a
//! position, :has(), an element state, any pseudo-class not named above, a
//! value that is not the path's). Later ones take the answers of the rules
//! that read only the path, and match the others again. To record costs a
//! twentieth of the match; the second recorded, before, and of a news site's
//! 1,343 elements 733 were matched in full where 443 are.
//!
//! What is left out of a path is what keeps the elements of real pages apart
//! (GitHub #1086): the links of one list have an address each, a table's rows
//! an ID, its cells a width, an icon's shapes a fill, and a word of a class
//! attribute is a script's. With their attributes whole, 3,272 of the 5,404
//! elements of a web reference were matched in full, and 2,405 of an
//! encyclopedia's 3,971; so 446 and 818 are.
//!
//! What a match leaves behind - the state reads of the cached style, the
//! structure and :has() marks the invalidation reads - is written only by
//! reads that also set `beyond_path`. So a rule that leaves a mark is never
//! answered from here: it is matched again, and marks what it always did.
//! Debug builds match every such element in full too, and fail on another
//! rule, source, generated pseudo-element, state read or a mark the replay
//! did not leave (engine.zig `checkReplayed`).
//!
//! The answers stand for as long as the rules do: for the next walk too, for a
//! read of one element by itself, and for an element that comes to the page
//! later, like the ones before it (`Memo`). A menu that opens, a row that is
//! put into a list or a theme that is changed back are matched by what is there.
//!
//! A walk whose elements repeat no path pays for the paths and takes
//! nothing. So the search is a trial: `trial_paths` new paths with less than
//! one repeat in `elements_per_repeat` elements end it for `first_pause`
//! elements, twice as many each time (`Memo.judge`). A page whose repeats
//! begin late - a table below a long navigation - loses at most the pause
//! they began in.
//!
//! An element of a shadow tree has its path below its tree's, which stands for
//! the sheets that the tree has (`Memo.treePath`): two components of one kind have
//! the same rules, whoever holds them, and nothing that is above a tree is seen
//! by a selector of its sheets but the host, and the language that comes from
//! there: a match that reads either has read more than its path. Rules of other
//! trees - `:host` ones for a host, `::slotted()` and `::part()` - say what they
//! say of one element, and are matched for each after the answers it takes
//! (engine.zig `matchFromOtherTrees`). (GitHub #1241.)
//!
//! Prior art, read for the design: Stylo's style sharing cache
//! (style/sharing/mod.rs `test_candidate`) shares a whole style between
//! elements its checks and its "revalidation selectors" - chosen by selector
//! shape - call alike. WebKit removed Style::SharingResolver in 2025
//! (99a41c6adea1: sharing whole styles rarely applied to current pages and
//! broke as features were added); Blink its SharedStyleFinder in 2017. Here
//! the match itself says what it read, and one rule that reads more costs
//! one match, not the sharing.
const std = @import("std");
const builtin = @import("builtin");
const css = @import("css");
const element_data = @import("../element_data.zig");
const element_name = @import("../element_name.zig");
const attribute_names = @import("../attribute_names.zig");
const attribute_values = @import("../attribute_values.zig");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const sheet_mod = @import("sheet.zig");
const Allocator = std.mem.Allocator;
const Matched = css.cascade.Matched;
const NameId = attribute_names.NameId;
const ValueId = attribute_values.ValueId;

/// An interned path; `untracked` for an element no path stands for.
pub const Path = u32;
pub const unknown: Path = 0;
/// The document node's.
pub const document_path: Path = 1;
pub const untracked: Path = std.math.maxInt(Path);
const first_entry: Path = 2;
/// The shadow trees' (`Memo.treePath`): no element has one of these.
const first_tree: Path = 1 << 31;

const id_name = attribute_names.comptimeLocalId("id");
const class_name = attribute_names.comptimeLocalId("class");

/// The elements a walk resolves before it starts interning: a read of a few
/// elements makes no table.
pub const start_after = 8;

/// The rules that are matched for a path, on the average, where the reads of a
/// few elements look for theirs (`Memo.paysForOne`): each needs the paths of all
/// that is above it, some 150 instructions an ancestor. The user agent's sheet
/// alone gives an element eight, most of them told by a look at its attributes;
/// a public page's give it twenty and more.
const rules_for_one = 16;

/// A trial: the new paths that end it, the elements for each of which it
/// must have found one repeat to go on, and the elements the walk then does
/// without, after the first trial that did not pay. Of nine saved pages
/// (636 to 15,990 elements) the walk keeps every repeat of seven, 99% and
/// 83% of the other two, and looks at one element in five of a page whose
/// elements are all distinct.
const trial_paths = 128;
const elements_per_repeat = 16;
const first_pause = 128;

/// A rule to match again for every element of the path: the `at`th of the
/// path's matched declarations when it matches.
pub const Retest = struct {
    at: u32,
    /// Bucket coverage proved its subject compound (sheet.Cover).
    covered: bool,
    contents: *const sheet_mod.Contents,
    rule: *const sheet_mod.RuleData,
};

/// One rule for ::before, ::after or ::marker (engine.generatedIn).
pub const GeneratedStep = struct {
    rule: *const sheet_mod.RuleData,
    retest: bool,
};

const State = enum(u8) {
    /// No element of it was matched yet: it was made for a descendant's.
    unseen,
    /// Its answers are recorded.
    recorded,
    /// The answer of one of its rules is its scoping roots': always matched in full.
    refused,
};

/// What to do with an element of a path.
pub const Mode = enum { record, replay };

/// The kinds of declarations that an element's attributes give between the
/// rules of the user agent's sheets and the author's - presentational hints
/// that are algorithms and not rules - as far as its name says: each element
/// adds its own to the answers it takes (engine.replayMatched), as it does those
/// of its style attribute, which stand after every rule.
pub const HintKinds = packed struct(u8) {
    background: bool = false,
    font: bool = false,
    dimension: bool = false,
    list: bool = false,
    svg: bool = false,
    mathml: bool = false,
    /// Of a table in quirks mode: the color of the body (engine.zig `settleTableColor`).
    table_color: bool = false,
    _: u1 = 0,

    pub fn any(self: HintKinds) bool {
        return self != HintKinds{};
    }
};

/// The pseudo-elements that have paths, and what stands for an element's name in theirs.
pub const PseudoPart = enum { before, after, marker };
const pseudo_names: std.enums.EnumArray(PseudoPart, element_name.ElementName) = .init(.{
    .before = .initStatic("", "::before"),
    .after = .initStatic("", "::after"),
    .marker = .initStatic("", "::marker"),
});

const PathEntry = struct {
    parent: Path,
    hash: u32,
    name: *const element_data.ElementName,
    /// What the selectors can tell of the attributes, in `Memo.keys`.
    keys: Span,
    state: State = .unseen,
    hints: HintKinds = .{},
    /// How many of `matched` stand before the elements' own hints.
    hints_at: u32 = 0,
    /// Of a pseudo-element's (`Memo.pseudoPath`): one of its rules may say something of an element that its path does not
    /// (engine.zig `Resolution.beyond_path`).
    beyond: bool = false,
    /// The declarations the path's rules match with, in cascade input
    /// order, the retested rules' among them (`retests`).
    matched: Span = .{},
    retests: Span = .{},
    generated: Span = .{},
};

const Span = struct {
    start: u32 = 0,
    len: u32 = 0,

    fn of(self: Span, items: anytype) @TypeOf(items) {
        return items[self.start..][0..self.len];
    }
};

/// What the selectors of the active sheets can tell of an element's
/// attributes, for one build of the sheets (`epoch`): the names in each sheet
/// (sheet.Names), asked together. Read only while the epoch holds.
pub const Mentions = struct {
    allocator: Allocator,
    epoch: ?u64 = null,
    /// The user agent's sheets and the active ones, their names read
    /// (sheet.Contents.readNames).
    sheets: std.ArrayList(*const sheet_mod.Contents) = .empty,
    /// The answers for the static names, by their ids.
    static: [attribute_names.static_records.len]Told = @splat(.unasked),
    /// The name `keepsValue` was asked for last, a selector's own string.
    last_name: []const u8 = "",
    last_kept: bool = false,

    /// What of an attribute is an element's path's.
    pub const Told = enum(u8) {
        unasked,
        /// Nothing: no selector names it.
        nothing,
        /// Whether the element has it.
        presence,
        /// Its value too.
        value,
    };

    /// The most selectors that may ask for the value of an attribute which is
    /// not the path's own. An element that has the attribute, or is below one
    /// that has, is asked those again, if they are its candidates; the others'
    /// answers it takes. An element's match is some thousand instructions, and
    /// one rule's two hundred.
    ///
    /// Counted on the eight saved pages of GitHub #1086: the address of a link
    /// is asked for by 6, 8 and 12 selectors where any does, a theme on the
    /// root element, whose value is one for the whole page, by 371.
    pub const few = 16;

    pub fn deinit(self: *Mentions) void {
        self.sheets.deinit(self.allocator);
    }

    /// Emptied, for a new build of the sheets: `epoch` is set once every
    /// sheet was added.
    pub fn begin(self: *Mentions) void {
        self.epoch = null;
        self.sheets.clearRetainingCapacity();
        self.static = @splat(.unasked);
        self.last_name = "";
        self.last_kept = false;
    }

    /// `contents`, whose names were read.
    pub fn addContents(self: *Mentions, contents: *const sheet_mod.Contents) Allocator.Error!void {
        invariant.assert(contents.names_read, @src());
        try self.sheets.append(self.allocator, contents);
    }

    /// `contents`, a shadow tree's, beside those that are there: an element of the
    /// tree says in its path what this one names. The others say it too from now
    /// on, which makes other paths of some, and wrong ones of none. False where it is among them.
    fn addTreeContents(self: *Mentions, contents: *sheet_mod.Contents) Allocator.Error!bool {
        for (self.sheets.items) |known| if (known == contents) return false;
        try contents.readNames();
        try self.addContents(contents);
        self.static = @splat(.unasked);
        self.last_name = "";
        self.last_kept = false;
        return true;
    }

    /// What the paths say of an attribute with this local name.
    fn read(self: *const Mentions, local_name: []const u8) Told {
        var buffer: [64]u8 = undefined;
        if (local_name.len > buffer.len) return .value;
        const lower = std.ascii.lowerString(&buffer, local_name);
        var named = false;
        var values: usize = 0;
        for (self.sheets.items) |contents| if (contents.names.attributes.get(lower)) |count| {
            named = true;
            values += count;
        };
        if (values > few) return .value;
        // (`xml:lang` has the same local name.)
        if (std.mem.eql(u8, lower, "lang")) for (self.sheets.items) |contents| if (contents.names.language) return .value;
        // The level of a heading is of these too, on it and on what is above it (HTML 4.3.11.1).
        if (std.mem.eql(u8, lower, "headingoffset") or std.mem.eql(u8, lower, "headingreset")) return .value;
        // An address makes an element a link, which :link asks and the rules
        // for links are filed by.
        return if (named or std.mem.eql(u8, lower, "href")) .presence else .nothing;
    }

    fn ofStatic(self: *Mentions, id: NameId) Told {
        const kept = &self.static[@backingInt(id)];
        if (kept.* == .unasked) kept.* = self.read(attribute_names.staticRecord(id).local_name);
        return kept.*;
    }

    /// Whether the value of an attribute that a selector asks for is the path's
    /// (`Told.value`): of any other the answer is the element's own.
    pub fn keepsValue(self: *Mentions, lower_name: []const u8) bool {
        if (!std.mem.eql(u8, self.last_name, lower_name)) {
            self.last_kept = self.read(lower_name) == .value;
            self.last_name = lower_name;
        }
        return self.last_kept;
    }

    /// Whether a selector names the class, in any case of its letters (or it is
    /// one of the few that share both bits of one that does).
    fn namesClass(self: *const Mentions, class: []const u8) bool {
        const hash = sheet_mod.foldedHash(class);
        for (self.sheets.items) |contents| if (contents.names.classes.mayHold(hash)) return true;
        return false;
    }

    fn namesId(self: *const Mentions, id: []const u8) bool {
        const hash = sheet_mod.foldedHash(id);
        for (self.sheets.items) |contents| if (contents.names.ids.mayHold(hash)) return true;
        return false;
    }
};

/// A document's paths and the answers recorded for them, for as long as its
/// rules are the same ones (`begin`): what matches a path hangs on nothing else,
/// and a rule that reads anything else is asked again (`Retest`). It was a
/// walk's before, and began with nothing each time, so every small change of a
/// page had its elements matched in full: 25,000 instructions each on a code
/// host's page, whose 877 paths are 22 M of a restyle's 115 M (GitHub #1086).
///
/// A path is compared by the records of names, values and classes, which are
/// numbered anew once nobody has them: each path holds its own (`hold`).
///
/// Blink and Gecko keep no matches: they match each element that a change
/// reaches (Blink narrows whom, StyleInvalidator; Stylo finds a sibling's whole
/// style, style/sharing/mod.rs).
pub const Memo = struct {
    entries: std.ArrayList(PathEntry) = .empty,
    /// What the selectors can tell of each path's attributes (`addKeys`).
    keys: std.ArrayList(Key) = .empty,
    matched: std.ArrayList(Matched) = .empty,
    retests: std.ArrayList(Retest) = .empty,
    generated: std.ArrayList(GeneratedStep) = .empty,
    /// The lists of sheets of the shadow trees whose elements have paths
    /// (`treePath`), each a span of `tree_sheets`.
    trees: std.ArrayList(Span) = .empty,
    tree_sheets: std.ArrayList(TreeSheet) = .empty,
    /// Open addressing, linear probing, at most half full: an entry's index
    /// plus one, or 0.
    table: []u32 = &.{},
    /// Where lists of declarations are in `matched`, by what is in them (`shareList`).
    lists: ?*[list_places]Span = null,
    /// The elements that were resolved under these rules, and how many are
    /// before one looks for their paths (`looks`).
    resolved: u32 = 0,
    look_after: u32 = start_after,
    /// The elements that were resolved since the last reads began (`begin`).
    begun: u32 = 0,
    /// The recorded paths, and the rules that were matched for them, together.
    recorded_paths: u32 = 0,
    matched_rules: u64 = 0,
    /// The elements the next trial that does not pay is followed by.
    pause: u32 = first_pause,
    trial: Trial = .{},
    /// The last answers of `Mentions`, once there is a table.
    asked: ?*Asked = null,
    /// The path being recorded is one no element may take.
    refuse: bool = false,
    /// Whose records the paths hold; null while there is none.
    scope: ?*runtime.BrowserScope = null,
    /// The rules that the answers are of (`begin`), and whether the document was
    /// in quirks mode.
    rules: ?u64 = null,
    quirks: bool = false,
    /// Another number once the paths were dropped: who has the number of one asks
    /// (engine.zig TreeStyleReader.run).
    run: u32 = 0,

    /// The most paths there are at a time (a table of 16,384 slots), and the
    /// most declarations; and how many of them a walk leaves to the next one: a
    /// page of 4,000 elements has 2,000 paths, and as many again in its other
    /// theme.
    const max_entries = 8192;
    const max_matched = 32768;
    const most_left = 4096;
    const most_matched_left = 24576;
    /// The largest table `clear` keeps, and the most declarations (115 KB).
    const kept_table = 2048;
    const kept_matched = 2048;
    /// Lists that are found again (32 KB, once there are more declarations than `kept_matched`).
    const list_places = 4096;
    /// The most lists of sheets of shadow trees: a page has some dozens of kinds
    /// of component. A tree of any other has no paths.
    const max_trees = 128;

    /// A sheet of a shadow tree as far as its rules' answers go into the
    /// cascade. The contents are named by their address, which is another's only
    /// after a build that moves the epoch (engine.zig `mentionsEpoch`).
    pub const TreeSheet = struct {
        contents: *sheet_mod.Contents,
        version: u64,
        /// Its rules' order of appearance begins here.
        order: u32,
        /// Its layers' places in the tree's order, and that of the layer it was
        /// imported into, by their hash.
        layers: u64,
    };

    const Trial = struct { paths: u32 = 0, elements: u32 = 0, repeats: u32 = 0 };

    /// One thing that a selector can tell of an attribute: its name's id, and
    /// its value's, that of one of its classes, or `present`.
    const Key = packed struct(u64) {
        of: u32,
        name: u32,

        const present = std.math.maxInt(u32);

        fn init(name: NameId, of: u32) Key {
            return .{ .name = @backingInt(name), .of = of };
        }

        /// The records that it says something of, held or let go.
        fn hold(self: Key, scope: *runtime.BrowserScope) void {
            attribute_names.retain(scope, @fromBackingInt(self.name));
            if (self.of != present) attribute_values.retain(scope, @fromBackingInt(self.of));
        }

        fn letGo(self: Key, scope: *runtime.BrowserScope) void {
            attribute_names.release(scope, @fromBackingInt(self.name));
            if (self.of != present) attribute_values.release(scope, @fromBackingInt(self.of));
        }
    };

    /// What `Mentions` said of the attributes whose names are the page's own and
    /// of the classes that a walk met last, by their ids, each held.
    const Asked = struct {
        names: [16]struct { id: ?NameId = null, told: Mentions.Told = .unasked } = @splat(.{}),
        classes: [128]struct { id: ValueId = .empty, named: bool = false } = @splat(.{}),

        fn letGo(self: *Asked, scope: *runtime.BrowserScope) void {
            for (&self.names) |*name| if (name.id) |id| attribute_names.release(scope, id);
            for (&self.classes) |*class| attribute_values.release(scope, class.id);
            self.* = .{};
        }
    };

    /// Reads begin - a walk's, or one of an element by itself - under the rules
    /// that `rules` says (StyleEngine.mentionsEpoch), whatever a script did since the
    /// last ones: what was recorded stands if they are the same.
    pub fn begin(self: *Memo, allocator: Allocator, rules: u64, quirks: bool) void {
        self.begun = 0;
        if (self.rules == rules and self.quirks == quirks and self.entries.items.len <= most_left and self.matched.items.len <= most_matched_left) return;
        if (self.rules != null) self.clear(allocator);
        self.rules = rules;
        self.quirks = quirks;
    }

    /// Whether one element's match, under the rules of `rules`, takes more than to
    /// find the paths of all that is above it: so many rules were matched for each
    /// path until now.
    pub fn paysForOne(self: *const Memo, rules: u64) bool {
        return self.rules == rules and self.recorded_paths != 0 and self.matched_rules >= @as(u64, self.recorded_paths) * rules_for_one;
    }

    pub fn deinit(self: *Memo, allocator: Allocator) void {
        self.letGo();
        self.entries.deinit(allocator);
        self.keys.deinit(allocator);
        self.matched.deinit(allocator);
        self.retests.deinit(allocator);
        self.generated.deinit(allocator);
        self.trees.deinit(allocator);
        self.tree_sheets.deinit(allocator);
        if (self.table.len != 0) allocator.free(self.table);
        if (self.asked) |asked| allocator.destroy(asked);
        if (self.lists) |lists| allocator.destroy(lists);
        self.* = .{ .run = self.run +% 1 };
    }

    /// The records that the paths hold go.
    fn letGo(self: *Memo) void {
        const scope = self.scope orelse return;
        for (self.entries.items) |*entry| element_name.release(scope, entry.name);
        for (self.keys.items) |key| key.letGo(scope);
        if (self.asked) |asked| asked.letGo(scope);
        self.scope = null;
    }

    /// Everything known goes: the rules are others. (The lengths set directly:
    /// no ReleaseSafe fill of the dropped items.)
    fn clear(self: *Memo, allocator: Allocator) void {
        self.letGo();
        self.run +%= 1;
        self.resolved = 0;
        self.look_after = start_after;
        self.begun = 0;
        self.recorded_paths = 0;
        self.matched_rules = 0;
        self.pause = first_pause;
        self.trial = .{};
        self.trees.items.len = 0;
        self.tree_sheets.items.len = 0;
        if (self.lists) |lists| allocator.destroy(lists);
        self.lists = null;
        if (self.table.len == 0) return;
        if (self.table.len > kept_table) return self.deinit(allocator);
        self.entries.items.len = 0;
        self.keys.items.len = 0;
        if (self.matched.capacity > kept_matched) self.matched.clearAndFree(allocator) else self.matched.items.len = 0;
        self.retests.items.len = 0;
        self.generated.items.len = 0;
        @memset(self.table, 0);
    }

    /// One more element is resolved: whether its path is looked for. (The first
    /// of a walk needs those of all that is above it.) `serves`: more than its rules' answers may be found by it (restyle_memo.zig).
    pub fn looks(self: *Memo, serves: bool) callconv(hot) bool {
        self.resolved +|= 1;
        self.begun +|= 1;
        return self.resolved > self.look_after and (self.begun > start_after or serves or self.paysForOne(self.rules orelse return false));
    }

    /// The walk resolves `count` elements before it looks for a path.
    pub fn lookAfter(self: *Memo, count: usize) void {
        self.look_after = @max(self.look_after, @as(u32, @intCast(@min(count, std.math.maxInt(u32)))));
    }

    /// What the element of `path` being matched does: records its answers,
    /// takes them, or neither.
    pub fn modeOf(self: *Memo, path: Path) ?Mode {
        self.trial.elements += 1;
        defer if (self.trial.paths >= trial_paths) self.judge();
        const entry = self.entryOf(path) orelse return null;
        switch (entry.state) {
            .unseen => return if (self.matched.items.len < max_matched) .record else null,
            .refused => return null,
            .recorded => {
                self.trial.repeats += 1;
                return .replay;
            },
        }
    }

    /// The answers that are recorded for `path`, if they are.
    pub fn answersOf(self: *Memo, path: Path) ?Recorded {
        const entry = self.entryOf(path) orelse return null;
        return if (entry.state == .recorded) self.recorded(path) else null;
    }

    /// One more element was resolved by its path, and took the answers of it (engine.zig `Known`).
    pub fn noteTaken(self: *Memo) void {
        self.resolved +|= 1;
        self.begun +|= 1;
        self.trial.elements += 1;
        self.trial.repeats += 1;
        if (self.trial.paths >= trial_paths) self.judge();
    }

    /// The trial's end: with too few repeats the walk stops looking for a
    /// while, longer each time, and starts another.
    noinline fn judge(self: *Memo) void {
        if (self.trial.repeats * elements_per_repeat < self.trial.elements) {
            self.look_after = self.resolved +| self.pause;
            self.pause *|= 2;
        }
        self.trial = .{};
    }

    /// The path that the elements at the top of a shadow tree with `sheets` are
    /// below, whichever tree that is: every one with the same list has it.
    /// `untracked` past the cap. (Its host is not in it: most are in another
    /// shadow tree's slots, no two of them alike, and few rules ask.)
    pub fn treePath(self: *Memo, allocator: Allocator, mentions: *Mentions, sheets: []const TreeSheet) Allocator.Error!Path {
        for (self.trees.items, 0..) |span, i| {
            const known = span.of(self.tree_sheets.items);
            if (known.len != sheets.len) continue;
            for (known, sheets) |*a, *b| {
                if (!std.meta.eql(a.*, b.*)) break;
            } else return first_tree + @as(Path, @intCast(i));
        }
        if (self.trees.items.len >= max_trees) return untracked;
        for (sheets) |*sheet| if (try mentions.addTreeContents(sheet.contents)) if (self.asked) |asked| if (self.scope) |scope| asked.letGo(scope);
        try self.trees.ensureUnusedCapacity(allocator, 1);
        const start: u32 = @intCast(self.tree_sheets.items.len);
        try self.tree_sheets.appendSlice(allocator, sheets);
        self.trees.appendAssumeCapacity(.{ .start = start, .len = @intCast(sheets.len) });
        return first_tree + @as(Path, @intCast(self.trees.items.len - 1));
    }

    /// Whether one that is not there yet is made.
    const Find = enum { found, or_made };

    /// The path of the element `view` under `parent`, made when new;
    /// `untracked` past the cap, and for an element whose class is an SVG
    /// animation's: its attributes do not say what matches it.
    pub fn pathOf(self: *Memo, allocator: Allocator, parent: Path, view: element_data.View, mentions: *Mentions, quirks: bool) callconv(hot) Allocator.Error!Path {
        return self.pathIn(.or_made, allocator, parent, view, mentions, quirks);
    }

    /// The same where there is one; `unknown` for one that is new.
    pub fn knownPath(self: *Memo, allocator: Allocator, parent: Path, view: element_data.View, mentions: *Mentions, quirks: bool) Allocator.Error!Path {
        if (self.table.len == 0) return unknown;
        return self.pathIn(.found, allocator, parent, view, mentions, quirks);
    }

    fn pathIn(self: *Memo, comptime how: Find, allocator: Allocator, parent: Path, view: element_data.View, mentions: *Mentions, quirks: bool) callconv(hot) Allocator.Error!Path {
        if (view.hasAnimatedClass()) return untracked;
        const first = self.keys.items.len;
        var made = false;
        defer if (!made) {
            self.keys.items.len = first;
        };
        try self.addKeys(allocator, view, mentions, quirks);
        const path = try self.entryFor(how, allocator, parent, view.name, first);
        made = path.is_new;
        if (made) {
            if (!view.name.is_static) element_name.retain(view.name);
            for (self.keys.items[first..]) |key| key.hold(view.scope);
        }
        return path.path;
    }

    /// The path of the `part` of an element of `parent`: what its rules say hangs on nothing but the element's path and which
    /// of the three it is, but for the rules that are asked again. Made when new; `untracked` past the cap, and of an element
    /// that has none.
    pub fn pseudoPath(self: *Memo, allocator: Allocator, parent: Path, part: PseudoPart) Allocator.Error!Path {
        if (self.entryOf(parent) == null) return untracked;
        return (try self.entryFor(.or_made, allocator, parent, pseudo_names.getPtrConst(part), self.keys.items.len)).path;
    }

    /// The entry of an element or a pseudo-element with `name` below `parent`, whose keys are those from `first` on. They are a new
    /// entry's from then on.
    fn entryFor(self: *Memo, comptime how: Find, allocator: Allocator, parent: Path, name: *const element_name.ElementName, first: usize) callconv(hot) Allocator.Error!struct { path: Path, is_new: bool = false } {
        // Room first: nothing fails once there is an entry.
        if (self.table.len == 0) try self.grow(allocator, 128) else if (self.entries.items.len * 2 >= self.table.len) try self.grow(allocator, self.table.len * 4);
        const keys = self.keys.items[first..];
        var h: u64 = (@as(u64, parent) << 32 | name.number) *% 0x9e3779b97f4a7c15;
        for (keys) |key| {
            h ^= h >> 32;
            h = (h ^ @as(u64, @bitCast(key))) *% 0xff51afd7ed558ccd;
        }
        const hash: u32 = @truncate(h >> 32);
        const mask = self.table.len - 1;
        var slot: usize = hash & mask;
        while (self.table[slot] != 0) : (slot = (slot + 1) & mask) {
            const index = self.table[slot] - 1;
            const known = &self.entries.items[index];
            // The hash finds a candidate; the whole key decides.
            if (known.hash == hash and known.parent == parent and known.name == name and
                std.mem.eql(u64, @ptrCast(known.keys.of(self.keys.items)), @ptrCast(keys))) return .{ .path = first_entry + index };
        }
        if (how == .found) return .{ .path = unknown };
        if (self.entries.items.len >= max_entries) return .{ .path = untracked };
        try self.entries.append(allocator, .{ .parent = parent, .hash = hash, .name = name, .keys = .{ .start = @intCast(first), .len = @intCast(keys.len) } });
        self.trial.paths += 1;
        self.table[slot] = @intCast(self.entries.items.len);
        const path: Path = first_entry + @as(u32, @intCast(self.entries.items.len - 1));
        return .{ .path = path, .is_new = true };
    }

    /// Adds to `keys` what the selectors can tell of the attributes of `view`,
    /// one after another.
    fn addKeys(self: *Memo, allocator: Allocator, view: element_data.View, mentions: *Mentions, quirks: bool) callconv(hot) Allocator.Error!void {
        const asked = self.asked orelse new: {
            const asked = try allocator.create(Asked);
            asked.* = .{};
            self.asked = asked;
            break :new asked;
        };
        self.scope = view.scope;
        var entries = view.data.stored();
        var index: usize = 0;
        while (index < entries.len) : (index += 1) {
            const entry = entries[index];
            const told = if (entry.name.isStatic()) mentions.ofStatic(entry.name) else ofDynamic(asked, mentions, view, entry.name);
            switch (told) {
                .value => {
                    // A style attribute nobody has read has its value made for the
                    // selector that names it, in the entries of the element's
                    // own.
                    var value = entry.value;
                    if (value == .unwritten) {
                        value = (try view.writtenAt(index)).value;
                        entries = view.data.stored();
                    }
                    try self.keys.append(allocator, .init(entry.name, @backingInt(value)));
                    continue;
                },
                .presence => try self.keys.append(allocator, .init(entry.name, Key.present)),
                .nothing, .unasked => {},
            }
            if (entry.value == .empty) continue;
            if (entry.name == class_name) {
                const table = attribute_values.classTable(view.scope) orelse {
                    try self.keys.append(allocator, .init(class_name, @backingInt(entry.value)));
                    continue;
                };
                // In quirks mode a class is compared in any case of its letters.
                const value = if (quirks) try table.foldedOf(entry.value) else entry.value;
                const one = [_]ValueId{value};
                for (if (value.isOneToken()) &one else (try table.classNames(value)).tokens()) |class| {
                    const kept = &asked.classes[@backingInt(class) % asked.classes.len];
                    if (kept.id != class) {
                        const last = kept.id;
                        attribute_values.retain(view.scope, class);
                        kept.* = .{ .id = class, .named = mentions.namesClass(table.bytesOf(class)) };
                        attribute_values.release(view.scope, last);
                    }
                    if (kept.named) try self.keys.append(allocator, .init(class_name, @backingInt(class)));
                }
            } else if (entry.name == id_name) {
                if (mentions.namesId(view.tables().value(entry.value))) try self.keys.append(allocator, .init(id_name, @backingInt(entry.value)));
            }
        }
    }

    fn ofDynamic(asked: *Asked, mentions: *const Mentions, view: element_data.View, id: NameId) Mentions.Told {
        const kept = &asked.names[@backingInt(id) % asked.names.len];
        if (kept.id == null or kept.id.? != id) {
            const last = kept.id;
            attribute_names.retain(view.scope, id);
            kept.* = .{ .id = id, .told = mentions.read(view.tables().name(id).local_name) };
            if (last) |other| attribute_names.release(view.scope, other);
        }
        return kept.told;
    }

    fn grow(self: *Memo, allocator: Allocator, len: usize) Allocator.Error!void {
        const table = try allocator.alloc(u32, len);
        @memset(table, 0);
        for (self.entries.items, 1..) |*entry, i| {
            var slot: usize = entry.hash & (len - 1);
            while (table[slot] != 0) slot = (slot + 1) & (len - 1);
            table[slot] = @intCast(i);
        }
        if (self.table.len != 0) allocator.free(self.table);
        self.table = table;
    }

    fn entryOf(self: *Memo, path: Path) ?*PathEntry {
        if (path < first_entry or path >= first_tree) return null;
        return &self.entries.items[path - first_entry];
    }

    pub const Recorded = struct {
        matched: []const Matched,
        retests: []const Retest,
        generated: []const GeneratedStep,
        hints: HintKinds,
        /// How many of `matched` stand before the element's own hints.
        hints_at: u32,
        beyond: bool,
    };

    /// The answers recorded for `path` (`modeOf`: replay).
    pub fn recorded(self: *Memo, path: Path) Recorded {
        const entry = self.entryOf(path).?;
        invariant.assert(entry.state == .recorded, @src());
        return .{
            .matched = entry.matched.of(self.matched.items),
            .retests = entry.retests.of(self.retests.items),
            .generated = entry.generated.of(self.generated.items),
            .hints = entry.hints,
            .hints_at = entry.hints_at,
            .beyond = entry.beyond,
        };
    }

    pub fn beginRecording(self: *Memo, path: Path) void {
        self.refuse = false;
        const entry = self.entryOf(path).?;
        entry.matched = .{ .start = @intCast(self.matched.items.len) };
        entry.retests = .{ .start = @intCast(self.retests.items.len) };
        entry.generated = .{ .start = @intCast(self.generated.items.len) };
    }

    /// The own hints of an element of `path`, which is being recorded, stand
    /// here among its rules' declarations, where its name has it give any.
    pub fn noteHints(self: *Memo, path: Path, hints: HintKinds) void {
        const entry = self.entryOf(path).?;
        entry.hints = hints;
        entry.hints_at = @intCast(self.matched.items.len - entry.matched.start);
    }

    /// Whether some rule of `path`, whose answers were just recorded, is matched again for each that takes them, or all of them are.
    pub fn isAskedAgain(self: *Memo, path: Path) bool {
        return self.refuse or self.retests.items.len != self.entryOf(path).?.retests.start;
    }

    /// What one of the rules of `path`, a pseudo-element's that is being recorded, says is not its path's alone.
    pub fn noteBeyond(self: *Memo, path: Path) void {
        self.entryOf(path).?.beyond = true;
    }

    /// Note a candidate rule of the element of `path` being recorded: its
    /// declarations when its match held on the path alone, a rule to match
    /// again when it read more.
    pub fn note(self: *Memo, allocator: Allocator, path: Path, declared: Matched, retest: ?Retest) Allocator.Error!void {
        if (retest) |again| {
            var r = again;
            r.at = @intCast(self.matched.items.len - self.entryOf(path).?.matched.start);
            try self.retests.append(allocator, r);
        }
        try self.matched.append(allocator, declared);
    }

    /// The recorded element's answers stand for its path, unless one of its
    /// rules cannot be asked again by itself (`refuse`).
    pub fn endRecording(self: *Memo, allocator: Allocator, path: Path, whole: bool) void {
        const entry = self.entryOf(path).?;
        if (!whole or self.refuse) {
            entry.state = .refused;
            self.matched.items.len = entry.matched.start;
            self.retests.items.len = entry.retests.start;
            self.generated.items.len = entry.generated.start;
            return;
        }
        entry.matched.len = @intCast(self.matched.items.len - entry.matched.start);
        // A block of the element's own passes to no other: its owner rewrites it
        // in place, and its address is another's once it goes. It adds its own.
        if (builtin.mode == .debug) for (entry.matched.of(self.matched.items)) |*declared| invariant.assert(!declared.source.per_element, @src());
        entry.retests.len = @intCast(self.retests.items.len - entry.retests.start);
        entry.generated.len = @intCast(self.generated.items.len - entry.generated.start);
        entry.state = .recorded;
        self.recorded_paths +|= 1;
        self.shareList(allocator, &entry.matched);
    }

    /// A list that another path has stands once: the elements of a list or a table below different ones, and in the page's other theme, have one
    /// list for some dozen paths. A page of 2,300 elements with a sheet of 1,900 selectors had 27,166 declarations in 1,520 paths, more than a walk
    /// leaves to the next (`most_matched_left`), and had each element matched again whenever its root had another class (GitHub #1983).
    fn shareList(self: *Memo, allocator: Allocator, own: *Span) void {
        if (own.len == 0) return;
        const lists = self.lists orelse made: {
            if (self.matched.items.len <= kept_matched) return;
            const made = allocator.create([list_places]Span) catch return;
            made.* = @splat(.{});
            self.lists = made;
            break :made made;
        };
        const list = own.of(self.matched.items);
        var h: u64 = own.len;
        for (list) |*declared| h = std.math.rotl(u64, (h ^ @intFromPtr(declared.block)) *% 0x9e3779b97f4a7c15, 29) ^ declared.source.order;
        const place = &lists[(h ^ h >> 32) % list_places];
        if (place.len == own.len) for (place.of(self.matched.items), list) |*a, *b| {
            if (a.block != b.block or !std.meta.eql(a.source, b.source)) break;
        } else {
            self.matched.items.len = own.start;
            own.* = place.*;
            return;
        };
        place.* = own.*;
    }
};
