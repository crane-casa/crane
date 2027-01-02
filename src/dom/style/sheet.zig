//! A CSS style sheet as the style engine holds it (CSSOM 6.1 "CSS style
//! sheet": its owner node and owner rule, title, alternate and disabled
//! flags, media, location and origin-clean flag, the constructed and
//! disallow-modification flags, its CSS rules), and its rules compiled for
//! matching.
//!
//! Blink's split: a CSSStyleSheet holds the sheet's state over a
//! StyleSheetContents, whose rule tree a RuleSet indexes. Here the state is a
//! `SheetRecord`, COUNTED: held by what the sheet is associated with - the
//! style or link element (HTML "create a CSS style sheet"), the @import rule
//! that fetched it - and by the CSSStyleSheet object made for it, so a sheet
//! script still holds after its owner let it go ("remove a CSS style sheet")
//! stays readable, with no owner. Its CSS rules are a tree of `rules.Rule`,
//! parsed the first time the cascade or CSSOM needs them: a page that never
//! reads style never parses its sheets beyond the @import scan its loads
//! already do (design section 5.4). The sheet keeps its text, base URL and
//! parser mode from its creation for that parse.
//!
//! Compiling (CSS Cascade 5 section 5 "Filtering", CSS Conditional 3) is
//! `Contents`: an index into the rule tree - each complex selector of a style
//! rule one `RuleData` with its specificity, its declarations, its layer and
//! its chain of @media conditions; @supports decided at parse time; @import
//! rules with their media and layer, and the sheets the loader attached to
//! them. It is made again whenever `contents_version` moves (every CSSOM
//! edit, every import arriving), and points into the tree only while it is
//! current. The rules that hold for the media values of the document are
//! filed in buckets (`Contents.fileFor`), which are filled again when
//! another set of them does.
//!
//! @starting-style's style rules are indexed with the rest, marked: they
//! apply only to the starting style (CSS Transitions 2 3.3), never to an
//! after-change style; its name-defining rules (@keyframes, @font-face,
//! @layer, @property) behave as if they were outside it.
//!
//! @scope's style rules are indexed with the rest, each with its @scope
//! rule's index into `Contents.scopes` (Cascade 6 3.5): the engine finds
//! their scoping roots and limits as it matches them (engine.zig).
//!
//! Stated deviations: @container (it needs layout) rules are
//! skipped; a sheet whose @namespace declares the
//! HTML namespace as default matches only HTML elements, the approximation
//! the HTML UA sheet needs (every rule of it is in that namespace), and a
//! prefixed namespace makes its selectors invalid as before.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#css-style-sheets
//! Spec: https://drafts.csswg.org/css-cascade-5/#filtering
//! Spec: https://drafts.csswg.org/css-conditional-3/#processing

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const css = @import("css");
const selector = @import("selector");
const rules_mod = @import("rules.zig");
const inspector_probes = @import("../inspector_probes.zig");
const resource_loading = @import("resource_loading.zig");
const sheet_says = @import("sheet_says.zig");
const Says = sheet_says.Says;
const KeptUrl = @import("../kept_url.zig").KeptUrl;

const DeclarationBlock = css.declarations.DeclarationBlock;
const MediaQueryList = css.media_queries.MediaQueryList;
const MediaValues = css.media_queries.MediaValues;
pub const Rule = rules_mod.Rule;
pub const ObjectLink = rules_mod.ObjectLink;
const objects = @import("objects.zig");
const text_sheets = @import("text_sheets.zig");
const selector_matching = @import("../selector_matching.zig");
const Generated = @import("element_style.zig").Generated;
const ancestor_filter = @import("ancestor_filter.zig");

/// The style engine that has a set of rules among its document's active sheets', and in
/// how many of the document's trees: a sheet of a component library is in each
/// component's, and so is a text that each has a style element of (engine.zig `countUse`).
/// Compared, never read. Not counted for a second document (a template's shadow root
/// keeps its sheets there).
pub const ActiveUses = struct {
    engine: ?*const anyopaque = null,
    count: u32 = 0,
};

/// What a sheet is parsed with, captured when it is created.
pub const ParseMode = struct {
    quirks: bool = false,
};

/// Resolves a url() in the sheet against its base URL.
pub const UrlResolver = css.properties.UrlResolver;

/// What a url() in a sheet is resolved with: the sheet's base URL, and an
/// object of its realm, whose document's base URL it may be.
pub const UrlContext = struct {
    instance: *runtime.Instance,
    base: []const u8,

    pub fn resolver(self: *const UrlContext) UrlResolver {
        return .{ .context = self, .resolve = &resolveUrl };
    }
};

/// A url() in a sheet, parsed against the sheet's base URL (CSS Values 4
/// 4.5.1); null when it does not parse (it stays as written).
fn resolveUrl(context: *const anyopaque, allocator: Allocator, url: []const u8) ?[]u8 {
    const ctx: *const UrlContext = @ptrCast(@alignCast(context));
    const href = (@import("../encoding_parse.zig").parseAndSerializeAgainst(allocator, ctx.instance, url, ctx.base) catch null) orelse return null;
    return @constCast(href);
}

