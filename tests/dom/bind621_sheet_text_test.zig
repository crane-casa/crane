//! Lane bind621 (GitHub #1042): a style sheet's rules, made from where each stands in its text (src/dom/style/sheet_text.zig), are the ones that the
//! tokens of the whole text make (`rules.parseSheetSource`, which DevTools reads a sheet by). So are those of a longer one, whose declarations are read
//! when something asks for them (GitHub #1080).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const rules = dom.style.rules;
const css = dom.style.css;
const Rule = rules.Rule;
const sweep = @import("root").poisoning.checkAllAllocationFailures;

const Options = struct { user_agent: bool = false, quirks: bool = false, late: bool = false };

/// `text` and white space behind it: as long as a sheet whose declarations are read late.
fn long(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    const space: [4096]u8 = @splat(' ');
    return std.mem.concat(allocator, u8, &.{ text, &space });
}

/// The rules of `short` both ways, held beside each other.
fn bothWays(allocator: std.mem.Allocator, short: []const u8, options: Options) !void {
    const text = if (options.late) try long(allocator, short) else short;
    defer if (options.late) allocator.free(text);
    const build: rules.BuildOptions = .{ .parse = .{ .allocator = allocator, .user_agent = options.user_agent, .quirks = options.quirks } };
    var made: std.ArrayList(*Rule) = .empty;
    defer free(allocator, &made);
    var imports: std.ArrayList(?*Rule) = .empty;
    defer {
        for (imports.items) |slot| if (slot) |rule| rule.unref();
        imports.deinit(allocator);
    }
    if (options.late) {
        _ = try rules.readSheet(build, text, .borrowed, &made, &imports);
    } else try rules.parseSheet(build, text, &made, &imports);
    var read: std.ArrayList(*Rule) = .empty;
    defer free(allocator, &read);
    allocator.free(try rules.parseSheetSource(build, text, &read));
    errdefer std.debug.print("of the sheet \"{f}\"\n", .{std.zig.fmtString(text[0..@min(text.len, 300)])});
    var imported: usize = 0;
    for (0..@max(read.items.len, made.items.len)) |i| {
        const a = if (i < read.items.len) read.items[i] else null;
        const b = if (i < made.items.len) made.items[i] else null;
        errdefer {
            say("made", b);
            say("of its tokens", a);
        }
        if (a == null or b == null) return error.AnotherRule;
        // (Each reading has a map of the namespaces that the sheet declares, which a value that is still to be replaced keeps.)
        if (!options.user_agent) try testing.expect(rules.same(b.?, a.?));
        try testing.expect(try sameTexts(allocator, a.?, b.?, options.user_agent));
        if (b.?.data == .import) {
            try testing.expectEqual(a.?.data.import.index, b.?.data.import.index);
            if (b.?.data.import.index) |index| try testing.expect(imports.items[index] == b.?);
            imported += 1;
        }
    }
    try testing.expect(imports.items.len >= imported);
}

fn free(allocator: std.mem.Allocator, list: *std.ArrayList(*Rule)) void {
    for (list.items) |rule| rule.unref();
    list.deinit(allocator);
}

fn say(how: []const u8, rule: ?*Rule) void {
    const one = rule orelse return std.debug.print("{s}: none\n", .{how});
    const text = one.serialize(testing.allocator) catch return;
    defer testing.allocator.free(text);
    std.debug.print("{s}: {s}, {s}\n", .{ how, @tagName(one.kind()), text });
}

/// `as_tokens`: a value whose function is the user agent's alone is kept as it is written, or as its tokens are.
fn sameTexts(allocator: std.mem.Allocator, a: *Rule, b: *Rule, as_tokens: bool) !bool {
    const x = try a.serialize(allocator);
    defer allocator.free(x);
    const y = try b.serialize(allocator);
    defer allocator.free(y);
    if (!as_tokens) return std.mem.eql(u8, x, y);
    const p = try css.rules.serializeComponentValues(allocator, x);
    defer allocator.free(p);
    const q = try css.rules.serializeComponentValues(allocator, y);
    defer allocator.free(q);
    return std.mem.eql(u8, p, q);
}

