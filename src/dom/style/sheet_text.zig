//! A style sheet's rules, made one after the other from where each stands in the text (GitHub #1042, #1011).
//!
//! "Parse a stylesheet's contents" (CSS Syntax 3 5.4.3) and what CSS makes of it, in one walk: a rule is found, made and in its list before the next
//! is looked at. The text of a whole sheet was made a tree of rules first, with a block of the heap for each name, selector and value in it, and the
//! records that stay were made of that tree: 118,000 instructions for a sheet of three rules, a fourth of them for a selector's tokens.
//!
//! - A style rule's selector of names and marks (selector/plain.zig) and its declarations, whatever their values (css/block_text.zig), are read where
//!   they stand. Its record, its selectors and its declarations are one block of the heap, as long as they take, and its selector's text another.
//! - Any other selector is read by the selector parser, of its own text. A rule whose selector is invalid is dropped with nothing made for it.
//! - What is in a group - @media, @supports, @layer, @container, @starting-style - and in a style rule (CSS Nesting 1) is read the same way.
//! - Every other at-rule, and whatever the bytes alone do not tell, is read by its tokens (css.rules.Tokens), one thing at a time.
//! - Of a longer sheet a style rule's declarations stay in the text until something asks for them: its first match, or script (`Later`, `readBlock`;
//!   GitHub #1080). Blink does so for linked sheets (CSSLazyParsingState; StyleRule::Properties, core/css/style_rule.cc). WebKit had it for them too
//!   from 2016 to 2022 (CSSDeferredParser), and Gecko reads all at once.
//!
//! What comes of it is what the tokens of the whole text make (`rules.parseSheetSource`): the tests hold the two beside each other, and a Debug build
//! does for each style rule.
//!
//! Blink goes through a sheet the same way (CSSParserImpl::ConsumeRuleList, core/css/parser/css_parser_impl.cc), and a StyleRule there has its selectors
//! behind it in its block (core/css/style_rule.h, AdditionalBytesForSelectors), its declarations in one of their own (CSSPropertyValueSet). Gecko reads
//! rule by rule too (TopLevelRuleParser, servo/components/style/stylesheets/rule_parser.rs), WebKit from the tokens of the whole text
//! (CSSParser::parseSheet, css/parser/CSSParser.cpp).

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const css = @import("css");
const sheet_says = @import("sheet_says.zig");
const selector = @import("selector");
const rules = @import("rules.zig");

const Rule = rules.Rule;
const BuildOptions = rules.BuildOptions;
const DeclarationBlock = css.declarations.DeclarationBlock;
const Entry = css.declarations.Entry;
const BlockText = css.block_text.BlockText;
const Tokens = css.rules.Tokens;

/// The style rule that `text` is, and nothing else but white space; what CSSOM's insertRule() is given. Null for any other text, and where the tokens
/// have to say: css.rules.parseRule does.
pub fn one(options: BuildOptions, text: []const u8) Allocator.Error!?*Rule {
    // (In an @function body no style rule stands: CSS Mixins 1 2.1.2.)
    if (options.in_function) return null;
    var reader: Reader = undefined;
    reader.start(options.parse.allocator, text);
    defer reader.end();
    const at = css.block_text.afterSpace(text, 0, false) orelse return null;
    if (at == text.len or text[at] == '@') return null;
    const read = switch (try reader.styleRule(options, at)) {
        .rule => |read| read,
        .dropped, .tokens => return null,
    };
    const behind = css.block_text.afterSpace(text, read.end, false) orelse text.len + 1;
    if (behind == text.len) return read.rule;
    read.rule.unref();
    return null;
}