pub const SheetRecord = struct {
    allocator: Allocator,
    refs: u32 = 1,
    /// CSSOM "owner node": the element the sheet is associated with, a raw
    /// back link (the element holds this record); null once removed.
    owner_node: ?*runtime.Instance = null,
    /// Where the sheet is among those of its document's owners: its entry's
    /// rank in the style engine's list (engine.zig `SheetOwner`), which holds
    /// a count of it; 0 while it is in none.
    owner_rank: u64 = 0,
    /// CSSOM "owner CSS rule": the @import rule whose sheet this is, a raw
    /// back link (the rule holds this record); its parent sheet is this
    /// sheet's "parent CSS style sheet".
    owner_rule: ?*Rule = null,
    /// The words the sheet was made with - `title`, `media_text`, `location`, `base_url` -, one after another in one
    /// block of bytes: a page's own, so not in the record's block, which has pointers in it. But for the ones in `document_url`.
    words: []u8 = &.{},
    /// Its document's base URL when it was made, which the document's other sheets have too; a reference of its own.
    document_url: ?*KeptUrl = null,
    /// CSSOM "title", "alternate flag", "disabled flag".
    title: []const u8 = &.{},
    alternate: bool = false,
    disabled: bool = false,
    /// CSSOM "media", as text; parsed when first evaluated. Among `words`, or a block of its own once it was changed.
    media_text: []const u8 = &.{},
    media_is_own: bool = false,
    media: ?MediaQueryList = null,
    media_parsed: bool = false,
    /// CSSOM "location": the URL it was fetched from; null for an embedded
    /// sheet (a style element's).
    location: ?[]const u8 = null,
    /// The sheet's base URL ("style sheet base URL"): its location, or the
    /// node document's base URL when it has none.
    base_url: []const u8 = &.{},
    /// The fetched response's Referrer-Policy. Empty means the request
    /// client's policy; embedded sheets have no response policy of their
    /// own. Kept with the sheet after its owner is detached.
    referrer_policy: @import("fetch").internal.ReferrerPolicy = .empty,
    /// CSS Syntax's resulting encoding, the environment of later imports.
    /// Immutable static metadata, retained after parsing or detachment.
    /// Null for sheets created from Unicode text rather than fetched bytes.
    encoding: ?*const css.rules.stylesheet_encoding.Encoding = null,
    /// CSSOM "origin-clean flag".
    origin_clean: bool = true,
    /// CSSOM "constructed flag", "disallow modification flag", and
    /// "constructor document" (a raw back link with its generation).
    constructed: bool = false,
    disallow_modification: bool = false,
    /// What no rule in it says, every one having been asked (`says`), and what one does. Of a rule that went or is written otherwise that stays: who asks is told of more than there is then, and never of
    /// less. (What the sheets say that it imports is in neither.)
    unsaid: Says = .{},
    said: Says = .{},
    constructor_document: ?*runtime.Instance = null,
    constructor_document_generation: u64 = 0,
    mode: ParseMode = .{},
    /// The text, until it is parsed.
    text: ?[]u8 = null,
    /// What the text means, while another sheet of the document has the same text: the index of the rules is that one's, and so are the rules
    /// until script asks for them (text_sheets.zig).
    same: ?*text_sheets.TextSheet = null,
    /// Where the sheet is found by its text, by `text_key`, as long as its rules are what that says; null for one that is not looked for.
    found_in: ?*text_sheets.TextSheets = null,
    text_key: text_sheets.Key align(8) = 0,
    text_length: u32 = 0,
    /// CSSOM "CSS rules", once parsed; each held.
    rules: ?std.ArrayList(*Rule) = null,
    /// Immutable namespace snapshot for subsequent CSSOM declarations.
    namespaces: ?*css.namespace_map.NamespaceMap = null,
    namespaces_version: u64 = 0,
    /// The @import rules as parsed, by the index the loader delivers their
    /// sheets by (null where CSS dropped one the loader still fetches);
    /// each held, so an import a CSSOM edit removed still finds its rule.
    import_slots: std.ArrayList(?*Rule) = .empty,
    /// The compiled index of `rules`, and the version it was made at.
    compiled: ?*Contents = null,
    compiled_version: u64 = 0,
    /// Moves whenever what the sheet contributes changes (an import
    /// arriving, a CSSOM edit, its media or disabled flag): the engine
    /// compares it with what it built from.
    contents_version: u64 = 1,
    /// Where it is active, as long as its rules are its own: where they are its text's, that has the count (`TextSheet.active`).
    active: ActiveUses = .{},
    /// Some rule changed since the sheet was made, or an import arrived: what
    /// DevTools calls mutable (Blink's StyleSheetContents::IsMutable).
    written: bool = false,
    /// What changed since a build of the active sheets read `compiled`, as long as
    /// it is known rule by rule (`Edits`).
    edits: ?*Edits = null,
    /// The CSSStyleSheet object made for this sheet.
    object: ObjectLink = .{},
    /// A walk names that object's wrapper to the collector (objects.zig `View.enterSheet`).
    object_is_named: bool = false,
    /// The object that lists its rules, `cssRules` (objects.zig `sheetRules`).
    list: ?*objects.View = null,
    /// The objects of its rules, with that one, that live, in no order: each holds the sheet.
    views: std.ArrayList(*objects.View) = .empty,
    /// The number DevTools names this sheet by (its CSS.StyleSheetId,
    /// "style-sheet-<process>-<n>": src/devtools/style_sheet_ids.zig), given
    /// the first time DevTools names it; 0 until then. Blink keeps it in a
    /// WeakIdentifierMap over the CSSStyleSheet (IdentifiersFactory::
    /// IdForCSSStyleSheet): one number per sheet for its life, never reused.
    inspector_id: u64 = 0,
    /// The document of an inspector style sheet (StyleEngine.inspectorSheet;
    /// Blink's sheet owned by the document): a raw back link, the
    /// document's engine holds the sheet. Null for every other sheet.
    inspector_document: ?*runtime.Instance = null,

    /// The rules that came, went or were written to since the contents of one
    /// version were compiled: what the next build restyles for, and not for the
    /// whole sheet (engine.zig `sheetDiff`; GitHub #1136). Libraries that write CSS
    /// from script insert each rule of a page into one sheet. Any other change
    /// drops the list: another selector, whose old one is gone, a sheet's text, a
    /// rule out of another one.
    ///
    /// Blink's RuleSetDiff is the same list, from the old RuleSet to the new one,
    /// and "unrepresentable" where a rule is no StyleRule (core/css/
    /// rule_set_diff.h); Gecko invalidates by each rule as it changes
    /// (StylesheetInvalidationSet::rule_changed, servo/components/style/
    /// invalidation/stylesheets.rs); WebKit resets the scope of a sheet with other
    /// contents (Style::Scope::didChangeStyleSheetContents). Read for the design.
    pub const Edits = struct {
        /// The version that was compiled, and the one that the last edit left.
        from: u64,
        to: u64,
        /// Rules of the sheet's own list, or that were. Each held: one that went
        /// is asked for what it named.
        rules: std.ArrayList(*Rule) = .empty,
        /// Every one of them came: no block of declarations went, or was written to.
        only_came: bool = true,

        /// For more than so many every style is made again.
        const most = 512;
    };

    fn dropEdits(self: *SheetRecord) void {
        const edits = self.edits orelse return;
        for (edits.rules.items) |rule| rule.unref();
        edits.rules.deinit(self.allocator);
        self.allocator.destroy(edits);
        self.edits = null;
    }

    /// `rule` came to the sheet, or has other declarations, or `rule`, of the
    /// sheet's own list, went: the version has not moved for it yet.
    fn noteEdit(self: *SheetRecord, rule: *Rule, came: bool) void {
        const version = self.contents_version;
        if (self.edits) |edits| if (edits.to != version or self.compiled_version == version) self.dropEdits();
        // Nobody read the sheet as it was before: there is nothing to compare with.
        if (self.edits == null and !self.isIndexed()) return;
        var own = rule;
        while (own.parent_rule) |around| own = around;
        switch (own.kind()) {
            .style, .media, .supports, .container => {},
            else => return self.dropEdits(),
        }
        const edits = self.edits orelse made: {
            @import("hooks.zig").sheetAboutToChange(self);
            const made = self.allocator.create(Edits) catch return;
            made.* = .{ .from = version, .to = version };
            self.edits = made;
            break :made made;
        };
        edits.to = version +% 1;
        if (!came) edits.only_came = false;
        // Script writes to one rule over and over. (One that is there twice does no
        // harm.)
        const noted = edits.rules.items;
        for (noted[noted.len -| 8..]) |known| if (known == own) return;
        if (edits.rules.items.len == Edits.most) return self.dropEdits();
        edits.rules.append(self.allocator, own) catch return self.dropEdits();
        own.ref();
    }

    /// Whether there is an index of the rules as they are, their own or the one of
    /// their text: what a build of the active sheets read.
    fn isIndexed(self: *const SheetRecord) bool {
        const read = if (self.same) |same| same.read else self;
        return read.compiled != null and read.compiled_version == read.contents_version;
    }

    /// The rules that make the difference between the contents of `version` and
    /// those there are, or null where it is more than that.
    pub fn editsSince(self: *const SheetRecord, version: u64) ?*const Edits {
        const edits = self.edits orelse return null;
        return if (edits.from == version and edits.to == self.contents_version) edits else null;
    }

    pub const Options = struct {
        owner_node: ?*runtime.Instance = null,
        title: []const u8 = "",
        alternate: bool = false,
        media: []const u8 = "",
        location: ?[]const u8 = null,
        base_url: []const u8 = "",
        /// The document's base URL (document_internals.keptBaseURL), where `location` or `base_url` is that very text: the sheet counts it,
        /// and has no copy. BORROWED.
        document_url: ?*KeptUrl = null,
        referrer_policy: @import("fetch").internal.ReferrerPolicy = .empty,
        encoding: ?*const css.rules.stylesheet_encoding.Encoding = null,
        origin_clean: bool = true,
        mode: ParseMode = .{},
    };

    /// HTML "create a CSS style sheet" with `text` as its contents. The
    /// caller holds the one reference it returns with.
    pub fn create(allocator: Allocator, text: []const u8, options: Options) Allocator.Error!*SheetRecord {
        const self = try allocator.create(SheetRecord);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .owner_node = options.owner_node, .alternate = options.alternate, .origin_clean = options.origin_clean, .mode = options.mode, .referrer_policy = options.referrer_policy, .encoding = options.encoding };
        errdefer self.freeStrings();
        const location = options.location orelse "";
        // Where a sheet has a location it is most often its base too, and then the caller's one text for both.
        const one_url = options.location != null and options.base_url.ptr == location.ptr and options.base_url.len == location.len;
        const location_is_kept = if (options.document_url) |url| url.has(location) else false;
        const base_is_kept = if (options.document_url) |url| url.has(options.base_url) else false;
        if (location_is_kept or base_is_kept) self.document_url = options.document_url.?.ref();
        self.words = try allocator.alloc(u8, options.title.len + options.media.len + (if (location_is_kept) 0 else location.len) + if (one_url or base_is_kept) 0 else options.base_url.len);
        var room = self.words;
        self.title = keep(&room, options.title);
        self.media_text = keep(&room, options.media);
        const kept = if (location_is_kept) location else keep(&room, location);
        if (options.location != null) self.location = kept;
        self.base_url = if (one_url) kept else if (base_is_kept) options.base_url else keep(&room, options.base_url);
        self.text = try allocator.dupe(u8, text);
        return self;
    }

    /// `word`, copied to the start of `room`, which goes on behind it.
    fn keep(room: *[]u8, word: []const u8) []const u8 {
        const kept = room.*[0..word.len];
        room.* = room.*[word.len..];
        @memcpy(kept, word);
        return kept;
    }

    fn freeStrings(self: *SheetRecord) void {
        if (self.media_is_own) self.allocator.free(self.media_text);
        self.media_is_own = false;
        self.allocator.free(self.words);
        self.words = &.{};
        if (self.document_url) |url| url.unref();
        self.document_url = null;
        if (self.text) |t| self.allocator.free(t);
        self.text = null;
    }

    /// Whether the sheet's one holder is all there is to it: nobody asked it for a rule, for its media or for what it means, so its end
    /// is that of its words (`endUnread`).
    pub fn isUnread(self: *const SheetRecord) bool {
        return self.refs == 1 and self.rules == null and self.import_slots.capacity == 0 and self.compiled == null and self.media == null and self.namespaces == null and
            self.same == null and self.found_in == null;
    }

    /// `unref` of a sheet that `isUnread`.
    pub fn endUnread(self: *SheetRecord) void {
        if (comptime builtin.mode == .debug) invariant.assert(self.isUnread(), @src());
        self.freeStrings();
        self.allocator.destroy(self);
    }

    pub fn ref(self: *SheetRecord) void {
        self.refs += 1;
    }

    /// One holder lets the sheet go; the last frees it, and its rules (an
    /// import's sheet goes with its rule, unless something else holds it).
    pub fn unref(self: *SheetRecord) void {
        self.refs -= 1;
        if (self.refs > 0) return;
        if (self.found_in) |places| if (places.keepRead(self)) return;
        self.leaveSame();
        self.dropEdits();
        self.dropCompiled();
        // (Each object of the sheet's held it.)
        invariant.assert(self.views.items.len == 0 and self.list == null, @src());
        self.views.deinit(self.allocator);
        for (self.import_slots.items) |slot| if (slot) |r| r.unref();
        self.import_slots.deinit(self.allocator);
        if (self.rules) |*list| {
            @import("font_loading.zig").disconnectRules(list.items);
            for (list.items) |r| {
                r.parent_sheet = null;
                r.unref();
            }
            list.deinit(self.allocator);
        }
        if (self.media) |*m| m.deinit();
        if (self.namespaces) |map| map.release();
        self.freeStrings();
        self.allocator.destroy(self);
    }

    /// CSSOM "remove a CSS style sheet" step 2, for the owner letting the
    /// sheet go: "Set the CSS style sheet's parent CSS style sheet, owner
    /// node and owner CSS rule to null." The caller then drops its hold.
    pub fn detach(self: *SheetRecord) void {
        if (self.rules) |list| @import("font_loading.zig").disconnectRules(list.items);
        self.owner_node = null;
        self.owner_rule = null;
    }

    /// CSSOM "parent CSS style sheet": the sheet whose @import rule this
    /// sheet is.
    pub fn parentSheet(self: *const SheetRecord) ?*SheetRecord {
        const rule = self.owner_rule orelse return null;
        return rule.sheet();
    }

    /// The sheet that this one is of, by the @import rules around it: itself, for
    /// one that no rule imports.
    pub fn outermost(self: *SheetRecord) *SheetRecord {
        var record = self;
        while (record.parentSheet()) |parent| record = parent;
        return record;
    }

    /// The constructor document, while it lives.
    pub fn constructorDocument(self: *const SheetRecord) ?*runtime.Instance {
        const document = self.constructor_document orelse return null;
        if (runtime.SlabAllocator.generationOf(document) != self.constructor_document_generation) return null;
        return document;
    }

    /// What the sheet contributes changed.
    pub fn changed(self: *SheetRecord) void {
        self.unsaid = .{};
        self.said = .{};
        self.dropEdits();
        self.tellOfChange();
    }

    /// `changed` where `rule` alone is new, or another than it was: insertRule(),
    /// a property of its style. The others were asked before. Each was asked
    /// twice at every one of these: the last rule of 500 took 168,000
    /// instructions to come and go, and Chrome's 7,000 (GitHub #1011).
    pub fn ruleChanged(self: *SheetRecord, rule: *Rule) void {
        self.noteEdit(rule, false);
        self.askAlone(rule);
        self.tellOfChange();
    }

    /// `ruleChanged` for one that was not there: insertRule().
    pub fn ruleCame(self: *SheetRecord, rule: *Rule) void {
        self.noteEdit(rule, true);
        self.askAlone(rule);
        self.tellOfChange();
    }

    /// `rule` has another selector.
    pub fn selectorChanged(self: *SheetRecord, rule: *Rule) void {
        self.dropEdits();
        self.askAlone(rule);
        self.tellOfChange();
    }

    fn askAlone(self: *SheetRecord, rule: *Rule) void {
        if (self.unsaid.isNone()) return;
        const new = sheet_says.ofRule(rule, self.unsaid);
        self.unsaid = self.unsaid.without(new);
        self.said = self.said.with(new);
    }

    /// `changed` where a rule went, and nothing came: deleteRule(). `rule` is that
    /// one, of the sheet's own list; null for one out of another rule.
    pub fn ruleWent(self: *SheetRecord, rule: ?*Rule) void {
        self.noteGone(rule);
        self.tellOfChange();
    }

    fn noteGone(self: *SheetRecord, rule: ?*Rule) void {
        const own = rule orelse return self.dropEdits();
        if (!mayBeWritten(own)) return self.noteEdit(own, false);
        // Script has its object, and may give it another selector now, of which the
        // sheet would not hear: one with the selector that it has is noted.
        const same = self.withSelectorOf(own) orelse return self.dropEdits();
        defer same.unref();
        self.noteEdit(same, false);
    }

    /// A rule of the same selector as `rule` and nothing else; null for a rule that is
    /// more than one style rule.
    fn withSelectorOf(self: *SheetRecord, rule: *Rule) ?*Rule {
        if (rule.data != .style or rule.data.style.children.items.len != 0) return null;
        const text = std.mem.concat(self.allocator, u8, &.{ rule.prelude, " {}" }) catch return null;
        defer self.allocator.free(text);
        return @import("sheet_text.zig").one(.{ .parse = .{ .allocator = self.allocator, .quirks = self.mode.quirks } }, text) catch null;
    }

    /// Whether script has the object of `rule`, or that of its style, which leads to the rule's (`parentRule`), or one of a rule in it.
    fn mayBeWritten(rule: *Rule) bool {
        if (rule.object != null or rule.style_object != null) return true;
        if (rule.children()) |children| for (children.items) |child| if (mayBeWritten(child)) return true;
        return false;
    }

    /// The sheet applies elsewhere, or not at all, and its rules are what they
    /// were: its media, its disabled flag.
    pub fn flagsChanged(self: *SheetRecord) void {
        self.dropEdits();
        // (So the index of the rules is too.)
        if (self.compiled_version == self.contents_version) self.compiled_version +%= 1;
        self.contents_version +%= 1;
        self.tellDocument();
    }

    fn tellOfChange(self: *SheetRecord) void {
        self.leaveSame();
        self.written = true;
        self.contents_version +%= 1;
        self.tellDocument();
    }

    fn tellDocument(self: *SheetRecord) void {
        @import("resource_loading.zig").sheetChanged(self);
        @import("engine.zig").animationsSheetChanged(self);
    }

    /// The rules are the sheet's own from here, and need not be what its text
    /// said.
    fn leaveSame(self: *SheetRecord) void {
        if (self.found_in) |places| {
            self.found_in = null;
            places.forget(self.text_key);
        }
        if (self.same) |same| {
            self.same = null;
            same.release();
        }
    }

    /// Whether it is known that no @import stands in the text (text_sheets.mayShare).
    pub fn importsNothing(self: *const SheetRecord) bool {
        return self.same != null or self.found_in != null;
    }

    /// The sheet has its rules and their index for itself from here, and shares
    /// them with none that comes, though nobody changed it (engine.zig
    /// `sheetsStandAlone`). `instance` is an object of the realm url()s are
    /// parsed in.
    pub fn standAlone(self: *SheetRecord, instance: *runtime.Instance) Allocator.Error!void {
        if (self.same != null) _ = try self.rulesOf(instance);
        // (One that nobody shares them with any more took them, and their index.)
        const other_index = self.same != null;
        self.leaveSame();
        if (!other_index) return;
        self.contents_version +%= 1;
        self.tellDocument();
    }

    /// Whether script has an object of one of the rules, beside the one that
    /// lists them.
    pub fn hasRuleObjects(self: *const SheetRecord) bool {
        return self.views.items.len != @intFromBool(self.list != null);
    }

    /// The rules, their index and what is not read of the text yet are `to`'s,
    /// a sheet of the same text that has none. No object of a rule is there.
    pub fn giveRules(self: *SheetRecord, to: *SheetRecord) void {
        invariant.assert(!self.hasRuleObjects() and to.rules == null and to.compiled == null and self.import_slots.items.len == 0 and self.edits == null, @src());
        if (to.text) |old| to.allocator.free(old);
        to.text = self.text;
        self.text = null;
        to.rules = self.rules;
        self.rules = null;
        if (to.rules) |list| for (list.items) |rule| {
            rule.parent_sheet = to;
        };
        if (self.compiled_version == self.contents_version) {
            to.compiled = self.compiled;
            to.compiled_version = to.contents_version;
            self.compiled = null;
        }
        self.dropCompiled();
        to.unsaid = self.unsaid;
        to.said = self.said;
        if (self.namespaces) |map| map.release();
        self.namespaces = null;
        self.namespaces_version = 0;
    }

    /// What of `open` a rule of the sheet says. All are asked, until it is known that none does.
    pub fn says(self: *SheetRecord, open: Says) callconv(hot) Says {
        if (builtin.mode != .debug and self.same == null and self.import_slots.items.len == 0 and open.without(self.unsaid).without(self.said).isNone()) return open.of(self.said);
        return self.ask(open);
    }

    fn ask(self: *SheetRecord, open: Says) Says {
        if (self.same) |same| return same.says(open);
        if (builtin.mode == .debug and self.isSmall() and !sheet_says.ofOwn(self, open.of(self.unsaid)).isNone()) invariant.fail(@src(), "a rule says what every rule of its sheet is said not to");
        var found = open.of(self.said);
        const left = open.without(self.unsaid).without(found);
        if (!left.isNone()) {
            const new = sheet_says.ofOwn(self, left);
            // (Not while it is said of the text, which is not read as the rules will be: a name with an escape in it.)
            if (self.rules != null) {
                self.unsaid = self.unsaid.with(left.without(new));
                self.said = self.said.with(new);
            }
            found = found.with(new);
        }
        // The sheet of an @import comes later, and changes by itself: it is asked each time, and has its own answer.
        for (self.import_slots.items) |slot| if (slot) |rule| if (rule.data.import.child) |child| {
            const open_still = open.without(found);
            if (open_still.isNone()) break;
            found = found.with(child.says(open_still));
        };
        return found;
    }

    /// Debug: whether every rule is asked again to hold a kept answer to it. A
    /// test counts what a rule costs beside many more than these.
    fn isSmall(self: *const SheetRecord) bool {
        return if (self.rules) |list| list.items.len <= 64 else true;
    }

    /// Whether a rule of the sheet may load a resource.
    pub fn mayLoad(self: *SheetRecord) bool {
        return self.says(.{ .loads = true }).loads;
    }

    /// The media changed (the owner's media attribute, MediaList).
    pub fn setMedia(self: *SheetRecord, text: []const u8) Allocator.Error!void {
        const copy = try self.allocator.dupe(u8, text);
        if (self.media_is_own) self.allocator.free(self.media_text);
        self.media_text = copy;
        self.media_is_own = true;
        if (self.media) |*m| m.deinit();
        self.media = null;
        self.media_parsed = false;
        self.flagsChanged();
    }

    /// The parsed media list (empty when the text is).
    pub fn mediaList(self: *SheetRecord) ?*const MediaQueryList {
        if (!self.media_parsed) {
            self.media_parsed = true;
            if (std.mem.trim(u8, self.media_text, " \t\n\r\x0c").len != 0) {
                self.media = MediaQueryList.parse(self.allocator, self.media_text) catch null;
            }
        }
        return if (self.media) |*m| m else null;
    }

    /// Whether the sheet's media matches (an empty media list matches).
    pub fn mediaMatches(self: *SheetRecord, values: *const MediaValues) bool {
        const media = self.mediaList() orelse return true;
        return media.matches(values);
    }

    /// The options the sheet's text and rules are parsed with; `context`
    /// lives as long as the parse.
    pub fn parseOptions(self: *const SheetRecord, context: *const UrlContext) css.properties.ParseOptions {
        return .{ .allocator = self.allocator, .quirks = self.mode.quirks, .url_resolver = context.resolver() };
    }

    /// A rule's text, or a small sheet's, is looked at for what in it may name a resource.
    const one_look = 512;

    /// CSS Values 4 §4.5.4: the declaring sheet supplies referrer metadata.
    /// Capture it at the parse, after a fetched sheet's response policy has
    /// arrived. This owned reference lives through the synchronous parse;
    /// each resulting URL keeps its own reference independently of the sheet.
    pub fn resourceSource(self: *const SheetRecord, text: []const u8) Allocator.Error!?*css.style_values.ResourceSource {
        // Of a whole sheet only its functions are asked for: what they are costs its tokens, many times what one source does (GitHub #1042).
        if (std.mem.indexOfScalar(u8, text, '(') == null) return null;
        if (text.len <= one_look and !@import("resource_loading.zig").sheetTextMayHaveResources(text)) return null;
        return try css.style_values.ResourceSource.create(self.allocator, .{
            .base_url = self.base_url,
            .referrer = self.location,
            .referrer_policy = switch (self.referrer_policy) {
                .empty => "",
                .no_referrer => "no-referrer",
                .no_referrer_when_downgrade => "no-referrer-when-downgrade",
                .same_origin => "same-origin",
                .origin => "origin",
                .strict_origin => "strict-origin",
                .origin_when_cross_origin => "origin-when-cross-origin",
                .strict_origin_when_cross_origin => "strict-origin-when-cross-origin",
                .unsafe_url => "unsafe-url",
            },
            .origin_clean = self.origin_clean,
        });
    }

    /// The URL context for this sheet's url()s, the URL parser run on
    /// `instance`.
    pub fn urlContext(self: *const SheetRecord, instance: *runtime.Instance) UrlContext {
        return .{ .instance = instance, .base = self.base_url };
    }

    /// CSSOM "CSS rules": parsed from the kept text on first use.
    /// `instance` is an object of the realm url()s are parsed in.
    pub fn rulesOf(self: *SheetRecord, instance: *runtime.Instance) Allocator.Error!*std.ArrayList(*Rule) {
        var context = self.urlContext(instance);
        return self.rulesWith(self.parseOptions(&context));
    }

    pub fn rulesWith(self: *SheetRecord, options: css.properties.ParseOptions) Allocator.Error!*std.ArrayList(*Rule) {
        if (self.rules) |*list| return list;
        if (self.same) |same| {
            try same.giveTo(self);
            if (self.rules) |*list| return list;
        }
        const source = try self.resourceSource(self.text orelse "");
        defer if (source) |value| value.unref();
        var sourced = options;
        sourced.resource_source = source;
        var list: std.ArrayList(*Rule) = .empty;
        errdefer {
            for (list.items) |r| r.unref();
            list.deinit(self.allocator);
        }
        var slots: std.ArrayList(?*Rule) = .empty;
        errdefer {
            for (slots.items) |slot| if (slot) |r| r.unref();
            slots.deinit(self.allocator);
        }
        // Retain raw stylesheet source text only while DevTools has adopted a
        // Browser (`titlesObserved`), so `CSS.getStyleSheetText` and source
        // line ranges work with zero memory overhead on normal pages.
        const observed = inspector_probes.titlesObserved();
        const asks = try rules_mod.readSheet(.{ .parse = sourced }, self.text orelse "", if (observed) .borrowed else .given, &list, &slots);
        for (list.items) |r| r.parent_sheet = self;
        self.rules = list;
        self.import_slots = slots;
        if (!observed) {
            // (The rules have it, for what nobody asked of them yet: SheetSource.)
            if (!asks.has_text) if (self.text) |t| self.allocator.free(t);
            self.text = null;
        }
        self.noteAsks(asks);
        return &self.rules.?;
    }

    /// The CURRENT sheet's bindings, borrowed. Pending declarations and
    /// ParseContext retain their snapshot when CSSOM changes this sheet.
    pub fn namespaceMap(self: *SheetRecord, instance: *runtime.Instance) Allocator.Error!?*css.namespace_map.NamespaceMap {
        const list = try self.rulesOf(instance);
        if (self.namespaces_version == self.contents_version) return self.namespaces;
        const current = try rules_mod.namespaceMap(self.allocator, list.items);
        if (self.namespaces) |old| old.release();
        self.namespaces = current;
        self.namespaces_version = self.contents_version;
        return current;
    }

    /// CSSOM "set sheet's CSS rules to rules" (replace(), replaceSync()):
    /// the old rules lose their parent sheet.
    pub fn setRules(self: *SheetRecord, new_rules: std.ArrayList(*Rule), asks: rules_mod.Asks) void {
        if (self.rules) |*list| {
            @import("font_loading.zig").disconnectRules(list.items);
            for (list.items) |r| {
                r.parent_sheet = null;
                r.unref();
            }
            list.deinit(self.allocator);
        }
        if (self.text) |t| self.allocator.free(t);
        self.text = null;
        for (new_rules.items) |r| r.parent_sheet = self;
        self.rules = new_rules;
        self.noteAsks(asks);
        self.dropEdits();
        self.tellOfChange();
    }

    /// Every rule of the sheet is new, and `asks` is what they said when they were made. (While its text is kept that is asked first, and an
    /// @import's sheet comes later: `mayLoad`.)
    fn noteAsks(self: *SheetRecord, asks: rules_mod.Asks) void {
        const certain = self.text == null and self.import_slots.items.len == 0;
        self.unsaid = if (certain) rules_mod.Asks.of_each_rule.without(asks.says) else .{};
        self.said = .{};
    }

    /// How many CSS rules the sheet has. Those of a text that several sheets
    /// have are counted where they are, and not made for this one.
    pub fn ruleCount(self: *SheetRecord, instance: *runtime.Instance) Allocator.Error!usize {
        if (self.rules == null) if (self.same) |same| {
            var context = self.urlContext(instance);
            return (try same.read.rulesWith(self.parseOptions(&context))).items.len;
        };
        return (try self.rulesOf(instance)).items.len;
    }

    fn dropCompiled(self: *SheetRecord) void {
        if (self.compiled) |c| c.destroy();
        self.compiled = null;
    }

    /// Whether a rule of it, or of one that it imports, may be an @view-transition rule. Asked of each page that is left, so nothing is parsed or compiled for it: "no" is certain, and of a text that
    /// nobody has read it is enough that the name is not in it, nor an escape that could spell it.
    pub fn mayAskForTransition(self: *const SheetRecord) bool {
        for (self.import_slots.items) |slot| if (slot) |rule| if (rule.data.import.child) |child| if (child.mayAskForTransition()) return true;
        const read = if (self.same) |same| same.read else self;
        if (self.isIndexed()) return read.compiled.?.view_transition_rules.items.len != 0;
        if (read.rules) |list| return for (list.items) |rule| {
            if (holdsTransitionRule(rule)) break true;
        } else false;
        const text = read.text orelse return false;
        return std.mem.indexOfScalar(u8, text, '\\') != null or std.ascii.findIgnoreCase(text, "@view-transition") != null;
    }

    fn holdsTransitionRule(rule: *Rule) bool {
        if (rule.data == .view_transition) return true;
        const children = rule.children() orelse return false;
        return for (children.items) |child| {
            if (holdsTransitionRule(child)) break true;
        } else false;
    }

    /// The sheet's rules, compiled for matching (and parsed first, if they
    /// are not yet), made again when the rules have changed.
    pub fn contentsOf(self: *SheetRecord, options: css.properties.ParseOptions) Allocator.Error!*Contents {
        if (self.same) |same| return same.read.contentsOf(options);
        if (self.compiled) |c| if (self.compiled_version == self.contents_version) return c;
        self.dropCompiled();
        const list = try self.rulesWith(options);
        self.compiled = try Contents.compile(self.allocator, list.items, .{ .quirks = self.mode.quirks });
        self.compiled_version = self.contents_version;
        return self.compiled.?;
    }

    /// The import at `index` was fetched: `child` is its sheet (the hold is
    /// taken). Its rule is the one parsed at that index, still in the rules
    /// or not; with none (CSS dropped it), the sheet goes.
    pub fn attachImport(self: *SheetRecord, options: css.properties.ParseOptions, index: usize, child: *SheetRecord) Allocator.Error!void {
        _ = self.rulesWith(options) catch |err| {
            child.unref();
            return err;
        };
        const rule = (if (index < self.import_slots.items.len) self.import_slots.items[index] else null) orelse return child.unref();
        const import = &rule.data.import;
        if (import.child) |old| {
            old.owner_rule = null;
            old.unref();
        }
        import.child = child;
        child.owner_rule = rule;
        self.changed();
    }

    /// The import reached by `path` (indices of @import rules, outermost
    /// first), or null.
    pub fn importAt(self: *SheetRecord, path: []const u32) ?*SheetRecord {
        var record: *SheetRecord = self;
        for (path) |index| {
            if (index >= record.import_slots.items.len) return null;
            const rule = record.import_slots.items[index] orelse return null;
            record = rule.data.import.child orelse return null;
        }
        return record;
    }
};

/// What a MediaList is a view of: a sheet's media, or an @media or
/// @import rule's media query list. Held by the MediaList.
pub const MediaOf = union(enum) {
    sheet: *SheetRecord,
    rule: *Rule,
};

/// What a CSSRuleList lists: a sheet's CSS rules, or a group rule's child
/// CSS rules. Held by the list.
pub const RulesOf = union(enum) {
    sheet: *SheetRecord,
    rule: *Rule,
};

/// A layer that a sheet declares. It has its own name alone, and not those of what it stands in, which would be as much as the square of the sheet.
pub const Layer = struct {
    parent: LayerOf,
    /// Empty for one without a name, which is none but itself. OWNED by its `Contents`.
    name: []const u8,

    /// What a layer is found by.
    pub const Key = struct { parent: LayerOf, name: []const u8 };

    pub fn Map(comptime Value: type) type {
        return std.HashMapUnmanaged(Key, Value, struct {
            pub fn hash(_: @This(), key: Key) u64 {
                return std.hash.Wyhash.hash(@backingInt(key.parent), key.name);
            }

            pub fn eql(_: @This(), a: Key, b: Key) bool {
                return a.parent == b.parent and std.mem.eql(u8, a.name, b.name);
            }
        }, std.hash_map.default_max_load_percentage);
    }
};

/// A layer of a sheet, an index into `Contents.layers`, or none, in no more room than the number: a sheet may have a hundred thousand rules.
pub const LayerOf = enum(u32) {
    none = std.math.maxInt(u32),
    _,

    pub fn of(at: ?u32) LayerOf {
        return @fromBackingInt(at orelse return .none);
    }

    pub fn index(self: LayerOf) callconv(hot) ?u32 {
        return if (self == .none) null else @backingInt(self);
    }
};

