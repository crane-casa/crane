//! The @import rules a style sheet starts with.
//!
//! A style sheet's @import rules are its critical subresources: HTML waits
//! for them before it fires `load` or `error` at the `link` or `style`
//! element that owns the sheet (HTML 4.2.4.3, 4.2.6), and CSS Cascade fetches
//! each one ("fetch an @import"). This finds them: it reads the sheet's
//! tokens (tokenizer.zig), consumes its top-level rules as CSS Syntax's
//! "consume a stylesheet's contents" does, and keeps the URL of every valid
//! @import rule.
//!
//! An @import rule is valid only before every other rule except @charset
//! and @layer statements (CSS Cascade 5 section 2: "Any @import rules must
//! precede all other valid at-rules and style rules in a style sheet
//! (ignoring @charset and @layer statement rules) ... or else the @import
//! rule is invalid"). Its prelude starts with a URL: a <url-token>, a url()
//! function whose argument is a string, or a <string-token>.
//!
//! A rule that CSS drops ends no imports: "all other valid at-rules and style rules". That is an at-rule nobody knows, one with no block that has to have one
//! (`@media;`), and a style rule with a selector that is none, which who asks says (`Drops`): the selectors are not this module's. What is wrong in the prelude of an at-rule
//! that is known is not seen here, nor by dom/style/rules.zig, which has to count the same imports.
//!
//! The import's media query list is not evaluated: every import is fetched whose supports() condition holds (dom/style/rules.zig
//! `blocksImport`), as browsers fetch imports whose media does not match.
//!
//! The input is the sheet's bytes as UTF-8: bytes at or above 0x80 are
//! non-ASCII code points, which CSS treats as name code points, so a sheet in
//! another ASCII-compatible encoding yields the same rules. The URLs are
//! returned as written - escapes decoded, not yet parsed or resolved.
//!
//! Spec: https://drafts.csswg.org/css-syntax-3/#consume-stylesheet-contents
//! Spec: https://drafts.csswg.org/css-cascade-5/#at-import

const std = @import("std");
const Allocator = std.mem.Allocator;
const tokenizer = @import("tokenizer.zig");
const Tokenizer = tokenizer.Tokenizer;
const Token = tokenizer.Token;
const TokenType = tokenizer.TokenType;
const resources = @import("resource_values.zig");
const RequestModifiers = resources.RequestModifiers;

/// An @import's request: its URL (escapes decoded) and the url()'s
/// CSS Values 5 §4.1.1 request modifiers, both owned.
pub const ImportRequest = struct {
    url: []u8,
    modifiers: RequestModifiers = .{},
    /// What its rule says behind the URL. BORROWED: of the sheet's text.
    conditions: []const u8 = "",

    pub fn deinit(self: *ImportRequest, allocator: Allocator) void {
        allocator.free(self.url);
        self.modifiers.deinitOwned(allocator);
    }
};

/// Whether CSS drops the style rule whose prelude is `selector`.
pub const Drops = *const fn (allocator: Allocator, selector: []const u8) Allocator.Error!bool;

fn dropsNone(_: Allocator, _: []const u8) Allocator.Error!bool {
    return false;
}

/// Whether the at-rule `name` (lowercase) is one, which ends the imports where it has a block.
pub fn isKnown(name: []const u8) bool {
    const names = [_][]const u8{ "media", "supports", "container", "layer", "scope", "starting-style", "keyframes", "-webkit-keyframes", "property", "function", "position-try", "font-palette-values", "font-feature-values", "view-transition", "counter-style", "font-face", "page" };
    for (names) |known| if (tokenizer.nameEql(name, known)) return true;
    return false;
}

/// The URL of every valid @import rule at the start of `sheet`, in order.
/// Owned by the caller: free with `freeUrls`.
pub fn importUrls(allocator: Allocator, sheet: []const u8) Allocator.Error![][]u8 {
    const requests = try importRequests(allocator, sheet, dropsNone);
    defer allocator.free(requests);
    const urls = allocator.alloc([]u8, requests.len) catch |err| {
        for (requests) |*request| request.deinit(allocator);
        return err;
    };
    for (requests, urls) |*request, *url| {
        url.* = request.url;
        request.modifiers.deinitOwned(allocator);
    }
    return urls;
}