/// The rules of the sheet `text`, each given to `into`.
pub fn sheet(into: *rules.SheetBuilder, text: []const u8) Allocator.Error!void {
    var reader: Reader = undefined;
    reader.start(into.options.parse.allocator, text);
    defer reader.end();
    var at: usize = 0;
    while (true) {
        at = css.block_text.afterSpace(text, at, false) orelse at;
        if (at == text.len) return;
        const position = into.position;
        // (`<!--` and `-->` are nothing between rules.)
        if (text[at] != '@' and text[at] != '<' and text[at] != '-') {
            try into.leavePreamble();
            switch (try reader.styleRule(into.options, at)) {
                .rule => |read| {
                    try into.keep(read.rule);
                    at = read.end;
                    continue;
                },
                // (An @import may stand behind what is no rule.)
                .dropped => |end| {
                    into.goBack(position);
                    at = end;
                    continue;
                },
                .tokens => into.goBack(position),
            }
        }
        var item = try reader.tokens.sheetItem(at);
        defer item.free(reader.tokens.parser.allocator);
        at = reader.tokens.end();
        switch (item) {
            .end => return,
            // (What is no rule to CSS Syntax does not end the preamble.)
            .nothing => into.goBack(position),
            .declaration => invariant.fail(@src(), "at a sheet's top level there are rules"),
            .rule => |*parsed| if (reader.tokens.leftOpen()) {
                try into.leavePreamble();
                const read = try reader.group(&into.options, parsed, at);
                if (read.rule) |rule| try into.keep(rule);
                at = read.end;
            } else try into.add(parsed),
        }
    }
}

/// The text of a sheet whose rules' declarations are read when something asks for them, and what they are read with (GitHub #1080). Each of those rules
/// holds it, and gives its hold back when they are read, or when it ends: with the last one the text goes.
pub const SheetSource = struct {
    allocator: Allocator,
    refs: u32 = 1,
    text: []const u8,
    /// The text is this one's to free: a sheet that gives its own keeps it until all of it is read.
    owns_text: bool,
    quirks: bool,
    /// There was something to resolve a url with. (There is none in what is read late, and what is kept of the rest says so.)
    resolves: bool,
    namespaces: ?*css.namespace_map.NamespaceMap,
    resources: ?*css.style_values.ResourceSource,

    fn create(options: *const css.properties.ParseOptions, text: []const u8, given: bool) Allocator.Error!*SheetSource {
        const a = options.allocator;
        const self = try a.create(SheetSource);
        errdefer a.destroy(self);
        self.* = .{
            .allocator = a,
            .text = if (given) text else try a.dupe(u8, text),
            .owns_text = !given,
            .quirks = options.quirks,
            .resolves = options.url_resolver != null,
            .namespaces = options.namespaces,
            .resources = options.resource_source,
        };
        if (self.namespaces) |map| map.retain();
        if (self.resources) |source| source.ref();
        return self;
    }

    pub fn unref(self: *SheetSource) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        if (self.namespaces) |map| map.release();
        if (self.resources) |source| source.unref();
        if (self.owns_text) self.allocator.free(self.text);
        self.allocator.destroy(self);
    }

    fn parseOptions(self: *const SheetSource) css.properties.ParseOptions {
        return .{
            .allocator = self.allocator,
            .quirks = self.quirks,
            .url_resolver = if (self.resolves) .{ .context = self, .resolve = noUrl } else null,
            .namespaces = self.namespaces,
            .resource_source = self.resources,
        };
    }

    /// css.block_text.laterEnd leaves no url in what is read late: it would stay as it is written.
    fn noUrl(_: *const anyopaque, _: Allocator, url: []const u8) ?[]u8 {
        if (comptime builtin.mode == .debug) std.debug.panic("a url in declarations that were read late: {s}", .{url});
        return null;
    }
};

/// The text of a sheet that is read, some of whose rules' declarations may stay in it (`rules.readSheet`).
pub const Later = struct {
    text: []const u8,
    given: bool,
    /// Made for the first rule that needs it. This is a hold of it.
    source: ?*SheetSource = null,

    /// The shortest text of which they do: a few rules cost less than what is kept to read them late. A component's sheet is one to three kilobytes, and a
    /// few of its rules match in an instance (GitHub #1129).
    pub const least = 1024;

    /// A hold for one more rule.
    fn hold(self: *Later, options: *const css.properties.ParseOptions) Allocator.Error!*SheetSource {
        const source = self.source orelse made: {
            self.source = try .create(options, self.text, self.given);
            break :made self.source.?;
        };
        source.refs += 1;
        return source;
    }

    /// All of the sheet is read: a text that was given is the rules' now, if there are any that need it. Whether it is.
    pub fn takeText(self: *Later) bool {
        const source = self.source orelse return false;
        source.owns_text = true;
        return self.given;
    }

    pub fn deinit(self: *Later) void {
        if (self.source) |source| source.unref();
        self.source = null;
    }
};