/// One complex selector of a style rule: what the cascade matches.
pub const RuleData = struct {
    complex: *const selector.ComplexSelector,
    specificity: css.cascade.Specificity,
    /// The rule's declarations, which may be in the sheet's text still (`declarations`).
    block: *const DeclarationBlock,
    /// The rule's position among the sheet's rules (order of appearance): it is `Contents.style_rules`' at that place.
    position: u32,
    /// The rule's layer.
    layer: LayerOf,
    /// The innermost @media condition around the rule, an index into
    /// `Contents.conditions`; null for none.
    condition: ?u32,
    /// The pseudo-element the rule styles: the one the subject compound
    /// names - for ::slotted() and ::part(), the one after them - if any.
    pseudo: ?[]const u8,
    /// The rule is inside an @starting-style rule: it applies only to the
    /// starting style (CSS Transitions 2 3.3).
    starting: bool = false,
    /// The innermost @scope rule around the rule, an index into
    /// `Contents.scopes`: a scoped style rule (Cascade 6 3.5.3). Null for
    /// every rule outside @scope, which matching checks first and nothing
    /// else.
    scope: ?u32 = null,
    /// Where the root of that scope is, by the rule's own selector; `.above` only where the subject compound names no :scope of its own, so that it is asked
    /// before any scope is looked for (engine.zig mayBeInScope).
    scope_root: selector.nesting.RootPlace = .unknown,
    /// The ids, classes and type names its ancestor compounds require
    /// (ancestor_filter.Hashes): what the update walk's ancestor filter
    /// rejects it on before it is matched ([ruling load119-34]).
    ancestor_hashes: ancestor_filter.Hashes = .{},
    /// What its bucket proves of its subject compound (`Cover`): 0 when
    /// the compound is matched in full.
    cover: u8 = 0,
    /// The states that its subject has to be in.
    own_states: @import("../selector_matching.zig").OwnStates = .{},

    /// `block`, read now if nobody asked for it before: what a rule of `contents` that matches is asked for (GitHub #1080).
    pub inline fn declarations(self: *const RuleData, contents: *const Contents) Allocator.Error!*const DeclarationBlock {
        if (self.block.kind.unread) _ = try contents.style_rules.items[self.position].block();
        return self.block;
    }
};

/// Bucket coverage (lane sel667, GitHub #667, [ruling sel667-1] B2c;
/// Blink's RuleData::ComputeEntirelyCoveredByBucketing with
/// ElementRuleCollector accepting a covered rule with no SelectorChecker
/// call, rule_set.cc and element_rule_collector.cc; WebKit's
/// RuleData::matchBasedOnRuleHash, RuleData.cpp and
/// ElementRuleCollector::ruleMatches). A rule whose subject compound is
/// exactly the key its bucket filed it under - one class, one ID, one type
/// selector written in lowercase in any namespace, or `*` - and at most the
/// HTML namespace its sheet declares as the default (html.css) is matched by
/// any element that bucket gives it to, when the element's own facts say the
/// key was compared exactly:
/// - a class or an ID, where the sheet's names are written as the document
///   compares them (`Contents.findsByName`): the bucket looked the element's
///   token up, in ASCII lower case for a document in quirks mode;
/// - a type when the element's local name has no ASCII upper case: the
///   bucket compared its lowercase (an element named `FOO` in another
///   namespace, or an HTML element made as `DIV`, must still fail `foo`);
/// - `*` always;
/// - the HTML namespace when the element is an HTML element.
/// A rule stores the facts it needs (`needs`); a resolution the facts its
/// element has (`allows`); the rule is covered when `needs` is non-zero and
/// within `allows`. Never an attribute selector (case and namespace rules,
/// as Blink), never a scoped rule, never a pseudo-element rule.
pub const Cover = struct {
    pub const class_or_id: u8 = 1 << 0;
    pub const lowercase_type: u8 = 1 << 1;
    pub const universal: u8 = 1 << 2;
    pub const html: u8 = 1 << 3;

    /// Whether a rule needing `needs` is covered for an element whose
    /// facts grant `granted` (`allows`).
    pub inline fn covers(needs: u8, granted: u8) bool {
        return needs != 0 and needs & ~granted == 0;
    }

    /// What an element of these facts allows, in a sheet whose names it is
    /// found by.
    pub fn allows(local_name_lowercase: bool, is_html: bool) u8 {
        var bits: u8 = universal | class_or_id;
        if (local_name_lowercase) bits |= lowercase_type;
        if (is_html) bits |= html;
        return bits;
    }

    /// What `compound` needs to be covered when its bucket's key is `key`
    /// of `kind` (null kind: the universal bucket), or 0.
    pub fn needsOf(compound: *const selector.CompoundSelector, kind: ?BucketKey.Kind, key: []const u8) u8 {
        var needs: u8 = 0;
        var keyed = false;
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .NamespaceURI => |constraint| {
                // Infra's interned HTML namespace string (selector.parser
                // interns the six named namespaces): an HTML element.
                const html_namespace: []const u8 = @import("infra").namespaces.HTML_NAMESPACE;
                if (constraint.uri.ptr != html_namespace.ptr or needs & html != 0) return 0;
                needs |= html;
            },
            .Class => |class| {
                if (keyed or kind != .class or !std.mem.eql(u8, class.class_name, key)) return 0;
                keyed = true;
                needs |= class_or_id;
            },
            .Id => |id| {
                if (keyed or kind != .id or !std.mem.eql(u8, id.id, key)) return 0;
                keyed = true;
                needs |= class_or_id;
            },
            .Type => |t| {
                if (keyed or kind != .tag or t.namespace != .any or t.lower_name.ptr != t.tag_name.ptr or !std.mem.eql(u8, t.lower_name, key)) return 0;
                keyed = true;
                needs |= lowercase_type;
            },
            .Universal => |u| {
                if (keyed or kind != null or u.namespace != .any) return 0;
                keyed = true;
                needs |= universal;
            },
            else => return 0,
        };
        // The default namespace alone (an implied `*`): `*` under it.
        if (!keyed) {
            if (kind != null or needs != html) return 0;
            needs |= universal;
        }
        return needs;
    }
};

/// An @scope rule (Cascade 6 3.5): its boundaries' selectors, in the rule
/// tree, and the @scope rule around it (3.5.5 "Scope Nesting": its
/// <scope-start> is matched relative to that rule's scoping roots).
pub const ScopeData = struct {
    /// <scope-start>; null: the implicit scope (3.5.4, the owner node's
    /// parent element, the shadow host, or the tree's root).
    start: ?*const selector.SelectorList,
    /// <scope-end>; null: no scoping limits.
    end: ?*const selector.SelectorList,
    parent: ?u32,
};

/// One conditional group rule around a rule: an @media rule's list, or an
/// @container rule's conditions (CSS Conditional 5 5.4), in the rule tree.
pub const Condition = struct {
    /// The @media rule's list, with a count; null for an @container rule.
    media: ?*rules_mod.SharedMedia = null,
    /// The @container rule's conditions, compiled for evaluation when the
    /// sheet is (OWNED: Contents.destroy frees it); null for an @media rule.
    container: ?*css.container_queries.Compiled = null,
    parent: ?u32,
    /// Whether it is an @container rule or stands in one: what it comes to depends on the element.
    asks_container: bool = false,
    /// Whether it and every @media rule around it held for the values the buckets were filed for (`Contents.fileFor`).
    held: bool = true,
};

/// The element whose style is being resolved, as an @container condition
/// asks (CSS Conditional 5 5.4: "filtered by its condition to only match
/// when the container query is true for their element's query container"):
/// `holds` selects that element's query container for the condition and
/// evaluates the query against it.
pub const ContainerQueries = struct {
    context: *anyopaque,
    holds: *const fn (context: *anyopaque, conditions: *const css.container_queries.Compiled) bool,
};

/// A CSS-connected font rule and its existing conditional-rule chain.
/// The rule tree owns the rule; this index borrows it until recompilation.
pub const FontRuleData = struct {
    rule: *Rule,
    condition: ?u32,
    layer: ?u32,
};

pub const PageRuleData = struct { rule: *Rule, condition: ?u32, layer: ?u32 };

/// A valid @property and its enclosing media conditions. The rule tree owns
/// the record; this ordered index borrows it until recompilation.
pub const PropertyRuleData = struct { rule: *Rule, condition: ?u32, layer: ?u32 };

/// A @keyframes rule (CSS Animations 1 section 3) with its @media condition
/// and its layer, an index into `Contents.layers` (null unlayered): the
/// style engine picks the rule an animation-name refers to by layer order,
/// then order of appearance (Cascade 5 6.4: at-rules "use the layer order
/// when resolving collisions"). The rule tree owns the rule; this ordered
/// index borrows it until recompilation.
pub const KeyframesRuleData = struct { rule: *Rule, condition: ?u32, layer: ?u32 };

/// An @function rule (CSS Mixins 1 §2.1) with its @media condition and its
/// layer (an index into `Contents.layers`, null unlayered): the style
/// engine finds the rule a <dashed-function> names by layer order, then
/// order of appearance (§2.1.1: "the rule in the stronger cascade layer
/// wins, and rules defined later win within the same layer"). Its body's
/// declaration runs are `Contents.function_bodies[body_start..body_end]`.
/// The rule tree owns the rule; this index borrows it until recompilation.
pub const FunctionRuleData = struct { rule: *Rule, condition: ?u32, layer: ?u32, body_start: u32, body_end: u32 };

/// One CSSFunctionDeclarations run of an @function body, in order, with the
/// conditional rules around it inside the body (an index into
/// `Contents.conditions` whose chain stops at the function: the function's
/// own condition is its rule's). CSS Mixins 1 §4.1: "Conditional group
/// rules within @function are processed as normal" - evaluated when the
/// function is called (Blink FlattenFunctionBody; WebKit evaluates its
/// @container blocks at call time too).
pub const FunctionBodyEntry = struct { block: *const DeclarationBlock, condition: ?u32 };

/// An @import rule, as the cascade substitutes its sheet.
pub const ImportRule = struct {
    media: *const MediaQueryList,
    /// The rule's layer (`layer` / `layer(name)`), an index into `layers`.
    layer: ?u32,
    /// The sheet the loader fetched for it.
    child: ?*SheetRecord,
};

/// What gives the layers of a tree their order, as it comes in the sheet: a layer where it is named, an index into `Contents.layers`, with its conditions; and an @import, an index into `imports`, whose
/// own layers stand there.
pub const LayerUse = union(enum) {
    layer: struct { index: u32, condition: ?u32 },
    import: u32,
};