/// Every valid @import rule's request at the start of `sheet`, in order -
/// the rules dom/style/rules.zig's buildImport keeps, so the index of each
/// is the one the fetched sheet is delivered by. Owned by the caller: free
/// with `freeRequests`.
pub fn importRequests(allocator: Allocator, sheet: []const u8, drops: Drops) Allocator.Error![]ImportRequest {
    var urls: std.ArrayList(ImportRequest) = .empty;
    errdefer {
        for (urls.items) |*url| url.deinit(allocator);
        urls.deinit(allocator);
    }
    var tokens = Tokenizer.init(sheet);
    // "Consume a stylesheet's contents", with the top-level flag set, as far as an @import may stand: a sheet has them before all its other rules,
    // and is not read for them behind the first of those. (Each sheet was, to its end, token by token; GitHub #1042.)
    while (true) {
        const begins = tokens.pos;
        const token = tokens.next();
        switch (token.token_type) {
            .eof => break,
            // Whitespace, and at the top level <CDO-token> and <CDC-token>,
            // are skipped.
            .whitespace, .cdo, .cdc => {},
            .at_keyword => {
                const import = tokenizer.nameEql(token.value, "import");
                const layer = tokenizer.nameEql(token.value, "layer");
                const is_other = !import and !layer and !tokenizer.nameEql(token.value, "charset");
                // (An @namespace is one that no @import comes behind.)
                if (is_other and tokenizer.nameEql(token.value, "namespace")) break;
                const is_known = is_other and isKnown(token.value);
                const rule = try consumeAtRuleHead(allocator, &tokens);
                if (is_known and rule.has_block) break;
                // A @layer statement may precede the imports, and @charset is
                // ignored where it stands. A @layer block is a rule.
                if (layer and rule.has_block) break;
                if (rule.has_block) try consumeBlockContents(allocator, &tokens, .right_brace);
                // An @import with a {} block is invalid; so is one with
                // no URL. Neither ends the imports: an invalid rule is
                // dropped as if it were not there.
                if (!import or rule.has_block) continue;
                var url = try importUrl(allocator, sheet, rule.prelude) orelse continue;
                urls.append(allocator, url) catch |err| {
                    url.deinit(allocator);
                    return err;
                };
            },
            // A qualified rule.
            else => {
                const selector = try consumeSelector(allocator, &tokens, token) orelse break;
                const text = std.mem.trim(u8, sheet[begins..selector], " \t\r\n\x0c");
                if (std.mem.indexOf(u8, text, "/*") != null or !try drops(allocator, text)) break;
                try consumeBlockContents(allocator, &tokens, .right_brace);
            },
        }
    }
    return urls.toOwnedSlice(allocator);
}

/// Free what `importUrls` returned.
pub fn freeUrls(allocator: Allocator, urls: [][]u8) void {
    for (urls) |url| allocator.free(url);
    allocator.free(urls);
}

/// Free what `importRequests` returned.
pub fn freeRequests(allocator: Allocator, requests: []ImportRequest) void {
    for (requests) |*request| request.deinit(allocator);
    allocator.free(requests);
}

/// A byte range of the sheet.
const Span = struct { start: usize, end: usize };

/// An at-rule's head, as "consume an at-rule" reads it: the span of its
/// prelude, and whether a {} block comes behind it rather than a semicolon or
/// EOF.
const AtRuleHead = struct {
    prelude: Span,
    has_block: bool,
};

/// The prelude of a style rule, which `first` begins, up to its {} block, whose `{` is consumed: where that is. Null: the sheet ends first.
fn consumeSelector(allocator: Allocator, tokens: *Tokenizer, first: Token) Allocator.Error!?usize {
    if (first.token_type == .left_brace) return tokens.pos - 1;
    try consumeComponentValue(allocator, tokens, first);
    while (true) {
        const before = tokens.pos;
        const token = tokens.next();
        switch (token.token_type) {
            .eof => return null,
            .left_brace => return before,
            else => try consumeComponentValue(allocator, tokens, token),
        }
    }
}