/// Texts that a page has, and some that none should.
const texts = [_][]const u8{
    "",                                                                                              " \n\t ",
    "a{}",                                                                                           "a { color: red }",
    "a{\\63olor:red;t\\6fp:0;-\\77 ebkit-transform:none;\\2d-x:1;left:0}b{\\--y:2}",                 ".c{caf\u{e9}:1;\u{e9}:2;color:red}",
    ".a{color:red}.b{color:blue}",                                                                   "/* c */ .a /* c */ { /* c */ color /* c */ : /* c */ red /* c */ ; /* c */ } /* c */",
    ".a{color:red;/* a } in it */}b{top:0}",                                                         "/* no end .a{color:red}",
    ".a{color:red}/* no end",                                                                        ".a{color:red;/* no end }",
    ".a{color:red",                                                                                  ".a{color:red;b{top:0}",
    ".a{color:rgb(1,2,3}b{top:0}",                                                                   ".a{color:red}}b{top:0}",
    ".a{color:red};b{top:0}",                                                                        "<!-- .a{color:red} --> b{top:0}",
    "@charset \"utf-8\";.a{color:red}",                                                              "@import \"a.css\";@import url(b.css) screen;.a{color:red}@import \"c.css\";",
    "@layer a,b;@import 'a.css';@layer c{.a{color:red}}@import 'b.css';",                            "@import 'a.css' supports(display:nope);@import url(b.css) layer(x.y) print;a{}",
    "@import 'a.css'{}@import 'b.css';a{}",                                                          "@namespace url(http://www.w3.org/1999/xhtml);a{color:red}*{top:0}",
    "@namespace s url(http://www.w3.org/2000/svg);s|a{color:red}x|a{top:0}a{left:0}",                "a{}@namespace s url(b);s|a{color:red}",
    "@import 'a';@namespace s url(b);@import 'c';@namespace t url(d);s|a{top:0}t|a{top:0}",          "@media print{.a{color:red}.b{color:blue}}",
    "@media print{color:red}",                                                                       "@media print{color:red;.a{top:0}left:0}",
    "@media print{@media screen{.a{top:0}}@supports (top:0){.b{top:0}}}",                            "@supports (display:grid){.a{top:0}}@supports (nope:nope){.a{top:0}}",
    "@supports not (display:grid) .a{top:0}",                                                        "@layer a{.a{top:0}@layer b{.b{top:0}}}@layer{.c{top:0}}@layer 1a{.d{top:0}}e{top:0}",
    "@container (min-width:1px){.a{top:0}}@container nope nope nope{.a{top:0}}b{top:0}",             "@starting-style{.a{top:0}}@starting-style x{.a{top:0}}",
    "@scope (.a) to (.b){:scope{top:0}& c{top:0}@media all{d{top:0}}}",                              "@function --f(){result:1px;@media all{result:2px}}",
    "@keyframes k{from{top:0}50%{top:1px;color:red}to{top:2px}}",                                    "@-webkit-keyframes k{0%{top:0}}@keyframes \"k\"{to{top:0}}",
    "@font-face{font-family:a;src:url(a.woff2) format(\"woff2\");unicode-range:U+0025-00FF,u+4??}",  "@page :first{margin:1cm;@top-left{content:\"a\"}}",
    "@property --p{syntax:\"<length>\";inherits:false;initial-value:0px}",                           "@counter-style c{system:cyclic;symbols:a}",
    "@nope{.a{top:0}}.b{top:0}",                                                                     "@nope;.b{top:0}",
    "@media{.a{top:0}}",                                                                             "@media print{.a{top:0}",
    "@media print{.a{top:0",                                                                         "@media (min-width:1px) and (max-width:2px),print{.a{top:0}}",
    ".a::before{content:\"\\f101\"}",                                                                ".a::after{content:'a;b}c{'}",
    ".a{content:\"a\\\"b\";top:0}",                                                                  ".a{content:\"a\nb\";top:0}.b{top:0}",
    ".a{background:url(data:image/gif;base64,R0lG) no-repeat}",                                      ".a{background:url( \"a;b\" ) , url( 'c}' )}",
    ".a{background:url(a b);top:0}.b{top:0}",                                                        ".a{background:URL(a;b);top:0}",
    ".a{width:calc(100% - (2px + 3em));height:min(1px,2px)}",                                        ".a{color:var(--x,red);--x:a  b;--y: { a: b } ;--z:}",
    ".a{--x:a;b{top:0}--y:c}",                                                                       ".a{--x:{b{c}};top:0}",
    ".a{--x:'a\\'b';--y:url(a;b);--z:[(])}",                                                         ".a{--x: !important;--y:a !important;--z:a!b}",
    ".a{color:red!important;top:0 ! important;left:0 !IMPORTANT;right:0 !important x;bottom:0 !ie}", ".a{*zoom:1;_height:1px;filter:progid:D.M.gradient(startColorstr='#80000000',endColorstr='#00');top:0}",
    ".a{width:100px\\9;top:0}",                                                                      ".a{c\\olor:red;to\\p:0}",
    ".a{COLOR:RED;Top:1PX;-WEBKIT-user-select:none}",                                                ".md\\:flex{display:flex}.w-1\\/2{width:50%}.\\31 a{top:0}",
    "[type=button],[data-x='a]b{'],a[href^=\"#\" i]{top:0}",                                         "a:not(.b):nth-child(2n+1)::before,:is(a,b) c{top:0}",
    "#\\31{top:0}.\\31 {top:0}.a#\\32,b{top:0}",                                                     ".\\32xl\\:p-0\\.5:hover>.\\[a\\&b\\]{top:0;.\\61 b\\-c &{left:0}}",
    "::-moz-focus-inner{border:0}a{top:0}",                                                          "a:nope{top:0}b{top:0}",
    "a,,b{top:0}c{top:0}",                                                                           "a{top:0}b{}c{;}d{;;top:0;;left:0}",
    "a:hover{top:0}",                                                                                "a{b:hover{top:0}}",
    "a{color:red;&:hover{color:blue}.b &{top:0}> c{left:0}top:1px;d{top:2px}left:3px;right:4px}",    "a{@media print{color:red;top:0}@supports (top:0){b{top:0}left:1px}color:blue}",
    "a{@nope{b{top:0}}color:red}",                                                                   "a{color:red;@nope;top:0;@media print{}left:0}",
    "a{@layer x{color:red}@layer y;top:0}",                                                          "a{@container (width>1px){color:red;b{top:0}}}",
    "a{@starting-style{color:red}b{@starting-style{top:0}}}",                                        "a{@import 'x';@namespace y;@font-face{font-family:a}@keyframes k{to{top:0}}top:0}",
    "a{color red;top:0}",                                                                            "a{color;top:0}",
    "a{:hover{top:0}}",                                                                              "a{color:{top:0}left:0}",
    "a{color:{};top:0}",                                                                             "a{color:red{top:0}left:0}",
    "a{b{top:0};c{top:0};;}",                                                                        "a{1px:2px;.5:x;top:0}",
    "a{\u{e9}:x;top:0;content:\"\u{e9}\"}",                                                          "\u{e9}{top:0}.\u{4e2d}\u{6587}{top:0}",
    "a{top:0}\x00b{top:0}",                                                                          "a\r\n{\r\ntop:0;\r\n}\r\n",
    "--x:hover{top:0}b{top:0}",                                                                      "--x{top:0}b{top:0}",
    "a{--x:hover{top:0}left:0}",                                                                     "-x{top:0}-->{top:0}",
    "a{speak:none;zoom:1;src:x;font-feature-settings:\"a\" 1}",                                      "a{display:-webkit-box;display:-ms-flexbox;display:flex;margin:0;margin-left:1px;margin:2px}",
    "a{all:unset;all:initial}",                                                                      "a{font:italic bold 12px/30px Georgia,\"Times New Roman\",serif;transition:color .15s ease-in-out,opacity 1s}",
    "a{background-image:linear-gradient(90deg,rgba(0,0,0,.5) 0,transparent 50%),url(\"a.png\")}",    "a{grid-template:\"a b\" 1fr \"c d\" 2fr/auto 1fr;grid-area:1/2/3/4}",
    "a{margin:1px 2px 3px 4px!important;margin-top:0;padding:0 calc(1px + 2px)}",                    "a{width:random(1px,2px);height:random(--a,1px,2px)}",
    ")a{top:0}b{top:0}",                                                                             "a(b{top:0}c{top:0}",
    "a[b{top:0}]c{top:0}d{top:0}",                                                                   "a{b:c)d;top:0}",
    // What CSS Syntax takes for no rule leaves the sheet where it was: an @import may come.
    "\\2d-x:hover{top:0}@import 'a';a{top:0}",                                                       "\\--x:hover{top:0}@import 'a';",
    "--x:hover{top:0}@import 'a';",                                                                  "a:nope{top:0}@import 'a';",
    "@namespace s url(b);\\2d-x:y{top:0}@namespace t url(c);t|a{top:0}s|a{top:0}",                   "a{top:0}@",
    "a{top:0}@media",                                                                                "@media print;a{top:0}",
    "a{top:0;}}@media print{b{top:0}}}c{top:0}",
};