pub const Contents = struct {
    allocator: Allocator,
    /// The style rules indexed, in order (the tree holds them).
    style_rules: std.ArrayList(*Rule) = .empty,
    layer_uses: std.ArrayList(LayerUse) = .empty,
    /// CSS Font Loading 3 §4.2: font faces in stylesheet order. Empty
    /// until a font rule is compiled; ordinary sheets allocate nothing.
    font_rules: std.ArrayList(FontRuleData) = .empty,
    /// Its @page rules (page_rules.zig).
    page_rules: std.ArrayList(PageRuleData) = .empty,
    /// Its @font-feature-values rules (font_features.zig).
    feature_rules: std.ArrayList(KeyframesRuleData) = .empty,
    /// Properties and Values §2.1, the @property rules in order of appearance. (Of several for one name that of the last layer wins: Cascade 5 6.4.)
    property_rules: std.ArrayList(PropertyRuleData) = .empty,
    /// CSS Animations 1 §3: the @keyframes rules, in order of appearance.
    keyframes_rules: std.ArrayList(KeyframesRuleData) = .empty,
    /// Its @counter-style rules (CSS Counter Styles 3 2), found by name as those are.
    counter_style_rules: std.ArrayList(KeyframesRuleData) = .empty,
    /// Its @position-try rules (CSS Anchor Positioning 1 6.4), found by name as those are.
    position_try_rules: std.ArrayList(KeyframesRuleData) = .empty,
    /// Its @view-transition rules (View Transitions 2 8.3).
    view_transition_rules: std.ArrayList(KeyframesRuleData) = .empty,
    /// CSS Mixins 1 §2.1: the @function rules, in order of appearance, and
    /// their bodies' declaration runs.
    function_rules: std.ArrayList(FunctionRuleData) = .empty,
    function_bodies: std.ArrayList(FunctionBodyEntry) = .empty,
    rules: std.ArrayList(RuleData) = .empty,
    /// What their selectors name, once a style walk asked (`readNames`).
    names: Names = .{},
    names_read: bool = false,
    /// Whether one of them names the style attribute.
    names_style: bool = false,
    /// The last of its document's gatherings of names that came by
    /// (`isNewTo`). An author's sheet's alone: every thread reads the user
    /// agent's.
    gathered: u32 = 0,
    conditions: std.ArrayList(Condition) = .empty,
    /// The sheet's layers, in order of first declaration: each behind the one that it stands in.
    layers: std.ArrayList(Layer) = .empty,
    imports: std.ArrayList(ImportRule) = .empty,
    /// The @scope rules, in order (RuleData.scope indexes this).
    scopes: std.ArrayList(ScopeData) = .empty,
    /// The sheet's default namespace is HTML's: it matches HTML elements
    /// only (stated in the file comment).
    html_only: bool = false,
    /// Some style rule is inside an @starting-style rule (RuleData.starting).
    starting_rules: bool = false,
    /// A global at-rule the sheet keeps no list of - @font-feature-values,
    /// @counter-style, @font-palette-values, @view-transition, @position-try,
    /// @page: a change of this sheet reaches every style
    /// (StyleEngine.restyleChanged, [ruling load119-26]).
    other_global_rules: bool = false,
    /// `facts`, once asked.
    known_facts: ?Facts = null,
    /// The rules that can match, by a key of the element. Which of `rules` are in them `filed` says.
    buckets: Buckets,
    filed: Filed = .not_yet,
    /// The media values that `rules_that_hold` were filed for.
    filed_for: MediaValues = .{},
    /// Whether the buckets have IDs and classes in ASCII lower case, as a
    /// document in quirks mode compares them (Selectors 4 6.6, 6.7): they
    /// were filed for one. The names of the elements of such a document
    /// are looked up in lower case too (`ElementKeys`), so a rule is a
    /// candidate of the elements that have its class, in any case of its
    /// letters, and of no other: every rule with a class or an ID was one of
    /// every element's before (GitHub #1087).
    ///
    /// Blink and WebKit lower the names of a quirks document's sheets as they
    /// parse them (CSSSelectorParser::ConsumeClass and ConsumeId) and those of
    /// its elements when the attribute is set (Element::ClassAttributeChanged,
    /// SpaceSplitString::ShouldFoldCase); Gecko's tables of rules lower a key
    /// (stylo, selector_map.rs, MaybeCaseInsensitiveHashMap). A selector here
    /// keeps its names, which script reads, and the element's folded value is
    /// kept beside its value (attribute_values.Table.foldedOf).
    folds: bool = false,
    /// A sheet parsed on its own (`parse`: the UA sheet) owns its tree.
    owned_tree: ?std.ArrayList(*Rule) = null,

    pub const Filed = enum {
        /// None: the sheet has just been compiled, or there was no memory for its buckets.
        not_yet,
        /// All of them: of a sheet that every document of the process shares (the user agent's), and of one that styles another
        /// document's tree. Who looks at a candidate asks what is around it (`candidateHolds`).
        every_rule,
        /// Those whose @media rules hold for one document's values: `Condition.held`.
        rules_that_hold,
    };

    pub const Buckets = struct {
        id: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
        class: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
        tag: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
        attribute: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
        universal: std.ArrayList(u32) = .empty,
        pseudo: std.ArrayList(u32) = .empty,
        /// Those of them for the marker of a ::before or of an ::after (`styledPseudoElementOf`), which a request for one reads alone.
        nested: std.ArrayList(u32) = .empty,
        /// Those of them for the pseudo-elements of a view transition (CSS View Transitions 1 3.2), which a request for one reads alone: the ones that say one name by that, and the others. The sheet that a
        /// transition of fifty names makes has three hundred, and one pseudo-element in two hundred takes each.
        transition: std.ArrayList(u32) = .empty,
        transition_named: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
        /// Rules whose subject compound has ::slotted() (CSS Scoping 3.2.2),
        /// matched against the elements assigned to the sheet's slots.
        slotted: std.ArrayList(u32) = .empty,
        /// Rules whose subject compound has ::part() (CSS Shadow Parts
        /// 4.1), matched against the parts of the sheet's tree's hosts.
        part: std.ArrayList(u32) = .empty,
        /// Blink RuleSet::AddRule / WebKit RuleSet::addRule dedicated
        /// pseudo-class buckets: rules whose subject compound requires a
        /// top-level :autofill, :focus/:focus-visible, :root, or
        /// :link/:visited/:any-link stay out of `universal` (and out of
        /// id/class/attribute/tag buckets for :autofill, :focus and :root),
        /// so ordinary elements never evaluate them.
        autofill: std.ArrayList(u32) = .empty,
        focus: std.ArrayList(u32) = .empty,
        root: std.ArrayList(u32) = .empty,
        link: std.ArrayList(u32) = .empty,
        /// Rules whose subject compound requires :heading or :heading(n)
        /// and has no ID, class, attribute or type key: collected only for
        /// an HTML h1-h6 element, the only elements :heading matches (HTML
        /// 4.16.3) - WebKit's RuleSet heading bucket (RuleSet::
        /// addRuleToBucket: after tag, before universal). html.css has eight
        /// such rules, which every element tested before (lane sel667,
        /// GitHub #667, [ruling sel667-1] B2b).
        heading: std.ArrayList(u32) = .empty,
        /// Rules for elements of SVG's namespace with no other key: the user
        /// agent's `*:not(svg)`, which every HTML element was asked for.
        svg: std.ArrayList(u32) = .empty,
        /// The same for MathML's: the user agent's `mfrac > :nth-child(2)` and its like.
        mathml: std.ArrayList(u32) = .empty,
        /// The ::before, ::after and ::marker rules (also in `pseudo`),
        /// filed by their subject compound's ID, class, attribute name or
        /// type as an element's rules are: a request for one of those
        /// pseudo-elements, and the question whether a rule can match one
        /// at all, read only the rules the element's own keys select
        /// (Blink's RuleSet buckets a pseudo-element rule by its subject
        /// compound, rule_set.cc ExtractBestSelectorValues).
        generated: Keyed = .{},
        /// GitHub #667 ([ruling sel667-9] R3-6): a two-bit Bloom filter of
        /// each keyed map's keys, by the hash the maps probe with, made once
        /// the sheet is compiled (`Contents.compile`): an element key no
        /// filter holds skips its map's probe - most of an element's class,
        /// tag and attribute keys are in none of the user agent's maps, and
        /// an author sheet holds only its own class names. A sheet's contents
        /// never change after it is compiled.
        filters: KeyFilters = .{},
        /// The IDs and classes among the maps' keys that the sheet has with
        /// an upper-case letter, in lower case (`Contents.folds`); the others
        /// are the selectors' own.
        folded_names: std.ArrayList([]const u8) = .empty,
        /// Debug builds: the rules filed under a key their subject
        /// compound's :is() or :where() arguments share (`sharedArgumentKey`),
        /// or under the types of its arguments (`argumentTypes`), one entry
        /// after the other: style resolution checks that they match no element
        /// without the key, or without any of them (engine.checkArgumentKeyed).
        argument_keyed: if (builtin.mode == .debug) std.ArrayList(ArgumentKeyed) else void = if (builtin.mode == .debug) .empty else {},

        pub const ArgumentKeyed = struct { index: u32, key: BucketKey, generated: bool };

        /// Rules filed by a key of their subject compound.
        pub const Keyed = struct {
            id: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
            class: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
            tag: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
            attribute: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,
            universal: std.ArrayList(u32) = .empty,
            /// How many rules were filed here: a sheet with none answers
            /// every request at once (lane sel667, GitHub #667: the
            /// ::before/::after/::marker question is asked of every sheet for
            /// every element, and most author sheets have no such rule).
            filed: u32 = 0,
            /// Its maps' key filters (`KeyFilters`, R3-6), made at compile.
            filters: KeyFilters = .{},

            fn deinit(self: *Keyed, allocator: Allocator) void {
                inline for (.{ &self.id, &self.class, &self.tag, &self.attribute }) |map| {
                    var it = map.valueIterator();
                    while (it.next()) |list| list.deinit(allocator);
                    map.deinit(allocator);
                }
                self.universal.deinit(allocator);
            }

            /// Every rule a key of `element` selects, the universal ones
            /// first; every ID and class rule where `element` is not found by
            /// its names (`Contents.findsByName`).
            pub fn collect(self: *const Keyed, element: *const ElementKeys, by_name: bool, out: *std.ArrayList(u32), allocator: Allocator) Allocator.Error!void {
                if (self.filed == 0) return;
                try out.appendSlice(allocator, self.universal.items);
                if (!by_name) {
                    inline for (.{ &self.id, &self.class }) |map| {
                        var it = map.valueIterator();
                        while (it.next()) |list| try out.appendSlice(allocator, list.items);
                    }
                } else {
                    if (element.id.len != 0) if (getFiltered(&self.id, &self.filters.id, element.id, element.id_hash)) |list| try out.appendSlice(allocator, list.items);
                    try element.collectClasses(&self.class, &self.filters.class, out, allocator);
                }
                if (getFiltered(&self.tag, &self.filters.tag, element.local_name_lower, element.local_hash)) |list| try out.appendSlice(allocator, list.items);
                try element.collectAttributes(&self.attribute, &self.filters.attribute, out, allocator);
            }
        };

        fn deinit(self: *Buckets, allocator: Allocator) void {
            if (builtin.mode == .debug) self.argument_keyed.deinit(allocator);
            self.generated.deinit(allocator);
            inline for (.{ &self.id, &self.class, &self.tag, &self.attribute }) |map| {
                var it = map.valueIterator();
                while (it.next()) |list| list.deinit(allocator);
                map.deinit(allocator);
            }
            for (self.folded_names.items) |name| allocator.free(name);
            self.folded_names.deinit(allocator);
            self.universal.deinit(allocator);
            self.pseudo.deinit(allocator);
            self.nested.deinit(allocator);
            self.transition.deinit(allocator);
            {
                var it = self.transition_named.valueIterator();
                while (it.next()) |list| list.deinit(allocator);
                self.transition_named.deinit(allocator);
            }
            self.slotted.deinit(allocator);
            self.part.deinit(allocator);
            self.autofill.deinit(allocator);
            self.focus.deinit(allocator);
            self.root.deinit(allocator);
            self.link.deinit(allocator);
            self.heading.deinit(allocator);
            self.svg.deinit(allocator);
            self.mathml.deinit(allocator);
        }

        /// The rules for elements of a namespace with no other key.
        fn ofForeign(self: *const Buckets, foreign: Foreign) *const std.ArrayList(u32) {
            return switch (foreign) {
                .none => invariant.fail(@src(), "an element of no such namespace is asked for no rule of one"),
                .svg => &self.svg,
                .mathml => &self.mathml,
            };
        }
    };

    /// A sheet of its own: `text` parsed into a tree this owns, compiled.
    pub fn parse(allocator: Allocator, text: []const u8, options: struct { quirks: bool = false, url_resolver: ?UrlResolver = null, user_agent: bool = false }) Allocator.Error!*Contents {
        var tree: std.ArrayList(*Rule) = .empty;
        var tree_owned = true;
        defer if (tree_owned) {
            for (tree.items) |r| r.unref();
            tree.deinit(allocator);
        };
        try rules_mod.parseSheet(.{ .parse = .{ .allocator = allocator, .quirks = options.quirks, .url_resolver = options.url_resolver, .user_agent = options.user_agent } }, text, &tree, null);
        const self = try compile(allocator, tree.items, .{ .quirks = options.quirks });
        errdefer self.destroy();
        try self.fileAll();
        self.owned_tree = tree;
        tree_owned = false;
        return self;
    }

    /// The index of the rule tree `items` (the top-level rules of a sheet that was made with `mode`). No rule is filed yet (`fileFor`,
    /// `fileAll`).
    pub fn compile(allocator: Allocator, items: []const *Rule, mode: ParseMode) Allocator.Error!*Contents {
        const self = try allocator.create(Contents);
        self.* = .{ .allocator = allocator, .buckets = .{}, .folds = mode.quirks };
        errdefer self.destroy();
        // A list that grows as they come copies itself a dozen times, and what it leaves is new memory each time (GitHub #2263).
        var room: Compiler.Room = .{};
        room.add(items);
        try self.style_rules.ensureTotalCapacityPrecise(allocator, room.style_rules);
        try self.rules.ensureTotalCapacityPrecise(allocator, room.selectors);
        try self.conditions.ensureTotalCapacityPrecise(allocator, room.conditions);
        var compiler: Compiler = .{ .contents = self };
        defer compiler.named_layers.deinit(self.allocator);
        try compiler.ruleList(items, null, null);
        return self;
    }

    /// Have the buckets hold the rules that hold for `values`, one document's: those with no @media rule around them, or with ones that
    /// all match. The others are no element's candidates (GitHub #327): an atomic style sheet repeats a class for each width of the
    /// window, and every copy was looked at, and its query asked, for every element that has the class. An @container rule's stay, whose
    /// condition the element answers.
    ///
    /// `quirks`: that document is in quirks mode (`folds`).
    ///
    /// Asked whenever the active sheets are built, which another size of the window or another preference of the user brings about
    /// (StyleEngine.ensureActive). Nothing is filed anew where every answer is the one it was.
    ///
    /// Blink files the rules of an @media that matches, and drops a sheet's RuleSet when the result of one of its queries is another
    /// (rule_set.cc MatchMediaForAddRules); Gecko's CascadeData the same (stylist.rs media_feature_affected_matches). WebKit files what
    /// a query about the window decides too, and turns each of those rules on and off (RuleSet::evaluateDynamicMediaQueryRules,
    /// RuleData::isEnabled), which its loop over candidates asks. To file them anew costs no more than the sheet's first time, and a
    /// window changes its size seldom; a rule that is left out costs no element anything.
    pub fn fileFor(self: *Contents, values: *const MediaValues, quirks: bool) Allocator.Error!void {
        // The active sheets are built again for one sheet that comes too, beside others with thousands of queries.
        if (self.filed == .rules_that_hold and self.folds == quirks and self.filed_for.eql(values.*)) return;
        var moved = self.filed != .rules_that_hold or self.folds != quirks;
        self.folds = quirks;
        for (self.conditions.items) |*condition| {
            const around = if (condition.parent) |parent| self.conditions.items[parent].held else true;
            const held = around and if (condition.media) |media| media.list.matches(values) else true;
            if (held != condition.held) moved = true;
            condition.held = held;
        }
        if (moved) try self.file(.rules_that_hold);
        self.filed_for = values.*;
    }

    /// Have the buckets hold every rule.
    pub fn fileAll(self: *Contents) Allocator.Error!void {
        if (self.filed != .every_rule) try self.file(.every_rule);
    }

    fn file(self: *Contents, which: Filed) Allocator.Error!void {
        self.buckets.deinit(self.allocator);
        self.buckets = .{};
        // Without memory for all of them none is.
        self.filed = .not_yet;
        for (self.rules.items, 0..) |*rule, index| {
            if (which == .rules_that_hold) if (rule.condition) |condition| if (!self.conditions.items[condition].held) continue;
            try Filing.bucket(self, @intCast(index), rule);
        }
        self.buckets.filters = .of(&self.buckets);
        self.buckets.generated.filters = .of(&self.buckets.generated);
        self.filed = which;
        // What was said of the sheet is of the rules that were filed then: a component's ::before may be for a narrow window alone.
        if (self.known_facts == null) return;
        self.known_facts = null;
        _ = self.facts();
    }

    /// Have `names` say what the selectors of the rules name, whether or not the @media rules around them hold: read once, for as long
    /// as the index lives. The user agent's sheets, which every thread reads, are asked as they are made (ua_sheet.buildWith).
    pub fn readNames(self: *Contents) Allocator.Error!void {
        if (self.names_read) return;
        self.names = try .of(self.allocator, self.rules.items, self.scopes.items);
        self.names_read = true;
    }

    /// Whether the @media rules around `rule` hold, as far as the buckets were filed by them: false for a rule that is no element's
    /// candidate, until the media values are others.
    pub fn mayApply(self: *const Contents, rule: *const RuleData) bool {
        if (self.filed != .rules_that_hold) return true;
        return self.conditions.items[rule.condition orelse return true].held;
    }

    /// Whether the conditions around a candidate, `condition` the innermost, hold for the element `queries` answers for
    /// (`conditionHoldsFor`). Of a sheet that is filed by its media queries there is none to ask but of an @container.
    pub fn candidateHolds(self: *const Contents, condition: u32, values: *const MediaValues, queries: ?ContainerQueries) bool {
        if (self.filed != .rules_that_hold) return self.conditionHoldsFor(condition, values, queries);
        const innermost = &self.conditions.items[condition];
        if (builtin.mode == .debug) invariant.assert(innermost.held and self.conditionHolds(condition, values), @src());
        return !innermost.asks_container or self.conditionHoldsFor(condition, values, queries);
    }

    pub fn destroy(self: *Contents) void {
        const a = self.allocator;
        self.style_rules.deinit(a);
        self.font_rules.deinit(a);
        self.page_rules.deinit(a);
        self.feature_rules.deinit(a);
        self.property_rules.deinit(a);
        self.keyframes_rules.deinit(a);
        self.counter_style_rules.deinit(a);
        self.position_try_rules.deinit(a);
        self.view_transition_rules.deinit(a);
        self.function_rules.deinit(a);
        self.function_bodies.deinit(a);
        self.rules.deinit(a);
        self.names.deinit(a);
        for (self.conditions.items) |c| {
            if (c.media) |media| media.release();
            if (c.container) |compiled| {
                compiled.deinit();
                a.destroy(compiled);
            }
        }
        self.conditions.deinit(a);
        for (self.layers.items) |layer| a.free(layer.name);
        self.layers.deinit(a);
        self.layer_uses.deinit(a);
        self.imports.deinit(a);
        self.scopes.deinit(a);
        self.buckets.deinit(a);
        if (self.owned_tree) |*tree| {
            for (tree.items) |r| r.unref();
            tree.deinit(a);
        }
        a.destroy(self);
    }

    /// Whether this is the first time that `gathering`, which goes over every
    /// sheet of a document, comes by.
    pub fn isNewTo(self: *Contents, gathering: u32) bool {
        defer self.gathered = gathering;
        return self.gathered != gathering;
    }

    /// Whether the condition chain ending at `condition` holds, for a
    /// name-defining rule (@font-face, @property, @keyframes): an @container
    /// rule around it does not constrain it (CSS Conditional 5 5.4: "Global,
    /// name-defining at-rules ... defined inside container queries are not
    /// constrained by the container query conditions").
    pub fn conditionHolds(self: *const Contents, condition: ?u32, values: *const MediaValues) bool {
        var current = condition;
        while (current) |index| {
            const c = &self.conditions.items[index];
            if (c.media) |media| if (!media.list.matches(values)) return false;
            current = c.parent;
        }
        return true;
    }

    /// Whether another size of the viewport may choose other rules of the sheet, or of one that it imports.
    fn readsViewport(self: *const Contents) bool {
        for (self.conditions.items) |*c| if (c.media) |media| if (media.list.readsViewport()) return true;
        for (self.imports.items) |*import| if (import.media.readsViewport()) return true;
        return false;
    }

    /// What a document's sheets are asked together. A sheet's answers are kept
    /// beside it in each tree that has it (engine.zig `ActiveSheet.facts`), where
    /// they are read when it has left, and its rules may be freed.
    pub const Facts = packed struct(u64) {
        /// A rule styles ::before, ::after or ::marker, a ::first-letter or a ::first-line.
        generated: bool = false,
        /// Another size of the viewport may choose other rules.
        viewport: bool = false,
        /// A style rule is inside an @starting-style rule.
        starting: bool = false,
        /// A selector names the style attribute.
        style_attribute: bool = false,
        /// An @container asks for the value of a custom property.
        container_styles: bool = false,
        properties: bool = false,
        fonts: bool = false,
        /// A style may find a rule by a name (@keyframes, @property,
        /// @function), or one is of a kind that no list is kept of
        /// (`other_global_rules`). A face is found by the texts.
        named: bool = false,
        /// The pseudo-elements that its rules may make of an element of another
        /// tree: of the host of the tree that the sheet is in (`:host::before`), of
        /// what is in a slot there (`::slotted(b)::after`), of a part of a tree in it
        /// (`x-card::part(title)::before`). A rule counts wherever it holds, and
        /// whichever hosts, slots and parts it asks for: what is said of an element
        /// is more than what is matched, never less (`Cached.generated`).
        of_host: Generated = .{},
        of_slotted: Generated = .{},
        of_part: Generated = .{},
        /// A rule may give a pseudo-element beside ::before and ::after a
        /// picture (`Contents.pictured`).
        pictured: bool = false,
        /// A rule may give a ::marker another text than its item's, or letters of another size (`declaresLetters`).
        marker_letters: bool = false,
        /// A rule is for a ::first-letter or a ::first-line, whose font may be another than its text has.
        first_text: bool = false,
        _: u29 = 0,

        pub fn both(a: Facts, b: Facts) Facts {
            return @bitCast(@as(u64, @bitCast(a)) | @as(u64, @bitCast(b)));
        }
    };

    /// Whether an @scope here has no prelude: what its rules match goes by where
    /// the sheet's owner node stands (Cascade 6 3.5.4).
    pub fn isScopedByPlace(self: *const Contents) bool {
        for (self.scopes.items) |scope| if (scope.start == null) return true;
        return false;
    }

    pub fn facts(self: *Contents) Facts {
        if (self.known_facts) |known| return known;
        var container_styles = false;
        _ = self.asksContainersFor(&.{}, &container_styles);
        const known: Facts = .{
            .generated = self.stylesGenerated(),
            .viewport = self.readsViewport(),
            .starting = self.starting_rules,
            .style_attribute = self.names_style,
            .container_styles = container_styles,
            .properties = self.property_rules.items.len != 0,
            .fonts = self.font_rules.items.len != 0,
            .named = self.keyframes_rules.items.len != 0 or self.property_rules.items.len != 0 or self.function_rules.items.len != 0 or self.other_global_rules,
            .of_host = self.generatedBy(self.buckets.pseudo.items, .a_host),
            .of_slotted = self.generatedBy(self.buckets.slotted.items, .any),
            .of_part = self.generatedBy(self.buckets.part.items, .any),
            .pictured = self.pictured().count() != 0,
            .marker_letters = self.givesMarkersLetters(),
            .first_text = self.stylesPseudo("first-letter") or self.stylesPseudo("first-line"),
        };
        self.known_facts = known;
        return known;
    }

    fn stylesGenerated(self: *const Contents) bool {
        const b = &self.buckets;
        for ([_][]const u32{ b.pseudo.items, b.slotted.items, b.part.items }) |indices| for (indices) |index| {
            const p = self.rules.items[index].pseudo orelse continue;
            if (Generated.of(p) != Generated{}) return true;
        };
        return false;
    }

    /// The pseudo-elements beside ::before and ::after to which a rule here may
    /// give a picture.
    pub fn pictured(self: *const Contents) resource_loading.PicturedPseudos {
        var out: resource_loading.PicturedPseudos = .empty;
        const b = &self.buckets;
        for ([_][]const u32{ b.pseudo.items, b.slotted.items, b.part.items }) |indices| for (indices) |index| {
            const rule = &self.rules.items[index];
            const which = std.meta.stringToEnum(resource_loading.PicturedPseudo, rule.pseudo orelse continue) orelse continue;
            if (out.contains(which)) continue;
            // One whose declarations nobody has read yet is asked by its text first: most have nothing in them that a picture could come from.
            if (rule.block.kind.unread) if (!(css.block_text.namesResource(self.style_rules.items[rule.position].unreadText(), true) orelse true)) continue;
            // (Where there is no memory to read them, it may.)
            if (resource_loading.mayBePictured(rule.declarations(self) catch return .full)) out.insert(which);
        };
        return out;
    }

    /// Whether a rule here is for the pseudo-element `name`.
    pub fn stylesPseudo(self: *const Contents, name: []const u8) bool {
        const b = &self.buckets;
        for ([_][]const u32{ b.pseudo.items, b.slotted.items, b.part.items }) |indices| for (indices) |index| {
            if (std.ascii.eqlIgnoreCase(self.rules.items[index].pseudo orelse continue, name)) return true;
        };
        return false;
    }

    fn givesMarkersLetters(self: *const Contents) bool {
        const b = &self.buckets;
        for ([_][]const u32{ b.pseudo.items, b.slotted.items, b.part.items }) |indices| for (indices) |index| {
            const rule = &self.rules.items[index];
            if (!std.ascii.eqlIgnoreCase(rule.pseudo orelse continue, "marker")) continue;
            // (Where there is no memory to read them, it may.)
            if (declaresLetters(rule.declarations(self) catch return true)) return true;
        };
        return false;
    }

    /// The pseudo-elements that the rules `indices` make a box for, of those that may match a shadow host, or of all.
    fn generatedBy(self: *const Contents, indices: []const u32, comptime of: enum { a_host, any }) Generated {
        var found: Generated = .{};
        for (indices) |index| {
            const rule = &self.rules.items[index];
            const one: Generated = .of(rule.pseudo orelse continue);
            if (found.with(one) == found) continue;
            if (of == .a_host and !selector_matching.featurelessAllows(&rule.complex.compound)) continue;
            // (Where there is no memory to read its declarations, it may.)
            if (one.needsNoContent() or declaresContent(rule.declarations(self) catch return .all)) found = found.with(one);
        }
        return found;
    }

    /// Whether the condition chain ending at `condition` has an @container
    /// condition: what it holds for depends on the element.
    pub fn conditionReadsContainer(self: *const Contents, condition: ?u32) bool {
        var current = condition;
        while (current) |index| {
            const c = &self.conditions.items[index];
            if (c.container != null) return true;
            current = c.parent;
        }
        return false;
    }

    /// Whether an @container here asks for the value of one of `names`, by their
    /// hashes; `any`, whether one asks for any custom property.
    pub fn asksContainersFor(self: *const Contents, names: []const u32, any: *bool) bool {
        for (self.conditions.items) |c| if (c.container) |compiled| {
            if (compiled.asksFor(names)) return true;
            if (compiled.asked.names.len != 0) any.* = true;
        };
        return false;
    }

    /// Whether the condition chain ending at `condition` holds for a style
    /// rule matched against the element `queries` answers for: every @media
    /// list matches, and every @container condition is true for that
    /// element's query container (5.4: nested container queries "apply when
    /// all of the wrapping container queries are true for that element").
    pub fn conditionHoldsFor(self: *const Contents, condition: ?u32, values: *const MediaValues, queries: ?ContainerQueries) bool {
        var current = condition;
        while (current) |index| {
            const c = &self.conditions.items[index];
            if (c.media) |media| if (!media.list.matches(values)) return false;
            if (c.container) |conditions| {
                const q = queries orelse return false;
                if (!q.holds(q.context, conditions)) return false;
            }
            current = c.parent;
        }
        return true;
    }

    /// Whether the rules filed under an ID or a class are those that the
    /// names of `element`, in a document that is in quirks mode or not, are
    /// looked up for. Otherwise each of them is a candidate: of a sheet that
    /// is filed for a document in the other mode (the user agent's, and one
    /// that styles another document's tree), and where the element's names
    /// could not be read (`ElementKeys.names_unread`).
    pub inline fn findsByName(self: *const Contents, element: *const ElementKeys, quirks: bool) bool {
        return self.folds == quirks and !element.names_unread;
    }

    /// Whether any element's rule is filed under an ID or a class.
    inline fn hasNames(self: *const Contents) bool {
        return self.buckets.id.count() != 0 or self.buckets.class.count() != 0;
    }

    /// `name`, an ID or a class of a rule, as the buckets have it.
    fn nameKey(self: *Contents, name: []const u8) Allocator.Error![]const u8 {
        if (!self.folds) return name;
        for (name) |byte| {
            if (std.ascii.isUpper(byte)) break;
        } else return name;
        const lower = try std.ascii.allocLowerString(self.allocator, name);
        errdefer self.allocator.free(lower);
        try self.buckets.folded_names.append(self.allocator, lower);
        return lower;
    }

    /// The rules that can match an element with these id, classes, local
    /// name and attribute names (Blink's RuleSet buckets: a rule is filed
    /// under the most selective simple selector of its subject compound).
    /// `collectCandidates` for an element (no pseudo-element), as the bucket
    /// lists themselves (`CandidateLists`); false when they do not fit, or
    /// when the element is not found by its names, and `out` holds some of
    /// them.
    pub fn candidateLists(self: *const Contents, element: *const ElementKeys, quirks: bool, out: *CandidateLists) bool {
        if (!self.findsByName(element, quirks) and self.hasNames()) return false;
        if (!out.add(self.buckets.universal.items)) return false;
        if (element.is_autofilled and !out.add(self.buckets.autofill.items)) return false;
        if (element.is_focused and !out.add(self.buckets.focus.items)) return false;
        if (element.is_root and !out.add(self.buckets.root.items)) return false;
        if (element.is_link and !out.add(self.buckets.link.items)) return false;
        if (element.is_heading and !out.add(self.buckets.heading.items)) return false;
        if (element.foreign != .none and !out.add(self.buckets.ofForeign(element.foreign).items)) return false;
        const f = &self.buckets.filters;
        if (element.id.len != 0) if (getFiltered(&self.buckets.id, &f.id, element.id, element.id_hash)) |list| if (!out.add(list.items)) return false;
        if (self.buckets.class.count() != 0) {
            const tokens = element.classes orelse return false;
            for (tokens, 0..) |class, i| {
                const hash = if (element.class_hashes) |hashes| hashes[i] else null;
                if (getFiltered(&self.buckets.class, &f.class, class, hash)) |list| if (!out.add(list.items)) return false;
            }
        }
        if (getFiltered(&self.buckets.tag, &f.tag, element.local_name_lower, element.local_hash)) |list| if (!out.add(list.items)) return false;
        if (self.buckets.attribute.count() != 0) {
            if (!element.all_attribute_names) return false;
            for (element.attribute_names, 0..) |name, i| {
                const hash = if (element.attribute_hashes) |hashes| hashes[i] else null;
                if (getFiltered(&self.buckets.attribute, &f.attribute, name, hash)) |list| if (!out.add(list.items)) return false;
            }
        }
        return true;
    }

    /// The rules that a request for the pseudo-element `name` reads, one that makes no box of its own wherever a rule says so (`isGenerated`), or is in one that
    /// does. (A rule for any marker is none of the marker of a ::before: the matcher finds both names of a rule, and only one of them there.)
    pub fn pseudoRules(self: *const Contents, name: []const u8) []const u32 {
        return if (isNested(name)) self.buckets.nested.items else self.buckets.pseudo.items;
    }

    pub fn collectCandidates(self: *const Contents, element: *const ElementKeys, pseudo: ?[]const u8, quirks: bool, out: *std.ArrayList(u32), allocator: Allocator) Allocator.Error!void {
        const by_name = self.findsByName(element, quirks);
        if (pseudo) |name| {
            if (isGenerated(name)) return self.buckets.generated.collect(element, by_name, out, allocator);
            if (std.ascii.startsWithIgnoreCase(name, transition_prefix)) {
                try out.appendSlice(allocator, self.buckets.transition.items);
                if (self.buckets.transition_named.count() == 0) return;
                const open = std.mem.indexOfScalar(u8, name, '(') orelse return;
                if (name[name.len - 1] != ')') return;
                if (self.buckets.transition_named.getPtr(name[open + 1 .. name.len - 1])) |list| try out.appendSlice(allocator, list.items);
                return;
            }
            return out.appendSlice(allocator, self.pseudoRules(name));
        }
        try out.appendSlice(allocator, self.buckets.universal.items);
        // Dedicated pseudo-class buckets (Blink RuleSet::AddRule): :autofill
        // only on an element the autofill predicate matches (HTML 4.16.3,
        // the one selector matching reads); :focus/:focus-visible only when
        // focused; :root only on the document element; :link/:visited only
        // on link-capable elements with href.
        if (element.is_autofilled and self.buckets.autofill.items.len != 0) try out.appendSlice(allocator, self.buckets.autofill.items);
        if (element.is_focused and self.buckets.focus.items.len != 0) try out.appendSlice(allocator, self.buckets.focus.items);
        if (element.is_root and self.buckets.root.items.len != 0) try out.appendSlice(allocator, self.buckets.root.items);
        if (element.is_link and self.buckets.link.items.len != 0) try out.appendSlice(allocator, self.buckets.link.items);
        if (element.is_heading and self.buckets.heading.items.len != 0) try out.appendSlice(allocator, self.buckets.heading.items);
        if (element.foreign != .none) try out.appendSlice(allocator, self.buckets.ofForeign(element.foreign).items);
        if (!by_name) {
            inline for (.{ &self.buckets.id, &self.buckets.class }) |map| {
                var it = map.valueIterator();
                while (it.next()) |list| try out.appendSlice(allocator, list.items);
            }
        } else {
            if (element.id.len != 0) if (getFiltered(&self.buckets.id, &self.buckets.filters.id, element.id, element.id_hash)) |list| try out.appendSlice(allocator, list.items);
            try element.collectClasses(&self.buckets.class, &self.buckets.filters.class, out, allocator);
        }
        if (getFiltered(&self.buckets.tag, &self.buckets.filters.tag, element.local_name_lower, element.local_hash)) |list| try out.appendSlice(allocator, list.items);
        try element.collectAttributes(&self.buckets.attribute, &self.buckets.filters.attribute, out, allocator);
    }
};