/// "Consume an at-rule", its at-keyword consumed, up to its {} block: the
/// prelude runs to a semicolon, the block's `{` (consumed too) or EOF.
fn consumeAtRuleHead(allocator: Allocator, tokens: *Tokenizer) Allocator.Error!AtRuleHead {
    const start = tokens.pos;
    while (true) {
        const before = tokens.pos;
        const token = tokens.next();
        switch (token.token_type) {
            .semicolon, .eof, .left_brace => return .{ .prelude = .{ .start = start, .end = before }, .has_block = token.token_type == .left_brace },
            else => try consumeComponentValue(allocator, tokens, token),
        }
    }
}

/// "Consume a component value" that starts with `token`: a simple block's
/// contents through its closing token. (A function's "(" is the token after
/// its name, and opens a block of its own.)
fn consumeComponentValue(allocator: Allocator, tokens: *Tokenizer, token: Token) Allocator.Error!void {
    const close: TokenType = switch (token.token_type) {
        .left_paren => .right_paren,
        .left_bracket => .right_bracket,
        .left_brace => .right_brace,
        else => return,
    };
    try consumeBlockContents(allocator, tokens, close);
}

/// "Consume a simple block", after its opening token: nested component
/// values through `close`, or to EOF. Iterative over a stack of the closing
/// tokens still expected (as rules.zig's consumeBlockRest; Blink's
/// CSSTokenizer block_stack_, Gecko cssparser's consume_until_end_of_block):
/// a sheet of 60,000 nested blocks must not take a native frame each.
fn consumeBlockContents(allocator: Allocator, tokens: *Tokenizer, close: TokenType) Allocator.Error!void {
    var expected: std.ArrayList(TokenType) = .empty;
    defer expected.deinit(allocator);
    try expected.append(allocator, close);
    while (true) {
        const token = tokens.next();
        if (token.token_type == .eof) return;
        if (token.token_type == expected.items[expected.items.len - 1]) {
            _ = expected.pop();
            if (expected.items.len == 0) return;
            continue;
        }
        const nested: ?TokenType = switch (token.token_type) {
            .left_paren => .right_paren,
            .left_bracket => .right_bracket,
            .left_brace => .right_brace,
            else => null,
        };
        if (nested) |n| try expected.append(allocator, n);
    }
}

/// The URL an @import rule's prelude starts with, as the spec's value
/// (escapes decoded), and its request modifiers; null when it starts with
/// none: `[ <url> | <string> ]`, where <url> is a <url-token> or
/// url( <string> <url-modifier>* ) - Values 5 §4.1.1's request modifiers
/// only, each once (as buildImport).
fn importUrl(allocator: Allocator, sheet: []const u8, prelude: Span) Allocator.Error!?ImportRequest {
    var tokens = Tokenizer.init(sheet[0..prelude.end]);
    tokens.pos = prelude.start;
    const first = nextNonWhitespace(&tokens);
    switch (first.token_type) {
        .url => return .{ .url = try tokenizer.decode(allocator, first.value), .conditions = sheet[tokens.pos..prelude.end] },
        .string => return .{ .url = try tokenizer.decode(allocator, first.stringContents()), .conditions = sheet[tokens.pos..prelude.end] },
        .function => {
            if (!tokenizer.nameEql(first.value, "url")) return null;
            if (tokens.next().token_type != .left_paren) return null;
            const argument = nextNonWhitespace(&tokens);
            if (argument.token_type != .string) return null;
            var modifiers = (try RequestModifiers.consume(allocator, resources.SkippingTokenizer{ .tok = &tokens })) orelse return null;
            errdefer modifiers.deinitOwned(allocator);
            return .{ .url = try tokenizer.decode(allocator, argument.stringContents()), .modifiers = modifiers, .conditions = sheet[@min(tokens.pos, prelude.end)..prelude.end] };
        },
        else => return null,
    }
}