test "a sheet's rules are the ones that its tokens make, whatever it holds" {
    for (texts) |text| for ([_]Options{ .{}, .{ .quirks = true }, .{ .late = true } }) |options| try bothWays(testing.allocator, text, options);
}

test "the user agent's sheets are made as their tokens make them" {
    const ua = dom.style.ua_sheet;
    for ([_][]const u8{ ua.html_css, ua.svg_css, ua.hints_css, ua.fullscreen_css }) |text| try bothWays(testing.allocator, text, .{ .user_agent = true });
    try bothWays(testing.allocator, ua.quirks_css, .{});
}

test "whatever is put together of a sheet's parts, its rules are the ones that its tokens make" {
    const parts = [_][]const u8{
        ".a",        ".b",        "a",            "b:hover",         "#i",                 "*",             "&",        ">",        ",",             " ",
        " ",         "\n",        "{",            "{",               "{",                  "{",             "}",        "}",        "}",             "}",
        ";",         ";",         ";",            ":",               ":",                  "color:",        "red",      "top:",     "1px",           "margin:0 auto",
        "color:red", "top:0;",    "left:0",       "(",               ")",                  "[",             "]",        "\"x\"",    "'",             "\"",
        "\\",        "/*",        "*/",           "/* c */",         "!important",         "!",             "--x:",     "--y",      "@media print{", "@media all",
        "@layer l{", "@layer l;", "@import 'i';", "@nope",           "@supports (top:0){", "url(",          "url(a)",   "url('a')", "rgb(1,2,3)",    "var(--x)",
        "[c=d]",     ".a\\:b",    ".\\32x\\/y",   "\\&",             "#\\31 z",            ":not(.e)",      "::before", "<!--",     "-->",           "@",
        "1a",        "-",         "\u{e9}",       "calc(1px + 2%)",  "font:1em a,'b'",     "@keyframes k{", "to{",      "zoom:1",   "{}",            "/",
        "%",         "=",         "|",            "background:none",
    };
    var random = std.Random.DefaultPrng.init(0x621);
    const r = random.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var made: usize = 0;
    for (0..6_000) |_| {
        text.clearRetainingCapacity();
        for (0..r.uintLessThan(usize, 28)) |_| try text.appendSlice(testing.allocator, parts[r.uintLessThan(usize, parts.len)]);
        try bothWays(testing.allocator, text.items, .{});
        try bothWays(testing.allocator, text.items, .{ .late = true });
        if (std.mem.indexOfScalar(u8, text.items, '{') != null) made += 1;
    }
    try testing.expect(made > 3_000);
}