/// What the names of all pseudo-elements of a view transition begin with.
const transition_prefix = "view-transition";

/// The bucket lists an element's candidates are read from in place (lane
/// sel667, GitHub #667, [ruling sel667-3] B3c; Blink's ElementRuleCollector::
/// CollectMatchingRulesForList walks each RuleSet bucket where it is), in
/// `collectCandidates`' order. More than `max` lists - an element of very
/// many classes - and the caller copies them through `collectCandidates`
/// instead.
pub const CandidateLists = struct {
    items: [max][]const u32 = undefined,
    len: u8 = 0,

    pub const max = 16;

    pub inline fn add(self: *CandidateLists, list: []const u32) bool {
        if (list.len == 0) return true;
        if (self.len == max) return false;
        self.items[self.len] = list;
        self.len += 1;
        return true;
    }

    pub fn lists(self: *const CandidateLists) []const []const u32 {
        return self.items[0..self.len];
    }
};

/// A bucket key with its hash, made once per resolution (`ElementKeys`):
/// every sheet's map is probed with it (lane sel667, GitHub #667, [ruling
/// sel667-1] B2a). The hash is std's StringContext's, so a probe finds what
/// `get` finds. Blink's and WebKit's RuleSet maps are keyed by AtomicString,
/// whose hash its StringImpl keeps; Stylo's by Atom.
const Hashed = struct { bytes: []const u8, hash: u64 };

const HashedContext = struct {
    pub fn hash(_: HashedContext, key: Hashed) u64 {
        return key.hash;
    }
    pub fn eql(_: HashedContext, a: Hashed, b: []const u8) bool {
        return std.mem.eql(u8, a.bytes, b);
    }
};

/// `map.get(bytes)`, with `bytes`'s hash when the caller made it (null:
/// hashed here). An empty map is answered without a hash.
/// GitHub #667 ([ruling sel667-9] R3-6): the keys of a sheet's four keyed
/// maps (Buckets.id, class, tag, attribute) as two-bit Bloom filters of 256
/// bits each, by `keyHash`: a key a filter does not hold is in no list of
/// its map, and is answered without a probe. Two bits from the hash's top
/// bytes, which the map's slot index (its low bits) does not use.
pub const KeyFilters = struct {
    id: KeyFilter = .{},
    class: KeyFilter = .{},
    tag: KeyFilter = .{},
    attribute: KeyFilter = .{},

    fn of(maps: anytype) KeyFilters {
        return .{ .id = .of(&maps.id), .class = .of(&maps.class), .tag = .of(&maps.tag), .attribute = .of(&maps.attribute) };
    }
};

pub const KeyFilter = struct {
    bits: [4]u64 = @splat(0),

    fn of(map: *const std.StringHashMapUnmanaged(std.ArrayList(u32))) KeyFilter {
        var filter: KeyFilter = .{};
        var it = map.keyIterator();
        while (it.next()) |key| filter.add(keyHash(key.*));
        return filter;
    }

    fn add(self: *KeyFilter, hash: u64) void {
        const a: u8 = @truncate(hash >> 56);
        const b: u8 = @truncate(hash >> 48);
        self.bits[a >> 6] |= @as(u64, 1) << @as(u6, @truncate(a));
        self.bits[b >> 6] |= @as(u64, 1) << @as(u6, @truncate(b));
    }

    pub inline fn mayHold(self: *const KeyFilter, hash: u64) bool {
        const a: u8 = @truncate(hash >> 56);
        const b: u8 = @truncate(hash >> 48);
        return (self.bits[a >> 6] >> @as(u6, @truncate(a))) & (self.bits[b >> 6] >> @as(u6, @truncate(b))) & 1 != 0;
    }
};

/// The namespaces whose elements have rules of the user agent's that name nothing else (`Buckets.svg`).
pub const Foreign = enum(u8) {
    none,
    svg,
    mathml,

    pub fn in(namespace: @import("../element_name.zig").Namespace) Foreign {
        return switch (namespace) {
            .svg => .svg,
            .mathml => .mathml,
            else => .none,
        };
    }

    fn of(uri: []const u8) Foreign {
        const namespaces = @import("infra").namespaces;
        return if (std.mem.eql(u8, uri, namespaces.SVG_NAMESPACE)) .svg else if (std.mem.eql(u8, uri, namespaces.MATHML_NAMESPACE)) .mathml else .none;
    }
};

/// A probe of `map` for `bytes` by its hash (`keyHash`, given or made here)
/// after `filter`: a key the filter does not hold is in no list.
inline fn getFiltered(map: *const std.StringHashMapUnmanaged(std.ArrayList(u32)), filter: *const KeyFilter, bytes: []const u8, hash: ?u64) ?std.ArrayList(u32) {
    if (map.count() == 0) return null;
    const h = hash orelse std.hash_map.hashString(bytes);
    if (!filter.mayHold(h)) {
        // Debug builds: a key the filter turns away is in no list.
        if (builtin.mode == .debug and map.getAdapted(Hashed{ .bytes = bytes, .hash = h }, HashedContext{}) != null)
            invariant.fail(@src(), "a sheet's key filter turned away a key its map holds");
        return null;
    }
    return map.getAdapted(Hashed{ .bytes = bytes, .hash = h }, HashedContext{});
}

/// The hash `getFiltered` probes with: std's StringContext's.
pub inline fn keyHash(bytes: []const u8) u64 {
    return std.hash_map.hashString(bytes);
}

/// What the buckets key on, of one element: in a document in quirks mode its
/// ID and its classes in ASCII lower case (`Contents.folds`).
pub const ElementKeys = struct {
    id: []const u8,
    class_name: []const u8,
    local_name_lower: []const u8,
    /// Lowercased attribute local names.
    attribute_names: []const []const u8,
    /// The ID or the classes are not here (no memory for them in lower case,
    /// or more classes in a quirks document than the engine's buffer has room
    /// for): every rule filed under an ID or a class is a candidate.
    names_unread: bool = false,
    /// False when `attribute_names` is not all of them (an element with
    /// more names than style resolution collects, or a name it cannot
    /// lowercase in its buffer): every rule filed under an attribute name
    /// is then a candidate (GitHub #425).
    all_attribute_names: bool = true,

    is_focused: bool = false,
    is_root: bool = false,
    is_link: bool = false,
    /// An HTML h1-h6 element: the heading bucket's rules are candidates.
    is_heading: bool = false,
    /// An element in SVG's namespace, or in MathML's.
    foreign: Foreign = .none,
    /// What the element allows bucket coverage to take (`Cover.allows`).
    cover_allows: u8 = 0,
    /// The keys' hashes (`keyHash`), made once for the element's whole
    /// resolution, every sheet's maps probed with them; null: hashed at
    /// each probe. `class_hashes` and `attribute_hashes` run beside
    /// `classes` and `attribute_names`.
    id_hash: ?u64 = null,
    local_hash: ?u64 = null,
    class_hashes: ?[]const u64 = null,
    attribute_hashes: ?[]const u64 = null,
    /// The element matches :autofill (HTML 4.16.3: an input the user agent
    /// autofilled), read through the same predicate selector matching uses
    /// (dom.html_pseudo_classes `.autofill`).
    is_autofilled: bool = false,
    /// The element's distinct class tokens, split once for its whole
    /// resolution - every sheet and every generated-content request reads
    /// them - from its class value's token list (attribute_values.Table
    /// ClassNames, the split DOM queries and class selectors share). Blink's
    /// ElementRuleCollector::CollectMatchingRules loops over
    /// `element.ClassNames()`, the element's SpaceSplitString split once per
    /// value, for each RuleSet's ClassRules (core/css/
    /// element_rule_collector.cc; read for the design). Null: no token list
    /// (no values table, more tokens than the engine's buffer), and
    /// `class_name` is split here (GitHub #119, [rulings load119-6, -7]).
    classes: ?[]const []const u8 = null,
    /// Debug builds: the values table's count of passes over class values'
    /// bytes (attribute_values.Table.class_scans), which every split of
    /// `class_name` here adds to - the tests that bound those passes see
    /// the candidate collection's too (GitHub #119, [ruling load119-7]).
    /// Null in every other build.
    class_scans: ?*usize = null,

    fn noteClassSplit(self: *const ElementKeys) void {
        if (self.class_name.len == 0) return;
        if (self.class_scans) |count| count.* += 1;
    }

    /// Whether the element carries `key` as collecting candidates reads it,
    /// from a sheet that it is found in by its names or not
    /// (`Contents.findsByName`). Debug builds' check of the rules filed by
    /// their :is() arguments' shared key (engine.checkArgumentKeyed).
    pub fn carries(self: *const ElementKeys, key: BucketKey, by_name: bool) bool {
        switch (key.kind) {
            .id => return !by_name or std.mem.eql(u8, self.id, key.value),
            .class => {
                if (!by_name) return true;
                if (self.classes) |tokens| {
                    for (tokens) |class| if (std.mem.eql(u8, class, key.value)) return true;
                    return false;
                }
                var words = std.mem.tokenizeAny(u8, self.class_name, " \t\n\r\x0c");
                while (words.next()) |class| if (std.mem.eql(u8, class, key.value)) return true;
                return false;
            },
            .attribute => {
                if (!self.all_attribute_names) return true;
                for (self.attribute_names) |name| if (std.mem.eql(u8, name, key.value)) return true;
                return false;
            },
            .tag => return std.mem.eql(u8, self.local_name_lower, key.value),
        }
    }

    /// Append the rules `attributes` files under the element's attribute
    /// names - all of them when the element's list is not complete.
    fn collectAttributes(self: *const ElementKeys, attributes: *const std.StringHashMapUnmanaged(std.ArrayList(u32)), filter: *const KeyFilter, out: *std.ArrayList(u32), allocator: Allocator) Allocator.Error!void {
        if (!self.all_attribute_names) {
            var it = attributes.valueIterator();
            while (it.next()) |list| try out.appendSlice(allocator, list.items);
            return;
        }
        if (attributes.count() == 0) return;
        for (self.attribute_names, 0..) |name, i| {
            const hash = if (self.attribute_hashes) |hashes| hashes[i] else null;
            if (getFiltered(attributes, filter, name, hash)) |list| try out.appendSlice(allocator, list.items);
        }
    }
    /// Append the rules `classes` files under each of the element's class
    /// tokens - its token list, or `class_name` split here.
    fn collectClasses(self: *const ElementKeys, classes: *const std.StringHashMapUnmanaged(std.ArrayList(u32)), filter: *const KeyFilter, out: *std.ArrayList(u32), allocator: Allocator) Allocator.Error!void {
        if (classes.count() == 0) return;
        if (self.classes) |tokens| {
            for (tokens, 0..) |class, i| {
                const hash = if (self.class_hashes) |hashes| hashes[i] else null;
                if (getFiltered(classes, filter, class, hash)) |list| try out.appendSlice(allocator, list.items);
            }
            return;
        }
        self.noteClassSplit();
        var words = std.mem.tokenizeAny(u8, self.class_name, " \t\n\r\x0c");
        while (words.next()) |class| {
            if (classes.get(class)) |list| try out.appendSlice(allocator, list.items);
        }
    }
};