/// The declarations of the style rule `rule`, which nobody asked for yet: `unread` says where they are.
pub fn readBlock(rule: *Rule, unread: *const Rule.Unread) Allocator.Error!void {
    const source = unread.source;
    var reader: Reader = undefined;
    reader.start(source.allocator, source.text);
    defer reader.end();
    const options = source.parseOptions();
    const end_of_it = try reader.declarationsAt(&options, unread.from);
    invariant.assert(end_of_it == unread.to, @src());
    rule.data.style.block = try reader.declared.moveOut();
    source.unref();
}

const Reader = struct {
    text: []const u8,
    tokens: Tokens,
    /// The declarations of the rule that is read, until it is known how much room they take.
    declared: DeclarationBlock,
    /// How many rules' blocks are open around the place that is read (css.rules.max_nested_blocks).
    depth: usize,
    /// `declared`'s first memory: most rules have fewer.
    room: [12]Entry,
    /// What `declared` has while a rule's own are read.
    seen: DeclarationBlock.Seen,

    const Read = union(enum) {
        rule: struct { rule: *Rule, end: usize },
        /// CSS drops it, and it ends there.
        dropped: usize,
        /// The tokens have to say what stands there.
        tokens,
    };

    /// (In its place: `declared` is in it.)
    fn start(self: *Reader, allocator: Allocator, text: []const u8) void {
        self.text = text;
        self.tokens = .init(allocator, text);
        self.depth = 0;
        self.declared = .initIn(allocator, &self.room);
        self.seen = .empty;
    }

    fn end(self: *Reader) void {
        self.seen.deinit(self.declared.allocator);
        self.declared.deinit();
    }

    /// The qualified rule at `at`, as a style rule.
    fn styleRule(self: *Reader, options: BuildOptions, at: usize) Allocator.Error!Read {
        // Past the bound a rule's block is the enclosing one's (css.rules).
        if (self.depth >= css.rules.max_nested_blocks) return .tokens;
        const a = options.parse.allocator;
        // (The bound counts the selector's own brackets.)
        const plainly = readsPlainly(&options) and self.depth + selector.plain.most_open < css.rules.max_nested_blocks;
        const counts = if (plainly) selector.plain.Counts.of(self.text[at..], options.nesting != null) else null;
        const brace = if (counts) |known| at + known.end else css.block_text.blockOf(self.text, at) orelse return .tokens;
        if (brace == self.text.len) return .tokens;
        const prelude = self.text[at..brace];
        var parsed: ?selector.CssomSelector = null;
        if (counts == null) {
            if (self.depth + std.mem.countScalar(u8, prelude, '(') + std.mem.countScalar(u8, prelude, '[') >= css.rules.max_nested_blocks) return .tokens;
            parsed = try selectorOf(&options, prelude) orelse return self.dropped(brace + 1);
        }
        errdefer if (parsed) |read| rules.freeSelector(a, read);
        if (options.later) |later| if (css.block_text.laterEnd(self.text, brace + 1)) |close| if (close.at != brace + 1) {
            const source = try later.hold(&options.parse);
            const rule = self.makeLater(&options, prelude, counts, &parsed, source, brace + 1, close.at) catch |err| {
                source.unref();
                return err;
            } orelse {
                source.unref();
                return .{ .dropped = close.at + 1 };
            };
            rule.data.style.block.kind.animated = close.updates;
            // (A rule in another is held to its tokens with that one.)
            if (comptime builtin.mode == .debug) if (options.nesting == null) self.checkLater(&options, self.text[at .. close.at + 1], rule);
            return .{ .rule = .{ .rule = rule, .end = close.at + 1 } };
        };

        self.depth += 1;
        defer self.depth -= 1;
        errdefer self.declared.clear();
        var inside: BlockText = .{ .text = self.text, .at = brace + 1 };
        // What comes behind the declarations, when the tokens had to say what it is.
        var found: ?Tokens.Item = null;
        defer if (found) |*item| item.free(self.tokens.parser.allocator);
        self.seen.clear();
        const more = while (true) switch (try self.declared.addTexts(options.parse, &inside, &self.seen)) {
            .end => {
                inside.at += 1;
                break false;
            },
            .rule, .at_rule => break true,
            .unknown => {
                var item = try self.tokens.blockItem(inside.at, self.depth);
                switch (item) {
                    .declaration => |declaration| {
                        defer item.free(self.tokens.parser.allocator);
                        try self.declared.appendDeclarations(options.parse, &.{declaration});
                        self.seen.readAgain(&self.declared);
                    },
                    .nothing => {},
                    .end => {
                        inside.at = self.tokens.end();
                        break false;
                    },
                    .rule => {
                        found = item;
                        break true;
                    },
                }
                inside.at = self.tokens.end();
            },
        };

        const rule = try self.make(&options, prelude, counts, &parsed, if (more) .more else .whole) orelse {
            self.declared.clear();
            return if (more) .tokens else .{ .dropped = inside.at };
        };
        if (more) {
            errdefer rule.unref();
            const item = found;
            found = null;
            inside.at = try self.contents(options, rule, inside.at, item);
        }
        if (comptime builtin.mode == .debug) if (self.depth == 1 or options.nesting == null) self.check(&options, self.text[at..inside.at], rule);
        return .{ .rule = .{ .rule = rule, .end = inside.at } };
    }

    /// `make` of a rule whose declarations stay in the text, `source`'s, from `from` to `to`. The hold of it is the rule's then.
    fn makeLater(self: *Reader, options: *const BuildOptions, prelude: []const u8, counts: ?selector.plain.Counts, parsed: *?selector.CssomSelector, source: *SheetSource, from: usize, to: usize) Allocator.Error!?*Rule {
        const rule = try self.make(options, prelude, counts, parsed, .later) orelse return null;
        rule.data.style.block.kind.unread = true;
        rule.unread().?.* = .{ .source = source, .from = @intCast(from), .to = @intCast(to) };
        return rule;
    }

    /// The declarations from `from` to the end of their block, into `declared`: where that is. There is no rule and no at-rule among them.
    fn declarationsAt(self: *Reader, options: *const css.properties.ParseOptions, from: usize) Allocator.Error!usize {
        var inside: BlockText = .{ .text = self.text, .at = from };
        self.seen.clear();
        while (true) switch (try self.declared.addTexts(options.*, &inside, &self.seen)) {
            .end => return inside.at,
            .rule, .at_rule => invariant.fail(@src(), "a block with a rule in it is read with its sheet"),
            .unknown => {
                var item = try self.tokens.blockItem(inside.at, 1);
                defer item.free(self.tokens.parser.allocator);
                inside.at = self.tokens.end();
                switch (item) {
                    .declaration => |declaration| {
                        try self.declared.appendDeclarations(options.*, &.{declaration});
                        self.seen.readAgain(&self.declared);
                    },
                    .nothing => {},
                    // (Behind the brace.)
                    .end => return inside.at - 1,
                    .rule => invariant.fail(@src(), "a block with a rule in it is read with its sheet"),
                }
            },
        };
    }

    /// The end of the rule whose block begins at `from`, and nothing of it kept.
    fn dropped(self: *Reader, from: usize) Read {
        var inside: BlockText = .{ .text = self.text, .at = from };
        while (true) switch (inside.next()) {
            .declaration => {},
            .end => return .{ .dropped = inside.at + 1 },
            .rule, .at_rule, .unknown => return .tokens,
        };
    }

    /// The record of a style rule: of the selector `prelude`, `counts` of it or `parsed`, which is taken, and of the declarations that were read.
    /// Null for a selector that is invalid.
    fn make(self: *Reader, options: *const BuildOptions, prelude: []const u8, counts: ?selector.plain.Counts, parsed: *?selector.CssomSelector, what: What) Allocator.Error!?*Rule {
        if (counts) |known| {
            if (try self.makePlain(options, prelude, known, what)) |rule| return rule;
            parsed.* = try selectorOf(options, prelude) orelse return null;
        }
        // (Where this fails the caller frees what is parsed.)
        const a = options.parse.allocator;
        const list = &parsed.*.?;
        const behind: Behind = .of(.{}, self.declared.length(), what);
        const bytes = try behind.block(a);
        errdefer a.free(bytes);
        const resolved = try rules.resolveIfNeeded(a, &list.selectors, options.nesting, what == .more);
        const taken = list.*;
        parsed.* = null;
        return self.write(a, bytes, &behind, taken.text, taken.selectors, resolved);
    }

    /// `make` of a selector of names and marks, in the rule's own block. Null where a pseudo-class in it is none that is a word alone, or the parser's.
    fn makePlain(self: *Reader, options: *const BuildOptions, prelude: []const u8, counts: selector.plain.Counts, what: What) Allocator.Error!?*Rule {
        const a = options.parse.allocator;
        const nested = options.nesting != null;
        const behind: Behind = .of(counts, self.declared.length(), what);
        const bytes = try behind.block(a);
        errdefer a.free(bytes);
        // (`Rule.Behind.has_names`)
        const block = try a.alloc(u8, counts.text + if (counts.names == 0) 0 else 4 + counts.names);
        errdefer a.free(block);
        const text = block[0..counts.text];
        if (counts.names != 0) std.mem.writeInt(u32, block[counts.text..][0..4], counts.names, .little);
        const list = selector.plain.write(prelude, nested, &counts, .{
            .text = text,
            .names = if (counts.names == 0) &.{} else block[counts.text + 4 ..],
            .complexes = behind.slice(selector.ComplexSelector, bytes, behind.complexes, counts.all.complexes),
            .pairs = behind.slice(selector.parser.CombinatorPair, bytes, behind.pairs, counts.all.pairs),
            .simples = behind.slice(selector.SimpleSelector, bytes, behind.simples, counts.all.simples),
            .lists = behind.slice(selector.SelectorList, bytes, behind.lists, counts.lists),
            .attributes = behind.slice(selector.AttributeSelector, bytes, behind.attributes, counts.attributes),
            .elements = behind.slice(selector.parser.PseudoElementSelector, bytes, behind.elements, counts.elements),
        }) orelse {
            a.free(block);
            a.free(bytes);
            return null;
        };
        if (comptime builtin.mode == .debug) selector.plain.check(a, prelude, nested, &list, text);
        const resolved = if (nested or what == .more) try rules.resolveIfNeeded(a, &list, options.nesting, what == .more) else null;
        const rule = self.write(a, bytes, &behind, text, list, resolved);
        rule.behind.has_names = counts.names != 0;
        return rule;
    }

    fn write(self: *Reader, a: Allocator, bytes: []align(@alignOf(Rule)) u8, behind: *const Behind, text: []u8, selectors: selector.SelectorList, resolved: ?*selector.SelectorList) *Rule {
        const rule: *Rule = @ptrCast(bytes.ptr);
        rule.* = .{ .allocator = a, .behind = .{ .bytes = @intCast(behind.end - @sizeOf(Rule)) }, .prelude = text, .data = .{ .style = .{
            .selectors = selectors,
            .block = self.declared.moveTo(behind.slice(Entry, bytes, behind.entries, self.declared.length())),
            .resolved = resolved,
        } } };
        return rule;
    }

    /// Debug: `rule` is what the tokens of `text` make. In memory of its own where that is enough, so that a page's rules cost the heap the same in every
    /// build.
    fn check(self: *const Reader, options: *const BuildOptions, text: []const u8, rule: *Rule) void {
        // (The user agent's sheets are read at each process's start: a test holds those once.)
        if (options.parse.user_agent) return;
        // By itself it could go deeper than where it stands.
        if (self.depth + std.mem.countScalar(u8, text, '{') > css.rules.max_nested_blocks) return;
        var room: [16 * 1024]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&room, options.parse.allocator);
        const a = first.allocator();
        var parsed = css.rules.parseRule(a, text) catch return;
        defer if (parsed) |*read| read.deinitOwned(a);
        var own = options.*;
        own.parse.allocator = a;
        const made = if (parsed) |*read| rules.build(own, read, .nested) catch return else null;
        defer if (made) |other| other.unref();
        if (made == null or !rules.same(rule, made.?)) std.debug.panic("a style rule is not what its tokens are: {s}", .{text});
    }

    /// Debug: `rule`, whose declarations stay in the text, is what the tokens of `text` make, once they are read as they will be, and what is said of it
    /// until then holds: it loads nothing, and what may animate says so. It is left as it was, and so is the heap (`check`).
    fn checkLater(self: *const Reader, options: *const BuildOptions, text: []const u8, rule: *Rule) void {
        const style = &rule.data.style;
        const unread = style.block;
        defer style.block = unread;
        const asked: css.declarations.Says = .{ .loads = true, .animates = true, .remembers = true, .snaps = true };
        const said = sheet_says.ofRule(rule, asked);
        var room: [8 * 1024]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&room, options.parse.allocator);
        const its = rule.unread().?.*;
        var own = its.source.parseOptions();
        own.allocator = first.allocator();
        var other: Reader = undefined;
        other.start(own.allocator, self.text);
        defer other.end();
        const close = other.declarationsAt(&own, its.from) catch return;
        invariant.assert(close == its.to, @src());
        style.block = other.declared;
        invariant.assert(!said.loads and sheet_says.ofBlock(&other.declared, asked).without(said).isNone(), @src());
        self.check(options, text, rule);
    }

    /// What stands in the block of `parent` from `from` on, `first` before it: rules, and runs of declarations between them (CSS Syntax 3 5.5.5, CSS
    /// Nesting 1 5; `rules.buildChildren` of the tokens' tree). To behind the block's end.
    fn contents(self: *Reader, around: BuildOptions, parent: *Rule, from: usize, first: ?Tokens.Item) Allocator.Error!usize {
        const options = rules.optionsInside(around, parent);
        var inside: BlockText = .{ .text = self.text, .at = from };
        var given = first;
        while (true) {
            if (given == null) switch (inside.next()) {
                .declaration => |written| {
                    // (Kept until the run ends, but for those of a run that goes on.)
                    const block = if (rules.runThatGoesOn(parent)) |rule| rule.blockPlace().? else &self.declared;
                    try block.addWritten(options.parse, written, null);
                    continue;
                },
                .end => {
                    try self.endRun(&options, parent);
                    return inside.at + 1;
                },
                .rule => {
                    try self.endRun(&options, parent);
                    switch (try self.styleRule(options, inside.at)) {
                        .rule => |read| {
                            _ = try rules.keepChild(&options, parent, read.rule);
                            inside.at = read.end;
                            continue;
                        },
                        .dropped => |behind| {
                            inside.at = behind;
                            continue;
                        },
                        .tokens => {},
                    }
                },
                .at_rule, .unknown => {},
            };
            var item = given orelse try self.tokens.blockItem(inside.at, self.depth);
            given = null;
            defer item.free(self.tokens.parser.allocator);
            inside.at = self.tokens.end();
            switch (item) {
                .nothing => {},
                .end => {
                    try self.endRun(&options, parent);
                    return inside.at;
                },
                .declaration => |declaration| {
                    const block = if (rules.runThatGoesOn(parent)) |rule| rule.blockPlace().? else &self.declared;
                    try block.appendDeclarations(options.parse, &.{declaration});
                },
                .rule => |*parsed| {
                    try self.endRun(&options, parent);
                    if (self.tokens.leftOpen()) {
                        const read = try self.group(&options, parsed, inside.at);
                        if (read.rule) |rule| _ = try rules.keepChild(&options, parent, rule);
                        inside.at = read.end;
                    } else try rules.addChild(options, parent, parsed);
                },
            }
        }
    }

    /// The declarations that stand behind a rule in `parent`'s block, up to the next, are a rule of their own (CSSNestedDeclarations). It ends the run
    /// whatever comes: a run that goes on is joined to it (`rules.runThatGoesOn`).
    fn endRun(self: *Reader, options: *const BuildOptions, parent: *Rule) Allocator.Error!void {
        const count = self.declared.length();
        if (count == 0) return;
        // (No declaration stands in a group that no style rule is around.)
        if (options.nesting == null) return self.declared.clear();
        const a = options.parse.allocator;
        const behind: Behind = .of(.{}, count, .whole);
        const bytes = try behind.block(a);
        const selectors = rules.declarationSelectors(a, options.nesting) catch |err| {
            a.free(bytes);
            return err;
        };
        const rule: *Rule = @ptrCast(bytes.ptr);
        rule.* = .{ .allocator = a, .behind = .{ .bytes = @intCast(behind.end - @sizeOf(Rule)) }, .prelude = &.{}, .data = .{ .nested_declarations = .{
            .selectors = selectors,
            .block = self.declared.moveTo(behind.slice(Entry, bytes, behind.entries, count)),
        } } };
        _ = try rules.keepChild(options, parent, rule);
    }

    /// The group rule `head`, whose block begins at `at`, and where that ends. No rule where CSS drops it.
    fn group(self: *Reader, options: *const BuildOptions, head: *const css.rules.Rule, at: usize) Allocator.Error!struct { rule: ?*Rule, end: usize } {
        self.depth += 1;
        defer self.depth -= 1;
        const rule = try rules.build(options.*, head, .nested) orelse return .{ .rule = null, .end = try self.tokens.skipContents(at, self.depth) };
        errdefer rule.unref();
        return .{ .rule = rule, .end = try self.contents(options.*, rule, at, null) };
    }
};