/// `depth` rules in one another, each by the next of `openings`, and what they are around.
fn nested(allocator: std.mem.Allocator, openings: []const []const u8, depth: usize, inner: []const u8) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(allocator);
    for (0..depth) |i| try text.appendSlice(allocator, openings[i % openings.len]);
    try text.appendSlice(allocator, inner);
    for (0..depth) |_| try text.append(allocator, '}');
    try text.appendSlice(allocator, "z{top:0}");
    return text.toOwnedSlice(allocator);
}

test "a rule past the most blocks that are open at once goes as its tokens say" {
    for ([_][]const []const u8{ &.{"&{"}, &.{ "a{", "&:hover{" }, &.{"@media all{"}, &.{ "@media all{", "@layer x{" }, &.{ "a{", "@media all{" }, &.{ "@supports (top:0){", "a{", "&{" } }) |openings| {
        for ([_]usize{ 73, 74, 75, 76, 77, 80 }) |depth| for ([_][]const u8{ "top:0", "top:0;b{left:0}right:0", "b:not(:is(c)){left:0}" }) |inner| {
            const text = try nested(testing.allocator, openings, depth, inner);
            defer testing.allocator.free(text);
            try bothWays(testing.allocator, text, .{});
            try bothWays(testing.allocator, text, .{ .late = true });
        };
    }
}