const Compiler = struct {
    contents: *Contents,
    position: u32 = 0,
    /// The layers that have a name, by that and what they stand in.
    named_layers: Layer.Map(u32) = .empty,
    /// Inside an @starting-style rule.
    starting: bool = false,
    /// The innermost @scope rule being indexed (`Contents.scopes`).
    scope: ?u32 = null,

    /// How many of each the rules of a sheet are.
    const Room = struct {
        style_rules: usize = 0,
        selectors: usize = 0,
        conditions: usize = 0,

        fn add(self: *Room, items: []const *Rule) void {
            for (items) |rule| {
                if (rule.matchingSelectors()) |selectors| {
                    self.style_rules += 1;
                    self.selectors += selectors.selectors.len;
                }
                switch (rule.data) {
                    .media, .container => self.conditions += 1,
                    else => {},
                }
                if (rule.children()) |children| self.add(children.items);
            }
        }
    };

    /// Index a list of rules of the tree (CSS's ordering constraints were
    /// applied when the tree was built: an @import or @namespace here
    /// stands where one may).
    fn ruleList(self: *Compiler, items: []const *Rule, condition: ?u32, layer: ?u32) Allocator.Error!void {
        for (items) |rule| switch (rule.data) {
            .style => |*style| {
                try self.styleRule(rule, condition, layer);
                try self.ruleList(style.children.items, condition, layer);
            },
            .nested_declarations => try self.styleRule(rule, condition, layer),
            // CSS Conditional 5 5.4: its style rules match only where its
            // conditions are true for the element's query container
            // (`Contents.conditionHoldsFor`); name-defining rules inside
            // are not constrained (`conditionHolds`).
            .container => |*c| {
                const a = self.contents.allocator;
                const index: u32 = @intCast(self.contents.conditions.items.len);
                try self.contents.conditions.ensureUnusedCapacity(a, 1);
                // Ours until the condition list holds it - then Contents.destroy
                // frees it, so this block's errdefer must end before that.
                const compiled = held: {
                    const made = try a.create(css.container_queries.Compiled);
                    errdefer a.destroy(made);
                    made.* = try css.container_queries.compile(a, &c.conditions);
                    break :held made;
                };
                self.contents.conditions.appendAssumeCapacity(.{ .container = compiled, .parent = condition, .asks_container = true });
                try self.ruleList(c.children.items, index, layer);
            },
            // Cascade 6 3.5: the style rules inside are scoped style rules
            // (3.5.3), the @scope rule's own scope index recorded on each;
            // name-defining rules inside "are not scoped or otherwise
            // affected", and the style rules inside those (an @layer
            // block's) are scoped (3.5.5).
            .scope => |*s| {
                const index: u32 = @intCast(self.contents.scopes.items.len);
                try self.contents.scopes.append(self.contents.allocator, .{
                    .start = if (s.parsed) |parsed| (if (parsed.start) |*b| b.matching() else null) else null,
                    .end = if (s.parsed) |parsed| (if (parsed.end) |*b| b.matching() else null) else null,
                    .parent = self.scope,
                });
                const outer = self.scope;
                self.scope = index;
                defer self.scope = outer;
                try self.ruleList(s.children.items, condition, layer);
            },
            .import => |*import| {
                // Cascade 5 2: `layer` puts the imported sheet in a new
                // anonymous layer, `layer(name)` in that layer.
                const import_layer: ?u32 = if (import.layer) |name| try self.declareLayer(null, name) else null;
                try self.contents.layer_uses.append(self.contents.allocator, .{ .import = @intCast(self.contents.imports.items.len) });
                try self.contents.imports.append(self.contents.allocator, .{ .media = &import.media, .layer = import_layer, .child = import.child });
            },
            .namespace => {}, // URI constraints are already in each parsed selector.
            // A statement declares its layers' order.
            .layer_statement => |l| for (l.names) |name| {
                const known = self.contents.layers.items.len;
                try self.useLayer(try self.declareLayer(layer, name), condition, known);
            },
            .media => |*m| {
                const index: u32 = @intCast(self.contents.conditions.items.len);
                const within = if (condition) |around| self.contents.conditions.items[around].asks_container else false;
                try self.contents.conditions.ensureUnusedCapacity(self.contents.allocator, 1);
                self.contents.conditions.appendAssumeCapacity(.{ .media = m.shared.hold(), .parent = condition, .asks_container = within });
                try self.ruleList(m.children.items, index, layer);
            },
            // CSS Conditional 3 6.1: decided once, when parsed.
            .supports => |*s| if (s.holds) try self.ruleList(s.children.items, condition, layer),
            .layer_block => |*l| {
                const known = self.contents.layers.items.len;
                const sub = try self.declareLayer(layer, l.name orelse "");
                try self.useLayer(sub, condition, known);
                try self.ruleList(l.children.items, condition, sub);
            },
            // CSS Transitions 2 3.3: its style rules cascade "as any other
            // grouped style rules without introducing any new ordering", for
            // the starting style only; its name-defining rules as if outside.
            .starting_style => |*group| {
                const outer = self.starting;
                self.starting = true;
                defer self.starting = outer;
                try self.ruleList(group.children.items, condition, layer);
            },
            // CSS Font Loading 3 §4.2: @font-face is indexed in the same
            // conditional context, but contributes no selector.
            .font_face => try self.contents.font_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer }),
            .property => try self.contents.property_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer }),
            // Fonts 4 §6.9: feature maps contribute no element selector.
            .margin => self.contents.other_global_rules = true,
            // What it says is asked when the page is printed alone.
            .page => {
                self.contents.other_global_rules = true;
                try self.contents.page_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer });
            },
            // Fonts4 §9.2: palette descriptors contribute no selector. (Both are asked for by who shows a text: hooks.zig `visitFeatureValues`.)
            .font_feature_values, .font_palette_values => {
                self.contents.other_global_rules = true;
                try self.contents.feature_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer });
            },
            // Counter Styles 3 2: for the texts of counters and of markers
            // (generated_text.zig).
            .counter_style => {
                self.contents.other_global_rules = true;
                try self.contents.counter_style_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer });
            },
            // View Transitions 2 §8.3: asked as the document is left and as it is
            // shown (dom.view_transitions); it styles nothing.
            .view_transition => {
                self.contents.other_global_rules = true;
                try self.contents.view_transition_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer });
            },
            // Anchor Position 1 §6.5 applies these only while trying a
            // geometry-dependent fallback; they are not author rules
            // (engine.zig `fallbackStyle`).
            .position_try => {
                self.contents.other_global_rules = true;
                try self.contents.position_try_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer });
            },
            // CSS Animations 1 §3: a @keyframes rule, for the style engine's
            // animation-name lookup (lane anim1 C2); its keyframe blocks are
            // read from the rule tree when an animation is made from it.
            .keyframes => try self.contents.keyframes_rules.append(self.contents.allocator, .{ .rule = rule, .condition = condition, .layer = layer }),
            .keyframe => {},
            // CSS Mixins 1 §2.1.2: a custom function is called from any
            // element's value, so a change of it reaches every style (Blink
            // RuleSetFlag::kFunctionRules invalidates every
            // AffectedByCSSFunction style). Its body is read when it is
            // called, never matched.
            .function => |*f| {
                self.contents.other_global_rules = true;
                const start: u32 = @intCast(self.contents.function_bodies.items.len);
                try self.functionBody(f.children.items, null);
                try self.contents.function_rules.append(self.contents.allocator, .{
                    .rule = rule,
                    .condition = condition,
                    .layer = layer,
                    .body_start = start,
                    .body_end = @intCast(self.contents.function_bodies.items.len),
                });
            },
            .function_declarations => {},
        };
    }

    /// CSS Mixins 1 §4.1: an @function body's runs in order, each with the
    /// conditional rules around it compiled into `Contents.conditions`
    /// (@media and @container), an @supports decided when parsed
    /// (Conditional 3 6.1).
    fn functionBody(self: *Compiler, items: []const *Rule, condition: ?u32) Allocator.Error!void {
        const a = self.contents.allocator;
        for (items) |rule| switch (rule.data) {
            .function_declarations => |*block| try self.contents.function_bodies.append(a, .{ .block = block, .condition = condition }),
            .media => |*m| {
                const index: u32 = @intCast(self.contents.conditions.items.len);
                try self.contents.conditions.ensureUnusedCapacity(a, 1);
                self.contents.conditions.appendAssumeCapacity(.{ .media = m.shared.hold(), .parent = condition });
                try self.functionBody(m.children.items, index);
            },
            .supports => |*s| if (s.holds) try self.functionBody(s.children.items, condition),
            .container => |*c| {
                const index: u32 = @intCast(self.contents.conditions.items.len);
                try self.contents.conditions.ensureUnusedCapacity(a, 1);
                const compiled = held: {
                    const made = try a.create(css.container_queries.Compiled);
                    errdefer a.destroy(made);
                    made.* = try css.container_queries.compile(a, &c.conditions);
                    break :held made;
                };
                self.contents.conditions.appendAssumeCapacity(.{ .container = compiled, .parent = condition });
                try self.functionBody(c.children.items, index);
            },
            else => {},
        };
    }

    /// The layer `index` is named where `condition` holds, which may give it its place (`Contents.layer_uses`). `known`: how many layers there were before it was; each that came after them
    /// is named for the first time.
    fn useLayer(self: *Compiler, index: ?u32, condition: ?u32, known: usize) Allocator.Error!void {
        const layer = index orelse return;
        if (layer < known) for (self.contents.layer_uses.items) |use| if (use == .layer and use.layer.index == layer and (use.layer.condition == null or use.layer.condition == condition)) return;
        try self.contents.layer_uses.append(self.contents.allocator, .{ .layer = .{ .index = layer, .condition = condition } });
    }

    /// Cascade 5 6.4.2: a layer named `name` inside `parent` - its index,
    /// declared now if it is new. An empty name is a new anonymous layer.
    fn declareLayer(self: *Compiler, parent: ?u32, name: []const u8) Allocator.Error!?u32 {
        if (name.len == 0) return try self.addLayer(parent, "");
        for (name) |c| if (c == ' ' or c == '\t' or c == '\n') return parent;
        // Declaring "a.b" also declares "a".
        var within = parent;
        var segments = std.mem.splitScalar(u8, name, '.');
        while (segments.next()) |segment| {
            const known = try self.named_layers.getOrPut(self.contents.allocator, .{ .parent = .of(within), .name = segment });
            if (!known.found_existing) {
                errdefer _ = self.named_layers.remove(known.key_ptr.*);
                known.value_ptr.* = try self.addLayer(within, segment);
                known.key_ptr.name = self.contents.layers.items[known.value_ptr.*].name;
            }
            within = known.value_ptr.*;
        }
        return within;
    }

    fn addLayer(self: *Compiler, parent: ?u32, name: []const u8) Allocator.Error!u32 {
        const copy = try self.contents.allocator.dupe(u8, name);
        errdefer self.contents.allocator.free(copy);
        try self.contents.layers.append(self.contents.allocator, .{ .parent = .of(parent), .name = copy });
        return @intCast(self.contents.layers.items.len - 1);
    }

    fn styleRule(self: *Compiler, rule: *Rule, condition: ?u32, layer: ?u32) Allocator.Error!void {
        const a = self.contents.allocator;
        const selectors = rule.matchingSelectors().?;
        const block = rule.blockPlace().?;
        try self.contents.style_rules.append(a, rule);
        const position = self.position;
        self.position += 1;
        for (selectors.selectors) |*complex| {
            const spec = complex.calculateSpecificity();
            var hashes: ancestor_filter.Hashes = .ofComplex(complex);
            var root: selector.nesting.RootPlace = .unknown;
            if (self.scope) |scope| {
                root = selector.nesting.rootPlace(complex);
                if (root == .above) {
                    self.addRootNames(&hashes, complex, scope);
                    if (selector.nesting.compoundContainsScope(&complex.compound)) root = .unknown;
                }
            }
            try self.contents.rules.append(a, .{
                .complex = complex,
                .specificity = .{ .a = spec.id, .b = spec.class, .c = spec.element },
                .block = block,
                .position = position,
                .layer = .of(layer),
                .condition = condition,
                .pseudo = styledPseudoElementOf(&complex.compound),
                .starting = self.starting,
                .scope = self.scope,
                .scope_root = root,
                .ancestor_hashes = hashes,
                .own_states = .of(&complex.compound),
            });
            if (self.starting) self.contents.starting_rules = true;
            if (!self.contents.names_style and namesStyleAttribute(complex)) self.contents.names_style = true;
        }
    }

    /// What the roots of the scope `index`, and of those around it, are named, which the elements of `complex` are below (`Hashes.addRootOf`).
    fn addRootNames(self: *const Compiler, hashes: *ancestor_filter.Hashes, complex: *const selector.ComplexSelector, index: u32) void {
        var marks = ancestor_filter.leavesMarks(complex);
        var next: ?u32 = index;
        while (next) |at| {
            const scope = self.contents.scopes.items[at];
            if (scope.start) |start| hashes.addRootOf(start);
            for ([_]?*const selector.SelectorList{ scope.start, scope.end }) |list| if (list) |l| for (l.selectors) |*each| {
                marks = marks or ancestor_filter.leavesMarks(each);
            };
            next = scope.parent;
        }
        hashes.leaves_marks = hashes.len != 0 and marks;
    }
};

/// The steps that file a rule in its bucket (`Contents.file`).
const Filing = struct {
    /// The class that a rule is filed under: of those of its subject compound the one that the fewest rules are filed under so far, the first of those that are as many.
    /// Tools that write style sheets put one class in front of every rule (`.dir.r1`, `.dir.r2`), and each element has it: under that one all of the rules would be tried
    /// on every element (GitHub #1597). So does WebKit (RuleSet::addRule, by rulesCountForName; RuleSet.cpp, read for the design). Gecko and Blink take the last class of
    /// the compound (Stylo's find_bucket, Blink's ExtractBucketingValues), which helps where the common one is written first and not where it is written last.
    const RarestClass = struct {
        name: ?[]const u8 = null,
        /// How many rules are filed under `name`; null while there was no other to compare it with.
        filed: ?usize = null,

        const Map = std.StringHashMapUnmanaged(std.ArrayList(u32));

        /// In a sheet of no more rules than these the first class is taken, uncounted: a component's own sheet has some tens of rules and one element or two to ask
        /// them, and there the counting takes longer than what it saves. (Of a public component library's button, 31 rules in each component's own `<style>`: 6 in a
        /// hundred of all the instructions of a component that comes into the page.)
        const few_rules = 50;

        fn meet(self: *RarestClass, contents: *const Contents, map: *const Map, class: []const u8) void {
            const known = self.name orelse {
                self.name = class;
                return;
            };
            if (contents.rules.items.len <= few_rules) return;
            const before = self.filed orelse filedUnder(contents, map, known);
            const now = filedUnder(contents, map, class);
            self.* = if (now < before) .{ .name = class, .filed = now } else .{ .name = known, .filed = before };
        }

        /// (A name that is too long for `lower` counts as one that no rule is filed under, in a sheet whose names are folded.)
        fn filedUnder(contents: *const Contents, map: *const Map, class: []const u8) usize {
            var lower: [64]u8 = undefined;
            const key = if (contents.folds and class.len <= lower.len) std.ascii.lowerString(&lower, class) else class;
            return if (map.getPtr(key)) |list| list.items.len else 0;
        }
    };

    /// Rule `index`, whose subject `compound` has a pseudo-element of a view transition, under the name that it says.
    fn fileOfTransition(a: Allocator, b: *Contents.Buckets, compound: *const selector.CompoundSelector, index: u32) Allocator.Error!void {
        for (compound.simple_selectors) |*simple| if (simple.* == .PseudoElement) if (simple.PseudoElement.name_argument) |name| {
            const entry = try b.transition_named.getOrPut(a, name);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            return entry.value_ptr.append(a, index);
        };
        return b.transition.append(a, index);
    }

    /// File rule `index` under its subject compound's most selective simple
    /// selector: dedicated pseudo-class buckets (:autofill, :focus/:focus-visible,
    /// :root) first (at most one element per document matches them, matching
    /// Blink's RuleSet::AddRule and WebKit's RuleSet::addRule), else ID, class
    /// (`RarestClass`), attribute name, type, :link/:visited/:any-link, or
    /// universal.
    fn bucket(contents: *Contents, index: u32, rule: *RuleData) Allocator.Error!void {
        const a = contents.allocator;
        const b = &contents.buckets;
        const complex = rule.complex;
        if (pseudoElementOf(&complex.compound)) |name| {
            if (std.mem.eql(u8, name, "slotted")) return b.slotted.append(a, index);
            if (std.mem.eql(u8, name, "part")) return b.part.append(a, index);
            try b.pseudo.append(a, index);
            if (isNested(rule.pseudo.?)) try b.nested.append(a, index);
            if (std.mem.startsWith(u8, name, transition_prefix)) return fileOfTransition(a, b, &complex.compound, index);
            if (!isGenerated(name)) return;
            // The subject compound's most selective key, in the element
            // rules' order: ID, class, attribute name, type.
            const g = &b.generated;
            var id: ?[]const u8 = null;
            var class: RarestClass = .{};
            var attribute: ?[]const u8 = null;
            var tag: ?[]const u8 = null;
            for (complex.compound.simple_selectors) |*simple| switch (simple.*) {
                .Id => |sel| id = id orelse sel.id,
                .Class => |sel| class.meet(contents, &g.class, sel.class_name),
                .Attribute => |sel| if (sel.namespace == .none) {
                    attribute = attribute orelse sel.lower_name;
                },
                .Type => |sel| tag = tag orelse sel.lower_name,
                else => {},
            };
            g.filed += 1;
            const key: ?struct { map: *std.StringHashMapUnmanaged(std.ArrayList(u32)), value: []const u8 } =
                if (id) |k| .{ .map = &g.id, .value = try contents.nameKey(k) } else if (class.name) |k| .{ .map = &g.class, .value = try contents.nameKey(k) } else if (attribute) |k| .{ .map = &g.attribute, .value = k } else if (tag) |k| .{ .map = &g.tag, .value = k } else null;
            const found = key orelse {
                if (sharedArgumentKey(&complex.compound)) |shared| return fileByArgumentKey(contents, index, shared, true);
                const types = argumentTypes(&complex.compound);
                if (types.len == 0) return g.universal.append(a, index);
                for (types.items[0..types.len]) |each| try fileByArgumentKey(contents, index, each, true);
                return;
            };
            const slot = try found.map.getOrPut(a, found.value);
            if (!slot.found_existing) slot.value_ptr.* = .empty;
            return addTo(slot.value_ptr, a, index);
        }
        var id: ?[]const u8 = null;
        var class: RarestClass = .{};
        var attribute: ?[]const u8 = null;
        var tag: ?[]const u8 = null;
        var has_focus = false;
        var has_root = false;
        var has_link = false;
        var has_heading = false;
        var foreign: Foreign = .none;
        for (complex.compound.simple_selectors) |*simple| switch (simple.*) {
            .Id => |s| id = id orelse s.id,
            .Class => |s| class.meet(contents, &b.class, s.class_name),
            .Attribute => |s| if (s.namespace == .none) {
                attribute = attribute orelse s.lower_name;
            },
            .Type => |s| tag = tag orelse s.lower_name,
            .PseudoClass => |p| switch (p.kind) {
                .Autofill => return b.autofill.append(a, index),
                .Focus, .FocusVisible => has_focus = true,
                .Root => has_root = true,
                .Link, .Visited, .AnyLink => has_link = true,
                .Heading => has_heading = true,
                // A shadow host is asked the rules with no key (engine.matchHostRules).
                .Host => foreign = .none,
                else => {},
            },
            // (A compound's namespace is its first part.)
            .NamespaceURI => |constraint| foreign = .of(constraint.uri),
            else => {},
        };
        if (has_focus) return b.focus.append(a, index);
        if (has_root) return b.root.append(a, index);
        const target: ?struct { map: *std.StringHashMapUnmanaged(std.ArrayList(u32)), key: []const u8, kind: BucketKey.Kind } =
            if (id) |k| .{ .map = &b.id, .key = k, .kind = .id } else if (class.name) |k| .{ .map = &b.class, .key = k, .kind = .class } else if (attribute) |k| .{ .map = &b.attribute, .key = k, .kind = .attribute } else if (tag) |k| .{ .map = &b.tag, .key = k, .kind = .tag } else null;
        // Bucket coverage (`Cover`): never for a scoped rule, whose match
        // needs its scoping roots.
        const t = target orelse {
            // A key every argument of a top-level :is() or :where() names
            // is as selective as one of the compound's own, and more than
            // :link's bucket.
            if (sharedArgumentKey(&complex.compound)) |shared| return fileByArgumentKey(contents, index, shared, false);
            if (has_link) return b.link.append(a, index);
            if (has_heading) return b.heading.append(a, index);
            const types = argumentTypes(&complex.compound);
            if (types.len != 0) {
                for (types.items[0..types.len]) |each| try fileByArgumentKey(contents, index, each, false);
                return;
            }
            if (rule.scope == null) rule.cover = Cover.needsOf(&complex.compound, null, "");
            return (switch (foreign) {
                .none => &b.universal,
                .svg => &b.svg,
                .mathml => &b.mathml,
            }).append(a, index);
        };
        if (rule.scope == null and t.kind != .attribute) rule.cover = Cover.needsOf(&complex.compound, t.kind, t.key);
        const slot = try t.map.getOrPut(a, switch (t.kind) {
            .id, .class => try contents.nameKey(t.key),
            .attribute, .tag => t.key,
        });
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try addTo(slot.value_ptr, a, index);
    }

    /// One more rule in the list of a name. Most names have one rule or two, and a list that grows by itself begins with room for sixteen.
    fn addTo(list: *std.ArrayList(u32), a: Allocator, index: u32) Allocator.Error!void {
        if (list.items.len == list.capacity) try list.ensureTotalCapacityPrecise(a, @max(1, 2 * list.capacity));
        list.appendAssumeCapacity(index);
    }

    /// File rule `index` under `key`, a key its subject compound's :is() or
    /// :where() arguments share, or the type of one of them
    /// (`argumentTypes`): with the element rules, or with the ::before,
    /// ::after and ::marker rules (`generated`).
    fn fileByArgumentKey(contents: *Contents, index: u32, key: BucketKey, generated: bool) Allocator.Error!void {
        const a = contents.allocator;
        const b = &contents.buckets;
        if (generated) b.generated.filed += 1;
        const map = if (generated) switch (key.kind) {
            .id => &b.generated.id,
            .class => &b.generated.class,
            .attribute => &b.generated.attribute,
            .tag => &b.generated.tag,
        } else switch (key.kind) {
            .id => &b.id,
            .class => &b.class,
            .attribute => &b.attribute,
            .tag => &b.tag,
        };
        const value = switch (key.kind) {
            .id, .class => try contents.nameKey(key.value),
            .attribute, .tag => key.value,
        };
        if (builtin.mode == .debug) try b.argument_keyed.append(a, .{ .index = index, .key = .{ .kind = key.kind, .value = value }, .generated = generated });
        const slot = try map.getOrPut(a, value);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try addTo(slot.value_ptr, a, index);
    }
};

/// A key the buckets file rules under: an ID, a class, an attribute's local
/// name (lowercased, in no namespace) or a type's lowercased local name -
/// what `ElementKeys` collects candidates by.
pub const BucketKey = struct {
    kind: Kind,
    value: []const u8,

    pub const Kind = enum { id, class, attribute, tag };

    fn eql(a: BucketKey, b: BucketKey) bool {
        return a.kind == b.kind and std.mem.eql(u8, a.value, b.value);
    }
};