/// Whether selectors are read as `selector.plain` reads them: not where a namespace is every selector's (CSS Namespaces 3 2), and not in an @scope,
/// where `&` is another thing.
fn readsPlainly(options: *const BuildOptions) bool {
    if (options.parse.namespaces) |map| if (map.default != null) return false;
    return if (options.nesting) |around| around.kind == .style else true;
}

/// The selector `prelude` as the parser reads it, of its component values' text (css.rules). Null for an invalid one: "A style rule whose selector is
/// invalid is dropped."
fn selectorOf(options: *const BuildOptions, prelude: []const u8) Allocator.Error!?selector.CssomSelector {
    const a = options.parse.allocator;
    const text = try css.rules.serializeComponentValues(a, prelude);
    if (text.len == 0) {
        a.free(text);
        return null;
    }
    return rules.parseSheetSelector(a, text, options.parse.namespaces, if (options.nesting) |around| around.kind else null, options.parse.user_agent) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// What is known of a style rule's block when its record is made: all of it, that rules come into it next, or that it is read `later`.
const What = enum { whole, more, later };

/// Where a rule's selectors and declarations stand in its block, in bytes from its start.
const Behind = struct {
    complexes: usize,
    pairs: usize,
    simples: usize,
    lists: usize,
    attributes: usize,
    elements: usize,
    entries: usize,
    end: usize,

    fn of(counts: selector.plain.Counts, entries: usize, what: What) Behind {
        var self: Behind = undefined;
        self.end = @sizeOf(Rule);
        self.complexes = self.room(selector.ComplexSelector, counts.all.complexes);
        self.pairs = self.room(selector.parser.CombinatorPair, counts.all.pairs);
        self.simples = self.room(selector.SimpleSelector, counts.all.simples);
        self.lists = self.room(selector.SelectorList, counts.lists);
        self.attributes = self.room(selector.AttributeSelector, counts.attributes);
        self.elements = self.room(selector.parser.PseudoElementSelector, counts.elements);
        self.entries = self.room(Entry, entries);
        if (what == .later) _ = self.room(Rule.Unread, 1);
        return self;
    }

    /// Room for `count` of them behind all that has some, and where it is.
    inline fn room(self: *Behind, comptime T: type, count: usize) usize {
        comptime std.debug.assert(@alignOf(T) <= @alignOf(Rule) and @sizeOf(T) % @alignOf(Rule) == 0);
        const at = self.end;
        self.end += count * @sizeOf(T);
        return at;
    }

    /// The block, `Allocator.free` gives it back. (Allocator.alignedAlloc writes over all of it first, and every place of it is written here.)
    fn block(self: *const Behind, a: Allocator) Allocator.Error![]align(@alignOf(Rule)) u8 {
        const memory = a.rawAlloc(self.end, .of(Rule), @returnAddress()) orelse return error.OutOfMemory;
        return @alignCast(memory[0..self.end]);
    }

    inline fn slice(_: *const Behind, comptime T: type, bytes: []align(@alignOf(Rule)) u8, at: usize, count: usize) []T {
        return @as([*]T, @ptrCast(@alignCast(bytes[at..].ptr)))[0..count];
    }
};