fn swept(allocator: std.mem.Allocator, text: []const u8) !void {
    var made: std.ArrayList(*Rule) = .empty;
    defer free(allocator, &made);
    try rules.parseSheet(.{ .parse = .{ .allocator = allocator } }, text, &made, null);
}

fn askAll(list: []const *Rule) !void {
    for (list) |rule| {
        if (try rule.block()) |block| try testing.expect(!block.kind.unread);
        if (rule.children()) |children| try askAll(children.items);
    }
}

/// `swept` of a text whose declarations are read late, and then read.
fn sweptLate(allocator: std.mem.Allocator, text: []const u8, given: bool) !void {
    var made: std.ArrayList(*Rule) = .empty;
    defer free(allocator, &made);
    const own = if (given) try allocator.dupe(u8, text) else text;
    var is_mine = given;
    defer if (is_mine) allocator.free(own);
    const asks = try rules.readSheet(.{ .parse = .{ .allocator = allocator } }, own, if (given) .given else .borrowed, &made, null);
    if (given) is_mine = !asks.has_text;
    try askAll(made.items);
}

test "a selector of more brackets than blocks may be open is no rule, and an @import may come behind it" {
    for ([_]usize{ 60, 74, 75, 76, 80 }) |depth| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (0..depth) |_| try text.appendSlice(testing.allocator, ":is(");
        try text.appendSlice(testing.allocator, "a");
        try text.appendNTimes(testing.allocator, ')', depth);
        try text.appendSlice(testing.allocator, "{top:0}@import 'a';b{left:0}");
        try bothWays(testing.allocator, text.items, .{});
    }
}

test "a sheet whose reading runs out of memory anywhere keeps none of it" {
    for ([_][]const u8{
        ".a,b:hover{color:red;margin:0}[c=d]{transform:translate(1px,2px);content:\"x\"}",
        "@media print{.a{color:var(--x)}@layer l{b{top:0}}color:red}@import 'x';",
        "a{color:red;&:hover{top:0}left:0;@media all{right:0;b{top:0}}c{width:1px\\9;top:0}}",
        "@namespace s url(t);s|a:not(.b){speak:none;--x:1;--y:{}}.c::nope{top:0}.d:nope{top:0}",
    }) |text| {
        try sweep("bind621_sheet_text_test", swept, .{text});
        const longer = try long(testing.allocator, text);
        defer testing.allocator.free(longer);
        try sweep("bind621_sheet_text_test", sweptLate, .{ longer, false });
        try sweep("bind621_sheet_text_test", sweptLate, .{ longer, true });
    }
}

test "the declarations stay in the text where that alone tells their end, and what they load, and only in a long sheet" {
    for ([_]struct { bool, []const u8 }{
        .{ true, "a{color:red}" },
        .{ true, "a{color:rgb(1,2,3);width:calc((1px + 2px)*3);grid-template-columns:[x] 1fr}" },
        .{ true, "a{content:'}';font-family:\"a;{\"}" },
        .{ true, "a{/* } */top:0;/* { */}" },
        .{ true, "a{color:var(--x);--y:1 / 2;top:0!important;colour:red;:x}" },
        .{ true, "a:not(.b)>c{top:0}" },
        // Nothing to read.
        .{ false, "a{}" },
        // A rule in it, or a part of one.
        .{ false, "a{top:0;b{left:0}}" },
        .{ false, "a{--x:{y}}" },
        .{ false, "a{@media all{top:0}}" },
        .{ false, "a{@nope;top:0}" },
        // What loads something.
        .{ false, "a{background:url(b.png)}" },
        .{ false, "a{background:URL( 'b.png' )}" },
        .{ false, "a{background:image-set('b.png' 1x)}" },
        .{ false, "a{background:-webkit-image-set('b.png' 1x)}" },
        .{ false, "a{--x:src('b.png')}" },
        .{ false, "a{content:counter(x) 'y'}" },
        // Only the tokens tell its end.
        .{ false, "a{width:1px\\9}" },
        .{ false, "a{top:0" },
        .{ false, "a{color:rgb(1,2,3}" },
        .{ false, "a{x:[(])}" },
        .{ false, "a{x:)}" },
        .{ false, "a{content:'b}" },
        .{ false, "a{/* top:0}" },
    }) |row| for (0..34) |before| {
        const late, const text = row;
        errdefer std.debug.print("{s}, {d} behind the start\n", .{ text, before });
        const space: [34]u8 = @splat(' ');
        const brace = std.mem.indexOfScalar(u8, text, '{').? + 1;
        const moved = try std.mem.concat(testing.allocator, u8, &.{ text[0..brace], if (text[brace] == '}') "" else space[0..before], text[brace..] });
        defer testing.allocator.free(moved);
        const longer = try long(testing.allocator, moved);
        defer testing.allocator.free(longer);
        for ([_][]const u8{ longer, moved }) |sheet| {
            var made: std.ArrayList(*Rule) = .empty;
            defer free(testing.allocator, &made);
            _ = try rules.readSheet(.{ .parse = .{ .allocator = testing.allocator } }, sheet, .borrowed, &made, null);
            // (One that has no end takes the white space behind it for its own.)
            if (made.items.len == 0) continue;
            try testing.expectEqual(late and sheet.len >= 4096, made.items[0].blockPlace().?.kind.unread);
        }
    };
}