fn nextNonWhitespace(tokens: *Tokenizer) Token {
    var token = tokens.next();
    while (token.token_type == .whitespace) token = tokens.next();
    return token;
}

// ============================================================================
// Tests
// ============================================================================

fn expectImports(sheet: []const u8, expected: []const []const u8) !void {
    const urls = try importUrls(std.testing.allocator, sheet);
    defer freeUrls(std.testing.allocator, urls);
    try std.testing.expectEqual(expected.len, urls.len);
    for (expected, urls) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "an @import's URL: a url token, a url() string, or a string" {
    try expectImports("@import url(a.css);", &.{"a.css"});
    try expectImports("@import \"b.css\";", &.{"b.css"});
    try expectImports("@import 'c.css' screen;", &.{"c.css"});
    try expectImports("@import url(\"d.css\") screen and (min-width: 1px);", &.{"d.css"});
    try expectImports("@import url(  e.css  );", &.{"e.css"});
    try expectImports("@import url( 'f.css' );", &.{"f.css"});
    try expectImports("@import url(g.css) supports(display: grid) print;", &.{"g.css"});
}

test "@import is ASCII case-insensitive, and its name may be escaped" {
    try expectImports("@IMPORT url(a.css);", &.{"a.css"});
    try expectImports("@\\69mport \"b.css\";", &.{"b.css"});
    try expectImports("@import URL(c.css);", &.{"c.css"});
}

test "escapes in the URL are decoded" {
    try expectImports("@import url(a\\)b.css);", &.{"a)b.css"});
    try expectImports("@import \"\\62 .css\";", &.{"b.css"});
    try expectImports("@import \"c\\\"d.css\";", &.{"c\"d.css"});
}

test "imports come before every rule but @charset and @layer statements" {
    try expectImports("@charset \"utf-8\"; @import 'a.css'; @import url(b.css);body {color: green; }", &.{ "a.css", "b.css" });
    try expectImports("@layer base; @import 'c.css';", &.{"c.css"});
    try expectImports("body {} @import url(d.css);", &.{});
    try expectImports("@layer base {} @import 'e.css';", &.{});
    try expectImports("@media screen { @import 'f.css'; } @import 'g.css';", &.{});
    try expectImports("@namespace svg url(x); @import 'h.css';", &.{});
}

test "an @import without a URL, or with a block, is dropped and the next may follow" {
    try expectImports("@import; @import 'a.css';", &.{"a.css"});
    try expectImports("@import url(b .css); @import 'c.css';", &.{"c.css"});
    try expectImports("@import url(d.css) {} @import 'e.css';", &.{"e.css"});
    try expectImports("@import foo(bar); @import 'f.css';", &.{"f.css"});
}

test "comments, CDO and CDC are skipped; an unterminated rule ends at EOF" {
    try expectImports("/* @import url(x.css); */ @import url(a.css);", &.{"a.css"});
    try expectImports("<!-- @import \"b.css\"; -->", &.{"b.css"});
    try expectImports("@import \"c.css\"", &.{"c.css"});
    try expectImports("@import url(d.css", &.{"d.css"});
    try expectImports("", &.{});
    try expectImports("   \n\t", &.{});
}

test "a data: URL with an @import of its own is one URL" {
    try expectImports(
        "@import url(\"data:text/css,@import url('http://x/a.css')\");",
        &.{"data:text/css,@import url('http://x/a.css')"},
    );
    try expectImports(
        "@import url(\"http://x/slow.css\"); @import url(\"http://x/404.css\");",
        &.{ "http://x/slow.css", "http://x/404.css" },
    );
}

test "a block's contents never end the rule it is in" {
    // Braces, semicolons and quotes inside blocks, functions and strings.
    try expectImports("@import url(\"a;{b.css\");", &.{"a;{b.css"});
    try expectImports("@import 'c.css' supports(x: (y; z));@import 'd.css';", &.{ "c.css", "d.css" });
    try expectImports("a { content: '}'; } @import 'e.css';", &.{});
}