/// Keys every element a compound matches carries - some of them: a set of
/// at most `capacity`, so any one of its keys files a rule soundly.
const KeySet = struct {
    items: [capacity]BucketKey = undefined,
    len: u8 = 0,

    const capacity = 16;

    fn add(self: *KeySet, key: BucketKey) void {
        if (self.len == capacity or self.has(key)) return;
        self.items[self.len] = key;
        self.len += 1;
    }

    fn has(self: *const KeySet, key: BucketKey) bool {
        for (self.items[0..self.len]) |known| if (known.eql(key)) return true;
        return false;
    }

    /// Keep only the keys `other` holds too.
    fn intersect(self: *KeySet, other: *const KeySet) void {
        var kept: u8 = 0;
        for (self.items[0..self.len]) |key| if (other.has(key)) {
            self.items[kept] = key;
            kept += 1;
        };
        self.len = kept;
    }

    /// The most selective key, in the buckets' order: ID, class, attribute
    /// name, type.
    fn best(self: *const KeySet) ?BucketKey {
        inline for (.{ BucketKey.Kind.id, .class, .attribute, .tag }) |kind| {
            for (self.items[0..self.len]) |key| if (key.kind == kind) return key;
        }
        return null;
    }
};

/// The names of which each element has one that `compound`, a rule's subject, matches; none where it names nothing, and any element may be one.
pub fn keysOfSubject(compound: *const selector.CompoundSelector) KeySet {
    var keys: KeySet = .{};
    compoundKeys(compound, 0, null, &keys);
    const best = keys.best() orelse return argumentTypes(compound);
    keys = .{};
    keys.add(best);
    return keys;
}

/// How deep :is() and :where() lists nested in each other are read for a
/// shared key; a deeper one gives none.
const max_argument_depth = 8;

/// The keys of the last deep list that `&` stands for, in a walk that is in one.
const LastKeys = selector.nesting.Last(KeySet);
/// And the types of its arguments; null where one has none, or there are too many.
const LastTypes = selector.nesting.Last(?KeySet);

/// The most selective key every argument of one of `compound`'s top-level
/// :is() or :where() names in its subject compound, or null ([rulings
/// load119-38, load119-39] (iv-c)). An element matching the compound
/// matches one argument, so it carries a key they all name. This is the
/// narrow case of Gecko's disjoint buckets, where the rule lands in one
/// bucket and no element meets it twice: Stylo inserts a rule whose
/// multi-argument :is()/:where() names a bucket per argument into each of
/// those buckets, skipping one equal to the last (servo/components/style/
/// selector_map.rs, find_bucket and specific_bucket_for). Blink reads a
/// single-argument list only (rule_set.cc, ExtractBucketingValues:
/// CSSSelectorList::IsSingleComplexSelector). Both read for the design, no
/// code taken (MPL 2.0, LGPL).
///
/// - An argument naming none of the others' keys leaves the rule where it
///   was; :where()'s zero specificity is the cascade's, untouched here.
/// - A forgiving list's argument that failed to parse was dropped from the
///   list (Selectors 4 3.4: it matches nothing) and constrains nothing.
/// - CSS Nesting's `&` reaches here as :is(<parent>) (selector/nesting.zig),
///   or :where(:scope), which names no key.
/// - A featureless shadow host matches no ID, class, attribute or type
///   selector, so no rule filed under a key could match it
///   (engine.matchHostRules reads the universal rules alone).
fn sharedArgumentKey(compound: *const selector.CompoundSelector) ?BucketKey {
    var keys: KeySet = .{};
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Is, .Where => |list| sharedKeys(list, 0, null, &keys),
            else => {},
        },
        else => {},
    };
    return keys.best();
}

/// The types that the arguments of one of `compound`'s top-level :is() or
/// :where() name, each argument one, where they share no key
/// (`sharedArgumentKey`): `:is(ul, ol)`, `:where(h1, h2.x)`. An element has one
/// type, so a rule that is filed under each of them is met once by an element
/// of one, and never by another, where it was asked of every element
/// (GitHub #1086). None where an argument names no type, or there are too many.
///
/// Stylo files a rule under a key of each argument, of any kind; an element
/// with two of them would meet the rule twice, which its cascade does not mind.
fn argumentTypes(compound: *const selector.CompoundSelector) KeySet {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Is, .Where => |list| {
                var types: KeySet = .{};
                if (typesOf(list, 0, null, &types)) return types;
            },
            else => {},
        },
        else => {},
    };
    return .{};
}

/// Adds to `out` a type of each argument of `list`. False where one has none, or `out` has no room for it.
fn typesOf(list: *const selector.SelectorList, depth: u8, last: ?*LastTypes, out: *KeySet) bool {
    if (list.selectors.len == 0 or depth == max_argument_depth) return false;
    return if (list.isDeep()) addDeepTypes(list, depth, last, out) else addTypes(list, depth, last, out);
}

/// Of each `&` of the rule's own compound they are looked for again, and once for all that are in it.
noinline fn addDeepTypes(list: *const selector.SelectorList, depth: u8, last: ?*LastTypes, out: *KeySet) bool {
    var first: LastTypes = .{};
    const known = last orelse &first;
    if (known.list != list) {
        var types: KeySet = .{};
        const each = addTypes(list, depth, known, &types);
        known.* = .{ .list = list, .found = if (each) types else null };
    }
    const types = if (known.found) |*types| types else return false;
    for (types.items[0..types.len]) |key| {
        out.add(key);
        if (!out.has(key)) return false;
    }
    return true;
}

fn addTypes(list: *const selector.SelectorList, depth: u8, last: ?*LastTypes, out: *KeySet) bool {
    for (list.selectors) |*complex| {
        const compound = &complex.compound;
        const found = for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Type => |t| {
                const key: BucketKey = .{ .kind = .tag, .value = t.lower_name };
                out.add(key);
                break out.has(key);
            },
            else => {},
        } else for (compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Is, .Where => |inner| if (typesOf(inner, depth + 1, last, out)) break true,
                else => {},
            },
            else => {},
        } else false;
        if (!found) return false;
    }
    return true;
}

/// Adds to `out` the keys every argument of `list` names.
fn sharedKeys(list: *const selector.SelectorList, depth: u8, last: ?*LastKeys, out: *KeySet) void {
    if (list.selectors.len == 0 or depth == max_argument_depth) return;
    return if (list.isDeep()) addDeepKeys(list, depth, last, out) else addSharedKeys(list, depth, last, out);
}

/// As `addDeepTypes`.
noinline fn addDeepKeys(list: *const selector.SelectorList, depth: u8, last: ?*LastKeys, out: *KeySet) void {
    var first: LastKeys = .{};
    const known = last orelse &first;
    if (known.list != list) {
        var shared: KeySet = .{};
        addSharedKeys(list, depth, known, &shared);
        known.* = .{ .list = list, .found = shared };
    }
    for (known.found.items[0..known.found.len]) |key| out.add(key);
}

fn addSharedKeys(list: *const selector.SelectorList, depth: u8, last: ?*LastKeys, out: *KeySet) void {
    var shared: KeySet = .{};
    compoundKeys(&list.selectors[0].compound, depth + 1, last, &shared);
    for (list.selectors[1..]) |*complex| {
        if (shared.len == 0) return;
        var keys: KeySet = .{};
        compoundKeys(&complex.compound, depth + 1, last, &keys);
        shared.intersect(&keys);
    }
    for (shared.items[0..shared.len]) |key| out.add(key);
}

/// Adds to `out` the keys of `compound` (an :is() or :where() argument's
/// subject compound): its ID, class, attribute-name and type selectors, and
/// the keys its own top-level :is() and :where() share.
fn compoundKeys(compound: *const selector.CompoundSelector, depth: u8, last: ?*LastKeys, out: *KeySet) void {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .Id => |s| out.add(.{ .kind = .id, .value = s.id }),
        .Class => |s| out.add(.{ .kind = .class, .value = s.class_name }),
        .Attribute => |s| if (s.namespace == .none) out.add(.{ .kind = .attribute, .value = s.lower_name }),
        .Type => |s| out.add(.{ .kind = .tag, .value = s.lower_name }),
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Is, .Where => |list| sharedKeys(list, depth, last, out),
            else => {},
        },
        else => {},
    };
}

/// What the selectors of a sheet's rules name, anywhere in them: all that they can tell of an element's attributes. A style walk leaves the
/// rest out of the paths by which its elements share their matches (match_sharing.Mentions). And the IDs and classes that an @scope begins at: a rule in it is
/// ruled out by the names above an element (`RuleData.ancestor_hashes`), and then it does not keep the element from sharing.
pub const Names = struct {
    /// The attributes, by their local names in lower case - the selectors' own strings - each with the number of selectors that ask for its
    /// value; none ask but for whether an element has it where that is 0.
    attributes: std.StringHashMapUnmanaged(u32) = .empty,
    ids: NameFilter = .{},
    classes: NameFilter = .{},
    /// Whether one asks for a language, which the `lang` attributes of an element and of those above it say.
    language: bool = false,

    fn of(allocator: Allocator, rules: []const RuleData, scopes: []const ScopeData) Allocator.Error!Names {
        var names: Names = .{};
        errdefer names.deinit(allocator);
        var counted: struct {
            ids: usize = 0,
            classes: usize = 0,

            fn take(self: *@This(), named: Named) Allocator.Error!bool {
                switch (named) {
                    .id => self.ids += 1,
                    .class => self.classes += 1,
                    .attribute, .language => {},
                }
                return true;
            }
        } = .{};
        for (rules) |*rule| _ = try eachNamed(rule.complex, &counted, @TypeOf(counted).take);
        try eachNamedByRoots(scopes, &counted, @TypeOf(counted).take);
        names.ids = try .init(allocator, counted.ids);
        names.classes = try .init(allocator, counted.classes);
        const Reader = struct {
            names: *Names,
            allocator: Allocator,

            fn take(self: *const @This(), named: Named) Allocator.Error!bool {
                switch (named) {
                    .id => |name| self.names.ids.add(foldedHash(name)),
                    .class => |name| self.names.classes.add(foldedHash(name)),
                    .language => self.names.language = true,
                    .attribute => |attribute| {
                        const slot = try self.names.attributes.getOrPut(self.allocator, attribute.lower_name);
                        if (!slot.found_existing) slot.value_ptr.* = 0;
                        if (attribute.matcher != .Presence) slot.value_ptr.* += 1;
                    },
                }
                return true;
            }
        };
        const reader: Reader = .{ .names = &names, .allocator = allocator };
        for (rules) |*rule| _ = try eachNamed(rule.complex, &reader, Reader.take);
        try eachNamedByRoots(scopes, &reader, Reader.take);
        return names;
    }

    fn eachNamedByRoots(scopes: []const ScopeData, context: anytype, comptime take: fn (@TypeOf(context), Named) Allocator.Error!bool) Allocator.Error!void {
        const Roots = struct {
            to: @TypeOf(context),

            fn takeName(self: *const @This(), named: Named) Allocator.Error!bool {
                return switch (named) {
                    .id, .class => take(self.to, named),
                    .attribute, .language => true,
                };
            }
        };
        const roots: Roots = .{ .to = context };
        for (scopes) |*scope| if (scope.start) |start| for (start.selectors) |*complex| {
            _ = try eachNamed(complex, &roots, Roots.takeName);
        };
    }

    fn deinit(self: *Names, allocator: Allocator) void {
        self.attributes.deinit(allocator);
        self.ids.deinit(allocator);
        self.classes.deinit(allocator);
        self.* = .{};
    }
};

/// Names of one kind, two bits each in a field of sixteen bits a name (`KeyFilter`, of the size the sheet asks for): each name that was
/// added is held, and one in fifty others. By `foldedHash`, so that one field serves a document in quirks mode too, whose names are
/// compared in any case of their letters.
pub const NameFilter = struct {
    /// Words, a power of two of them; none for no names.
    bits: []u64 = &.{},

    const bits_a_name = 16;
    /// 8 KB: a sheet of thousands of names has more of them turned to one bit.
    const most_words = 1024;

    fn init(allocator: Allocator, count: usize) Allocator.Error!NameFilter {
        if (count == 0) return .{};
        var words: usize = 1;
        while (words < most_words and words * 64 < count * bits_a_name) words *= 2;
        const bits = try allocator.alloc(u64, words);
        @memset(bits, 0);
        return .{ .bits = bits };
    }

    fn deinit(self: *NameFilter, allocator: Allocator) void {
        if (self.bits.len != 0) allocator.free(self.bits);
    }

    fn add(self: *NameFilter, hash: u64) void {
        for ([_]u64{ hash, hash >> 32 }) |half| self.bits[@as(usize, @truncate(half >> 6)) & (self.bits.len - 1)] |= @as(u64, 1) << @as(u6, @truncate(half));
    }

    pub fn mayHold(self: *const NameFilter, hash: u64) bool {
        if (self.bits.len == 0) return false;
        for ([_]u64{ hash, hash >> 32 }) |half| if (self.bits[@as(usize, @truncate(half >> 6)) & (self.bits.len - 1)] >> @as(u6, @truncate(half)) & 1 == 0) return false;
        return true;
    }
};

/// The hash of a class's or an ID's name in ASCII lower case, of a very long one that of its first letters.
pub fn foldedHash(name: []const u8) u64 {
    var buffer: [64]u8 = undefined;
    const head = name[0..@min(name.len, buffer.len)];
    for (head) |byte| {
        if (std.ascii.isUpper(byte)) return keyHash(std.ascii.lowerString(&buffer, head));
    }
    return keyHash(head);
}

/// What `eachNamed` finds; `language` for a `:lang()`.
pub const Named = union(enum) { attribute: *const selector.AttributeSelector, id: []const u8, class: []const u8, language };

/// `take(context, named)` for every attribute, ID and class that `complex`
/// names and every language it asks for, in any of its compounds and in their
/// arguments' selectors, until one call returns false. False when one did.
/// (For those of a parent's list once, however often `complex` names it.)
pub fn eachNamed(complex: *const selector.ComplexSelector, context: anytype, comptime take: fn (@TypeOf(context), Named) Allocator.Error!bool) Allocator.Error!bool {
    var last: selector.nesting.Last(void) = .{};
    return eachNamedWith(complex, &last, context, take);
}

fn eachNamedWith(complex: *const selector.ComplexSelector, last: *selector.nesting.Last(void), context: anytype, comptime take: fn (@TypeOf(context), Named) Allocator.Error!bool) Allocator.Error!bool {
    if (!try eachNamedIn(&complex.compound, last, context, take)) return false;
    for (complex.combinators) |*pair| if (!try eachNamedIn(&pair.compound, last, context, take)) return false;
    return true;
}

fn eachNamedIn(compound: *const selector.CompoundSelector, last: *selector.nesting.Last(void), context: anytype, comptime take: fn (@TypeOf(context), Named) Allocator.Error!bool) Allocator.Error!bool {
    for (compound.simple_selectors) |*simple| {
        const list: ?*const selector.SelectorList = switch (simple.*) {
            .Id => |*id| {
                if (!try take(context, .{ .id = id.id })) return false;
                continue;
            },
            .Class => |*class| {
                if (!try take(context, .{ .class = class.class_name })) return false;
                continue;
            },
            .Attribute => |attribute| {
                if (!try take(context, .{ .attribute = attribute })) return false;
                continue;
            },
            .NamespacedAttribute => |namespaced| {
                if (!try take(context, .{ .attribute = &namespaced.attribute })) return false;
                continue;
            },
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Not, .Is, .Where, .Has => |list| list,
                .NthChild, .NthLastChild, .NthOfType, .NthLastOfType => |pattern| pattern.of,
                .Host => |list| list,
                .Lang => {
                    if (!try take(context, .language)) return false;
                    continue;
                },
                inline else => |payload| other: {
                    // A new pseudo-class that takes selectors is named above.
                    comptime std.debug.assert(@typeInfo(@TypeOf(payload)) != .pointer or @TypeOf(payload) == []const u8 or @TypeOf(payload) == []const []const u8);
                    comptime std.debug.assert(@typeInfo(@TypeOf(payload)) != .optional);
                    break :other null;
                },
            },
            .PseudoElement => |pseudo| pseudo.argument,
            .Type, .Universal, .NamespaceURI, .Nesting => null,
        };
        if (list) |selectors| if (last.of(selectors) == null) {
            for (selectors.selectors) |*complex| if (!try eachNamedWith(complex, last, context, take)) return false;
            last.keep(selectors, {});
        };
    }
    return true;
}

/// Whether `complex` names the style attribute anywhere in it.
fn namesStyleAttribute(complex: *const selector.ComplexSelector) bool {
    const Other = struct {
        fn take(_: void, named: Named) Allocator.Error!bool {
            return named != .attribute or !std.mem.eql(u8, named.attribute.lower_name, "style");
        }
    };
    return !(eachNamed(complex, {}, Other.take) catch |err| invariant.unexpected(err, @src()));
}

/// Whether `block` declares `content` - itself, or through `all` or a var()
/// left for computed-value time. A ::before or an ::after has a box only from a
/// rule that does (CSS Pseudo 4 3.1: `content: normal` computes to none on them), and
/// Blink's ElementRuleCollector::DidMatchRule notes no pseudo-element for another
/// (`*::before { box-sizing: border-box }` would otherwise give every element both).
pub fn declaresContent(block: *const css.declarations.DeclarationBlock) bool {
    for (block.entries.items) |*entry| switch (entry.*) {
        .typed => |d| if (d.longhand == .content) return true,
        .unparsed => |u| if (std.mem.eql(u8, u.name, "content") or std.mem.eql(u8, u.name, "all")) return true,
        .custom => {},
    };
    return false;
}

/// Whether `block`, a rule's for a ::marker, says more of it than its color, which most of those rules are for.
fn declaresLetters(block: *const css.declarations.DeclarationBlock) bool {
    for (block.entries.items) |*entry| switch (entry.*) {
        .typed => |d| if (d.longhand != .color) return true,
        .unparsed => |u| if (!std.mem.eql(u8, u.name, "color")) return true,
        .custom => {},
    };
    return false;
}

/// ::before, ::after and ::marker: the pseudo-elements that make a box of
/// their own wherever a rule gives them one (CSS Pseudo 4).
pub fn isGenerated(name: []const u8) bool {
    return Generated.of(name) != Generated{};
}

/// Whether a pseudo-element of a pseudo-element has the name.
fn isNested(name: []const u8) bool {
    return std.mem.endsWith(u8, name, "::marker");
}

fn pseudoElementOf(compound: *const selector.CompoundSelector) ?[]const u8 {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoElement => |p| return p.name,
        else => {},
    };
    return null;
}

/// The pseudo-element a rule styles: the compound's, or - after ::slotted()
/// or ::part(), which select elements - the one that follows, if any. The marker
/// of a ::before is `before::marker`: neither its rule nor any `::marker`'s is the
/// other's (CSS Pseudo 4 4.1).
fn styledPseudoElementOf(compound: *const selector.CompoundSelector) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoElement => |p| {
            const selects_element = std.mem.eql(u8, p.name, "slotted") or std.mem.eql(u8, p.name, "part");
            if ((found == null or found.?.len == 0) and selects_element) {
                found = "";
                continue;
            }
            const around = found orelse "";
            if (around.len == 0) {
                found = p.name;
                continue;
            }
            const is_marker = std.mem.eql(u8, p.name, "marker");
            if (is_marker and std.mem.eql(u8, around, "before")) return "before::marker";
            if (is_marker and std.mem.eql(u8, around, "after")) return "after::marker";
            return around;
        },
        else => {},
    };
    const name = found orelse return null;
    return if (name.len == 0) null else name;
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "a request for a pseudo-element of a view transition reads the rules of its own name and those of any (GitHub #2506)" {
    const contents = try Contents.parse(testing.allocator,
        \\::view-transition { color: red }
        \\::view-transition-group(a) { color: red }
        \\:root::view-transition-old(b) { color: red }
        \\::view-transition-new(*) { color: red }
        \\::view-transition-group(.c) { color: red }
        \\::view-transition-group(a.c) { color: red }
        \\::before { color: red }
    , .{});
    defer contents.destroy();
    const keys: ElementKeys = .{ .id = "", .class_name = "", .local_name_lower = "html", .attribute_names = &.{} };
    for ([_]struct { []const u8, []const u32 }{
        .{ "view-transition", &.{ 0, 3, 4 } },
        .{ "view-transition-group(a)", &.{ 0, 3, 4, 1, 5 } },
        .{ "VIEW-TRANSITION-OLD(b)", &.{ 0, 3, 4, 2 } },
        .{ "view-transition-new(B)", &.{ 0, 3, 4 } },
        .{ "view-transition-new()", &.{ 0, 3, 4 } },
    }) |asked| {
        var out: std.ArrayList(u32) = .empty;
        defer out.deinit(testing.allocator);
        try contents.collectCandidates(&keys, asked[0], false, &out, testing.allocator);
        try testing.expectEqualSlices(u32, asked[1], out.items);
    }
}