test "what may animate says so before it is read" {
    for ([_]struct { bool, []const u8 }{
        .{ true, "transition:all 1s" },
        .{ true, "color:red;-WEBKIT-Animation: spin 1s" },
        .{ true, "animation-name:var(--x)" },
        .{ true, "all:unset" },
        .{ true, "color:red;ALL : initial" },
        .{ false, "color:red;position:relative" },
        .{ false, "transform:none;font-size:small;content:'x'" },
        .{ false, "--all-of-it:1;x-all:2;overflow:scroll" },
        .{ true, "all/* of them */:unset" },
        .{ false, "user-select:all" },
        .{ false, "@media all and (color){.all:hover,#all:hover{top:0}}.md\\:all:hover{top:0}" },
        .{ false, "" },
    }) |row| for (0..34) |before| {
        errdefer std.debug.print("{s}, {d} behind the start\n", .{ row[1], before });
        const space: [34]u8 = @splat(' ');
        const text = try std.mem.concat(testing.allocator, u8, &.{ space[0..before], row[1] });
        defer testing.allocator.free(text);
        try testing.expectEqual(row[0], css.block_text.says(text, .{ .animates = true }).animates);
        // Asked with other questions it says the same.
        try testing.expectEqual(row[0], css.block_text.says(text, .all).animates);
    };
}

test "a sheet's text says of the resources in it what its tokens do" {
    const loading = dom.style.engine.resource_loading;
    // Whether it names one, or only a function that may be given one, and whether the bytes say so by themselves.
    for ([_]struct { enum { no, given, names }, bool, []const u8 }{
        .{ .no, true, "a{color:red}b{color:rgb(1,2,3);width:calc(1px + (2px * 3))}" },
        .{ .names, true, "a{background:url(b.png)}" },
        .{ .names, true, "a{background:URL('b.png')}" },
        .{ .names, true, "a{background:-webkit-image-set('b.png' 1x)}" },
        .{ .names, true, "a{--x:src('b.png')}" },
        .{ .given, true, "a{color:Var(--x)}" },
        .{ .given, true, "a{width:--mine(1px)}" },
        .{ .names, true, "@font-face{font-family:x}" },
        .{ .names, true, "@FONT-FACE {}" },
        .{ .names, true, "a{}@font-face" },
        .{ .no, true, "@font-face-of-another{}@font-feature-values x{}@media (x){a{top:0}}" },
        // None of these is a function of that name.
        .{ .no, true, "a{b:myurl(1) 1var(2) #var(3) --(4) -url(5) 2.5src(6)}@var(7);" },
        .{ .no, true, "a{content:'url(b.png)'}/* url(b.png) @font-face */b{content:\"var(--x) \\\" url(1)\"}" },
        .{ .no, true, ".md\\:w-1\\/2{top:0}.\\@font-face{left:0}.a\\(b{width:calc(1px)}" },
        // The tokens' to say.
        .{ .names, true, "a{background:url( b.png )}" },
        .{ .names, false, "a{background:u\\72l(b.png)}" },
        .{ .no, false, "a{background:url(b c)}" },
        .{ .no, false, "a{background:url(b 'c')}" },
        .{ .given, false, "a{color:\\76 ar(--x)}" },
        .{ .names, false, "@f\\6fnt-face{}" },
        .{ .names, false, "@font-f\\61 ce{}" },
        .{ .no, false, "@font-face\\73{}" },
        .{ .no, false, "a{b:\u{e9}url(c)}" },
        .{ .no, false, "a{b:\x00url(c)}" },
        .{ .no, false, "<!--a(b)" },
        .{ .names, false, "<!--url(b)" },
        .{ .no, false, "a{content:'b" },
        .{ .given, false, "a{content:'b\n;color:var(--x)" },
        .{ .no, false, "/* url(b.png)" },
    }) |row| for (0..34) |before| {
        const says, const certain, const text = row;
        errdefer std.debug.print("{s}, {d} behind the start\n", .{ text, before });
        const space: [34]u8 = @splat(' ');
        const moved = try std.mem.concat(testing.allocator, u8, &.{ space[0..before], text });
        defer testing.allocator.free(moved);
        try testing.expectEqual(says != .no, loading.mayHaveResources(moved));
        try testing.expectEqual(says != .no, loading.sheetTextMayHaveResources(moved));
        try testing.expectEqual(says == .names, loading.namesResource(moved));
        try testing.expectEqual(says == .names, loading.sheetTextNamesResource(moved));
        try testing.expectEqual(@as(?bool, if (certain) says != .no else null), css.block_text.namesResource(moved, true));
        try testing.expectEqual(@as(?bool, if (certain) says == .names else null), css.block_text.namesResource(moved, false));
    };
}

test "a rule whose selector has an escape gives its names back with its text, when the selector is set as well" {
    var made: std.ArrayList(*Rule) = .empty;
    defer free(testing.allocator, &made);
    try rules.parseSheet(.{ .parse = .{ .allocator = testing.allocator } }, ".md\\:a .\\32 xl{top:0}.b\\/c{left:0}.d{top:0}", &made, null);
    try testing.expect(made.items[0].behind.has_names and made.items[1].behind.has_names and !made.items[2].behind.has_names);
    try testing.expectEqualStrings("md:a", made.items[0].data.style.selectors.selectors[0].combinators[0].compound.simple_selectors[0].Class.class_name);
    try testing.expectEqualStrings("2xl", made.items[0].data.style.selectors.selectors[0].compound.simple_selectors[0].Class.class_name);
    for ([_][]const u8{ ".e\\:f", ".g" }) |text| {
        const parsed = try rules.parseCssomSelector(testing.allocator, try testing.allocator.dupe(u8, text), null);
        try rules.replaceStyleSelector(made.items[1], parsed);
        try testing.expect(!made.items[1].behind.has_names);
    }
    try testing.expectEqualStrings(".g", made.items[1].prelude);
}

test "a sheet gives its text to its rules, and the last that is read gives it back" {
    const SheetRecord = dom.style.SheetRecord;
    const longer = try long(testing.allocator, ".a{color:red}.b{top:0}@media all{.c{left:0}}.d{background:url(e.png)}");
    defer testing.allocator.free(longer);
    const sheet = try SheetRecord.create(testing.allocator, longer, .{});
    const text = sheet.text.?.ptr;
    const list = try sheet.rulesWith(.{ .allocator = testing.allocator });
    try testing.expect(sheet.text == null);
    const first, const second, const third = .{ list.items[0], list.items[1], list.items[2].children().?.items[0] };
    try testing.expect(first.unread().?.source.text.ptr == text and first.unread().?.source.refs == 3);
    try testing.expect(list.items[3].unread() == null);
    // What it loads and animates is known with nothing read.
    try testing.expect(sheet.mayLoad() and !sheet.says(.{ .animates = true }).animates);
    _ = try first.block();
    _ = try first.block();
    try testing.expect(first.unread() == null and second.unread().?.source.refs == 2);
    // One that is held stays when the sheet goes, and the text with it.
    third.ref();
    defer third.unref();
    sheet.unref();
    try testing.expect(third.unread().?.source.refs == 1);
    try testing.expectEqual(@as(usize, 1), (try third.block()).?.length());
}