test "compiling: rules bucketed by their subject, invalid selectors dropped, conditions kept" {
    const contents = try Contents.parse(testing.allocator,
        \\@charset "utf-8";
        \\@import url(a.css) screen;
        \\#x { color: red }
        \\.a.b { color: red }
        \\div > p { color: red }
        \\[hidden] { display: none }
        \\* { margin: 0 }
        \\p::before { color: red }
        \\!bad { color: red }
        \\@import url(late.css);
        \\@media print { span { color: blue } }
        \\@supports (display: block) { em { color: green } }
        \\@supports (bogus: nope) { strong { color: green } }
    , .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 1), contents.imports.items.len);
    try testing.expectEqual(@as(usize, 8), contents.rules.items.len);
    try testing.expect(contents.buckets.id.get("x") != null);
    try testing.expect(contents.buckets.class.get("a") != null);
    try testing.expect(contents.buckets.tag.get("p") != null);
    try testing.expect(contents.buckets.attribute.get("hidden") != null);
    try testing.expectEqual(@as(usize, 1), contents.buckets.universal.items.len);
    try testing.expectEqual(@as(usize, 1), contents.buckets.pseudo.items.len);
    const span = contents.rules.items[6];
    try testing.expect(span.condition != null);
    try testing.expect(!contents.conditionHolds(span.condition, &.{}));
    try testing.expect(contents.conditionHolds(span.condition, &.{ .media_type = .print }));
}

test "::before, ::after and ::marker rules are filed by their subject's key; other pseudo-elements stay in one list" {
    const contents = try Contents.parse(testing.allocator,
        \\.a::before { content: "a" }
        \\#x::after { content: "x" }
        \\li::marker { color: red }
        \\::before { content: "" }
        \\input::placeholder { color: red }
        \\[data-k]::after { content: "k" }
    , .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 6), contents.buckets.pseudo.items.len);
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    // An element with class a: the universal rule and .a's.
    try contents.collectCandidates(&.{ .id = "", .class_name = "b a", .local_name_lower = "div", .attribute_names = &.{} }, "before", false, &out, testing.allocator);
    try testing.expectEqualSlices(u32, &.{ 3, 0 }, out.items);
    // An element with none of the keys: the universal rule alone.
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "y", .class_name = "", .local_name_lower = "span", .attribute_names = &.{} }, "after", false, &out, testing.allocator);
    try testing.expectEqualSlices(u32, &.{3}, out.items);
    // ID, type and attribute keys.
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "x", .class_name = "", .local_name_lower = "li", .attribute_names = &.{"data-k"} }, "after", false, &out, testing.allocator);
    try testing.expectEqualSlices(u32, &.{ 3, 1, 2, 5 }, out.items);
    // Quirks mode: every ID and class rule (they match case-insensitively).
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "A", .local_name_lower = "div", .attribute_names = &.{} }, "before", true, &out, testing.allocator);
    try testing.expect(std.mem.indexOfScalar(u32, out.items, 0) != null);
    // Any other pseudo-element: the whole list.
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "", .local_name_lower = "input", .attribute_names = &.{} }, "placeholder", false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 6), out.items.len);
}

test "a rule for the marker of a ::before is none of a ::marker's or of a ::before's, and theirs are none of its" {
    const contents = try Contents.parse(testing.allocator,
        \\li::marker { color: red }
        \\li::before { content: "a"; display: list-item }
        \\li::before::marker { color: red }
        \\li::after::marker { color: red }
    , .{});
    defer contents.destroy();
    try testing.expectEqualStrings("before::marker", contents.rules.items[2].pseudo.?);
    try testing.expectEqualStrings("after::marker", contents.rules.items[3].pseudo.?);
    try testing.expectEqualSlices(u32, &.{ 2, 3 }, contents.pseudoRules("before::marker"));
    try testing.expectEqual(@as(usize, 4), contents.pseudoRules("placeholder").len);
}

test "::slotted() and ::part() rules are filed apart, with the pseudo-element they style" {
    const contents = try Contents.parse(testing.allocator,
        \\slot::slotted(span) { color: red }
        \\::slotted(*)::before { color: red }
        \\x-a::part(label) { color: red }
        \\x-a::part(label)::after { color: red }
        \\p::before { color: red }
    , .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 2), contents.buckets.slotted.items.len);
    try testing.expectEqual(@as(usize, 2), contents.buckets.part.items.len);
    try testing.expectEqual(@as(usize, 1), contents.buckets.pseudo.items.len);
    try testing.expect(contents.rules.items[0].pseudo == null);
    try testing.expectEqualStrings("before", contents.rules.items[1].pseudo.?);
    try testing.expect(contents.rules.items[2].pseudo == null);
    try testing.expectEqualStrings("after", contents.rules.items[3].pseudo.?);
    try testing.expectEqualStrings("before", contents.rules.items[4].pseudo.?);
}

test "dedicated pseudo-class buckets keep :autofill, :focus/:focus-visible, :root, and :link out of universal" {
    const contents = try Contents.parse(testing.allocator,
        \\:autofill { color: red }
        \\input:autofill { color: red }
        \\:focus-visible { outline: auto }
        \\input.field:focus { color: blue }
        \\:root { color: black }
        \\:link { color: green }
        \\:visited { color: purple }
        \\:is(:focus, .a) { color: orange }
    , .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 2), contents.buckets.autofill.items.len);
    try testing.expectEqual(@as(usize, 2), contents.buckets.focus.items.len);
    try testing.expectEqual(@as(usize, 1), contents.buckets.root.items.len);
    try testing.expectEqual(@as(usize, 2), contents.buckets.link.items.len);
    // Only :is(:focus, .a) remains universal.
    try testing.expectEqual(@as(usize, 1), contents.buckets.universal.items.len);
    // An ordinary unfocused non-root non-link input gets only universal (1 rule).
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    try contents.collectCandidates(&.{ .id = "", .class_name = "field", .local_name_lower = "input", .attribute_names = &.{} }, null, false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    // Focusing it adds the 2 focus bucket rules.
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "field", .local_name_lower = "input", .attribute_names = &.{}, .is_focused = true }, null, false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 3), out.items.len);
    // Root element gets root bucket; link element gets link bucket.
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "", .local_name_lower = "html", .attribute_names = &.{}, .is_root = true }, null, false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 2), out.items.len);
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "", .local_name_lower = "a", .attribute_names = &.{"href"}, .is_link = true }, null, false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 3), out.items.len);
    // An autofilled input gets the 2 autofill bucket rules (lane smalls3
    // item 1c: the bucket was filled and never read).
    out.clearRetainingCapacity();
    try contents.collectCandidates(&.{ .id = "", .class_name = "field", .local_name_lower = "input", .attribute_names = &.{}, .is_autofilled = true }, null, false, &out, testing.allocator);
    try testing.expectEqual(@as(usize, 3), out.items.len);
}

test "@starting-style: its style rules are indexed in order, marked; its name-defining rules as if outside" {
    const contents = try Contents.parse(testing.allocator,
        \\a { color: red }
        \\@starting-style {
        \\  b { color: red }
        \\  @layer inner { c { color: red } }
        \\  @keyframes k { from { color: red } }
        \\}
        \\d { color: red; @starting-style { color: blue } }
    , .{});
    defer contents.destroy();
    try testing.expect(contents.starting_rules);
    const starting = [_]bool{ false, true, true, false, true };
    try testing.expectEqual(starting.len, contents.rules.items.len);
    for (starting, contents.rules.items, 0..) |expected, rule, i| {
        try testing.expectEqual(expected, rule.starting);
        // One order of appearance for both: no new ordering.
        try testing.expectEqual(@as(u32, @intCast(i)), rule.position);
    }
    try testing.expectEqualStrings("inner", contents.layers.items[0].name);
    try testing.expectEqual(@as(usize, 1), contents.keyframes_rules.items.len);
    const plain = try Contents.parse(testing.allocator, "a { color: red }", .{});
    defer plain.destroy();
    try testing.expect(!plain.starting_rules);
}

test "@scope: its style rules are indexed with their scope, nested scopes chained, name-defining rules unscoped" {
    const contents = try Contents.parse(testing.allocator,
        \\a { color: red }
        \\@scope (.x) to (.y) {
        \\  b { color: red }
        \\  @layer l { c { color: red } }
        \\  @scope (.z) { d { color: red } }
        \\  @keyframes k { from { color: red } }
        \\  color: blue;
        \\}
        \\@scope { e { color: red } }
    , .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 3), contents.scopes.items.len);
    try testing.expect(contents.scopes.items[0].start != null and contents.scopes.items[0].end != null);
    try testing.expectEqual(@as(?u32, null), contents.scopes.items[0].parent);
    try testing.expectEqual(@as(?u32, 0), contents.scopes.items[1].parent);
    try testing.expect(contents.scopes.items[2].start == null and contents.scopes.items[2].end == null);
    try testing.expect(contents.isScopedByPlace());
    const expected = [_]?u32{ null, 0, 0, 1, 0, 2 };
    try testing.expectEqual(expected.len, contents.rules.items.len);
    for (expected, contents.rules.items) |scope, rule| try testing.expectEqual(scope, rule.scope);
    try testing.expectEqual(@as(usize, 1), contents.keyframes_rules.items.len);
    // Cascade 6 3.5.3: the implied :scope anchor adds no specificity, and
    // 3.5.6: scoped declarations match the root with none.
    try testing.expectEqual(css.cascade.Specificity{ .c = 1 }, contents.rules.items[1].specificity);
    try testing.expectEqual(css.cascade.Specificity{}, contents.rules.items[4].specificity);
}

test "layers: names declared in order, nested names dotted, statements first" {
    const contents = try Contents.parse(testing.allocator,
        \\@layer reset, base;
        \\@layer base { a { color: red } }
        \\@layer reset.type { b { color: red } }
        \\@layer { c { color: red } }
        \\d { color: red }
    , .{});
    defer contents.destroy();
    for ([_][]const u8{ "reset", "base", "type", "" }, [_]?u32{ null, null, 0, null }, contents.layers.items) |name, parent, layer| {
        try testing.expectEqualStrings(name, layer.name);
        try testing.expectEqual(parent, layer.parent.index());
    }
    try testing.expectEqual(@as(?u32, 1), contents.rules.items[0].layer.index());
    try testing.expectEqual(@as(?u32, 2), contents.rules.items[1].layer.index());
    try testing.expect(contents.rules.items[2].layer.index() != null);
    try testing.expectEqual(@as(?u32, null), contents.rules.items[3].layer.index());
}

test "a long sheet is indexed to its end" {
    const before = 65_540;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..before) |_| try text.appendSlice(testing.allocator, "@layer{}");
    try text.appendSlice(testing.allocator, "@layer z { a { top: 0 } @layer { b { top: 0 } } @layer y.x { b { top: 0 } } }");
    const contents = try Contents.parse(testing.allocator, text.items, .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, before + 4), contents.layers.items.len);
    for (contents.rules.items[0..3], [_]u32{ 0, 1, 3 }) |*rule, after| try testing.expect(rule.layer.index().? == before + after);
    for ([_][]const u8{ "z", "", "y", "x" }, [_]?u32{ null, 0, 0, 2 }, contents.layers.items[before..]) |name, parent, layer| {
        try testing.expectEqualStrings(name, layer.name);
        try testing.expectEqual(if (parent) |after| before + after else null, layer.parent.index());
    }
}

test "the index of a sheet has no more room than a few times its text" {
    var counting: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "@layer a");
    for (0..4_000) |_| try text.appendSlice(testing.allocator, ".a");
    try text.appendSlice(testing.allocator, " { b { top: 0 } } @layer a.a.a { b { top: 0 } }");
    const contents = try Contents.parse(counting.allocator(), text.items, .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 4_001), contents.layers.items.len);
    try testing.expectEqual(@as(?u32, 4_000), contents.rules.items[0].layer.index());
    try testing.expectEqual(@as(?u32, 2), contents.rules.items[1].layer.index());
    try testing.expect(counting.allocated_bytes < 200 * text.items.len);
}

test "an @import whose URL holds a parenthesis keeps its media" {
    const contents = try Contents.parse(testing.allocator, "@import url('a.css?pipe=trickle(d1)'); @import url(b.css) print; p { color: red }", .{});
    defer contents.destroy();
    try testing.expectEqual(@as(usize, 2), contents.imports.items.len);
    try testing.expectEqual(@as(usize, 0), contents.imports.items[0].media.queries.len);
    try testing.expectEqual(@as(usize, 1), contents.imports.items[1].media.queries.len);
}

test "a default namespace constrains selectors rather than the whole sheet" {
    const contents = try Contents.parse(testing.allocator, "@namespace \"http://www.w3.org/1999/xhtml\"; div { display: block }", .{});
    defer contents.destroy();
    try testing.expect(!contents.html_only);
    const simples = contents.rules.items[0].complex.compound.simple_selectors;
    try testing.expectEqualStrings("http://www.w3.org/1999/xhtml", simples[1].NamespaceURI.uri);
}

test "a record parses lazily, keeps its media, and owns its imports" {
    const record = try SheetRecord.create(testing.allocator, "@import url(a.css); @import url(b.css); p { color: red }", .{ .media = "print" });
    defer record.unref();
    try testing.expect(record.rules == null);
    try testing.expect(!record.mediaMatches(&.{}));
    const options: css.properties.ParseOptions = .{ .allocator = testing.allocator };
    const contents = try record.contentsOf(options);
    try testing.expectEqual(@as(usize, 1), contents.rules.items.len);
    try testing.expect(record.text == null);
    const child = try SheetRecord.create(testing.allocator, "q { color: blue }", .{});
    try record.attachImport(options, 1, child);
    try testing.expect(record.importAt(&.{1}) == child);
    try testing.expect(record.importAt(&.{0}) == null);
    try testing.expect(child.owner_rule != null);
    try testing.expect(child.parentSheet() == record);
    // The import's arrival moved the version: the index is made again, and
    // sees the child.
    const again = try record.contentsOf(options);
    try testing.expect(again.imports.items[1].child == child);
    try record.setMedia("");
    try testing.expect(record.mediaMatches(&.{}));
}

test "a record a second holder keeps outlives its owner's hold, its rules readable" {
    const record = try SheetRecord.create(testing.allocator, "@media print { a { color: red } }", .{});
    const rules = try record.rulesWith(.{ .allocator = testing.allocator });
    try testing.expectEqual(@as(usize, 1), rules.items.len);
    record.ref(); // the CSSStyleSheet object's hold
    record.detach();
    record.unref(); // the owner lets it go
    try testing.expectEqual(@as(usize, 1), record.rules.?.items.len);
    try testing.expect(record.rules.?.items[0].parent_sheet == record);
    record.unref();
}

test "a sheet's key filter holds every key of its map and turns most others away (lane sel667 R3-6)" {
    const a = std.testing.allocator;
    var map: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty;
    defer {
        var it = map.valueIterator();
        while (it.next()) |list| list.deinit(a);
        map.deinit(a);
    }
    var names: [24][8]u8 = undefined;
    for (&names, 0..) |*name, i| {
        const text = try std.fmt.bufPrint(name, "k{d}", .{i});
        try map.put(a, text, .empty);
    }
    const filter: KeyFilter = .of(&map);
    // Every key the map holds passes: a filter never turns a rule away.
    var it = map.keyIterator();
    while (it.next()) |key| try std.testing.expect(filter.mayHold(keyHash(key.*)));
    // Most keys it does not hold are turned away without a probe.
    var turned: usize = 0;
    for (0..1000) |i| {
        var buffer: [16]u8 = undefined;
        const other = try std.fmt.bufPrint(&buffer, "other-{d}", .{i});
        if (!filter.mayHold(keyHash(other))) turned += 1;
    }
    try std.testing.expect(turned >= 900);
}

test "a sheet's names are those of its selectors, wherever they are in them (GitHub #667, #1086)" {
    const contents = try Contents.parse(testing.allocator,
        \\.Plain > p:hover { color: red }
        \\[Data-A] { color: red }
        \\.a:not(.b > #one) em { color: red }
        \\p:is(.c, :where([data-b="1"])) + i { color: red }
        \\li:nth-child(2 of [data-c^="x"]) { color: red }
        \\li:nth-last-child(2 of #Two) { color: red }
        \\div:has(> [data-d]) { color: red }
        \\:host([data-e]) { color: red }
        \\::slotted(#three) { color: red }
        \\[*|data-f] { color: red }
        \\#four { & [data-g] { color: red } }
        \\@scope (#not-a-rules) { .d { color: red } }
        \\@media print { .e [data-b~="2"] { color: red } }
        \\[data-h][style] i:not(:lang(fr))::before { color: red }
    , .{});
    defer contents.destroy();
    const Found = struct {
        text: std.ArrayList(u8) = .empty,

        fn take(self: *@This(), named: Named) Allocator.Error!bool {
            switch (named) {
                .attribute => |attribute| try self.text.print(testing.allocator, "[{s}] ", .{attribute.lower_name}),
                .id => |id| try self.text.print(testing.allocator, "#{s} ", .{id}),
                .class => |class| try self.text.print(testing.allocator, ".{s} ", .{class}),
                .language => try self.text.appendSlice(testing.allocator, ":lang "),
            }
            return true;
        }
    };
    var found: Found = .{};
    defer found.text.deinit(testing.allocator);
    // The nested rule names its own attribute, then what its `&` stands for.
    for (contents.rules.items) |*rule| try testing.expect(try eachNamed(rule.complex, &found, Found.take));
    try testing.expectEqualStrings(".Plain [data-a] .a #one .b .c [data-b] [data-c] #Two [data-d] [data-e] #three [data-f] #four [data-g] #four .d [data-b] .e :lang [data-h] [style] ", found.text.items);
    try testing.expect(contents.names_style and !contents.names.language);

    try testing.expectEqual(@as(u32, 0), contents.names.attributes.count());
    try contents.readNames();
    const names = &contents.names;
    try testing.expect(names.language);
    // How many ask for the value of each.
    for ([_][]const u8{ "data-a", "data-b", "data-c", "data-d", "data-e", "data-f", "data-g", "data-h", "style" }, [_]u32{ 0, 2, 1, 0, 0, 0, 0, 0, 0 }) |name, values|
        try testing.expectEqual(@as(?u32, values), names.attributes.get(name));
    try testing.expectEqual(@as(u32, 9), names.attributes.count());
    // In any case of their letters, and hardly another.
    for ([_][]const u8{ "plain", "PLAIN", "a", "b", "c", "d", "e" }) |class| try testing.expect(names.classes.mayHold(foldedHash(class)));
    for ([_][]const u8{ "one", "two", "Two", "three", "four" }) |id| try testing.expect(names.ids.mayHold(foldedHash(id)));
    var held: usize = 0;
    for (0..1000) |i| {
        var buffer: [16]u8 = undefined;
        const other = foldedHash(try std.fmt.bufPrint(&buffer, "other-{d}", .{i}));
        held += @intFromBool(names.classes.mayHold(other)) + @as(usize, @intFromBool(names.ids.mayHold(other)));
    }
    try testing.expect(held <= 100);
    // A name with more letters than are hashed, in both cases.
    const long: [100]u8 = @splat('A');
    try testing.expectEqual(foldedHash(&long), foldedHash(&@as([100]u8, @splat('a'))));
}
