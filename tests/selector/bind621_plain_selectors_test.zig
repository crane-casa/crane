//! Lane bind621 (GitHub #1011): the selector of a rule that a script inserts, read where it stands (src/selector/plain.zig).
//!
//! - what it takes is what the parser reads, text and all, and what it takes and then refuses is no selector to the parser either;
//! - it takes the selectors that style libraries write, a utility library's with their escapes, and leaves the others to the parser;
//! - the list stands whole in the room it is given, of which nothing is left over, and asks for no other memory.
const std = @import("std");
const testing = std.testing;
const selector = @import("selector");
const plain = selector.plain;

const Read = struct {
    room: plain.Room,
    list: selector.SelectorList,

    /// Null for a text that is not plain, or no selector.
    fn of(source: []const u8, nested: bool) !?Read {
        const counts = plain.Counts.of(source, nested) orelse return null;
        const room: plain.Room = .{
            .text = try testing.allocator.alloc(u8, counts.text),
            .names = try testing.allocator.alloc(u8, counts.names),
            .complexes = try testing.allocator.alloc(selector.ComplexSelector, counts.all.complexes),
            .pairs = try testing.allocator.alloc(selector.parser.CombinatorPair, counts.all.pairs),
            .simples = try testing.allocator.alloc(selector.SimpleSelector, counts.all.simples),
            .lists = try testing.allocator.alloc(selector.SelectorList, counts.lists),
            .attributes = try testing.allocator.alloc(selector.AttributeSelector, counts.attributes),
            .elements = try testing.allocator.alloc(selector.parser.PseudoElementSelector, counts.elements),
        };
        errdefer release(room);
        const list = plain.write(source[0..counts.end], nested, &counts, room) orelse return error.NoSelector;
        return .{ .room = room, .list = list };
    }

    fn deinit(self: *Read) void {
        // Its owner's block goes: the list has nothing to give back.
        self.list.deinit();
        release(self.room);
    }

    fn release(room: plain.Room) void {
        testing.allocator.free(room.text);
        testing.allocator.free(room.names);
        testing.allocator.free(room.complexes);
        testing.allocator.free(room.pairs);
        testing.allocator.free(room.simples);
        testing.allocator.free(room.lists);
        testing.allocator.free(room.attributes);
        testing.allocator.free(room.elements);
    }
};

test "a plain selector's text is CSSOM's, and what is not plain is the parser's" {
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ ".a", ".a", "& .a" },
        .{ " a:hover ", "a:hover", "& a:hover" },
        .{ "a>b+c~d  e", "a > b + c ~ d e", "& a > b + c ~ d e" },
        .{ "\ta , b\n,c ", "a, b, c", "& a, & b, & c" },
        .{ "*", "*", "& *" },
        .{ "*.a > *", ".a > *", "& .a > *" },
        .{ "h1#-x.a_b.C:first-child", "h1#-x.a_b.C:first-child", "& h1#-x.a_b.C:first-child" },
        .{ ":root{", ":root", "& :root" },
        .{ ".css-1x2y3z:focus-visible .Button-root { top: 0 }", ".css-1x2y3z:focus-visible .Button-root", "& .css-1x2y3z:focus-visible .Button-root" },
        // A name with escapes: CSSOM writes the ones it needs, in its own way.
        .{ ".md\\:w-1\\/2:hover>.b", ".md\\:w-1\\/2:hover > .b", "& .md\\:w-1\\/2:hover > .b" },
        .{ ".\\32xl\\:p-0\\.5", ".\\32 xl\\:p-0\\.5", "& .\\32 xl\\:p-0\\.5" },
        .{ ".\\32 xl\\:a .b", ".\\32 xl\\:a .b", "& .\\32 xl\\:a .b" },
        .{ ".\\[\\&_p\\]\\:mt-4,#\\#a", ".\\[\\&_p\\]\\:mt-4, #\\#a", "& .\\[\\&_p\\]\\:mt-4, & #\\#a" },
        .{ ".a\\,b,.\\61 b\\-c", ".a\\,b, .ab-c", "& .a\\,b, & .ab-c" },
        .{ ".x\\000031.y", ".x1.y", "& .x1.y" },
        .{ "*.sm\\:a *.b,*:hover .\\32", ".sm\\:a .b, :hover .\\32 ", "& .sm\\:a .b, & :hover .\\32 " },
        // A list in a selector, and one in that.
        .{ "li:not( .a , b>.c ):hover .d", "li:not(.a, b > .c):hover .d", "& li:not(.a, b > .c):hover .d" },
        .{ ":is(a,.b:where(*.c,#d>e)):not(:hover),f", ":is(a, .b:where(.c, #d > e)):not(:hover), f", "& :is(a, .b:where(.c, #d > e)):not(:hover), & f" },
        .{ ":not(.\\32 a)::after", ":not(.\\32 a)::after", "& :not(.\\32 a)::after" },
        .{ ":is(.a,.b) :not([c],[d='e'])>:where(*)", ":is(.a, .b) :not([c], [d=\"e\"]) > :where(*)", "& :is(.a, .b) :not([c], [d=\"e\"]) > :where(*)" },
        // One compound selector in a component's.
        .{ ":host( .a.b ) .c,:host", ":host(.a.b) .c, :host", "& :host(.a.b) .c, & :host" },
        .{ ":host([a]:hover):not(:host( * )) > d", ":host([a]:hover):not(:host(*)) > d", "& :host([a]:hover):not(:host(*)) > d" },
        .{ ".a::slotted(*.b),slot[c]::slotted( * )", ".a::slotted(.b), slot[c]::slotted(*)", "& .a::slotted(.b), & slot[c]::slotted(*)" },
        .{ ":is(.a,:host(b)) ::slotted(.\\32 c)", ":is(.a, :host(b)) ::slotted(.\\32 c)", "& :is(.a, :host(b)) ::slotted(.\\32 c)" },
        // CSSOM writes a pseudo-element with two colons, and an attribute's value as a string.
        .{ "a::before, .b:after", "a::before, .b::after", "& a::before, & .b::after" },
        .{ "*::first-line,*:first-letter", "::first-line, ::first-letter", "& ::first-line, & ::first-letter" },
        .{ ".c::-webkit-scrollbar ", ".c::-webkit-scrollbar", "& .c::-webkit-scrollbar" },
        .{ "[a], a[b]", "[a], a[b]", "& [a], & a[b]" },
        .{ "*[type=button] .c", "[type=\"button\"] .c", "& [type=\"button\"] .c" },
        .{ "a[ href ^= 'x, {y}&' i ]::after{", "a[href^=\"x, {y}&\" i]::after", "& a[href^=\"x, {y}&\" i]::after" },
        .{ "[data-a~=\"b c\"S][lang|=en][a$=\"\"][b*='\u{e9}']:hover", "[data-a~=\"b c\" s][lang|=\"en\"][a$=\"\"][b*=\"\u{e9}\"]:hover", "& [data-a~=\"b c\" s][lang|=\"en\"][a$=\"\"][b*=\"\u{e9}\"]:hover" },
    }) |row| for ([_]bool{ false, true }) |nested| {
        errdefer std.debug.print("{s}, nested {}\n", .{ row[0], nested });
        var read = try Read.of(row[0], nested) orelse return error.NotPlain;
        defer read.deinit();
        try testing.expectEqualStrings(if (nested) row[2] else row[1], read.room.text);
        plain.check(testing.allocator, row[0][0 .. row[0].len - @intFromBool(row[0][row[0].len - 1] == '{') - if (std.mem.endsWith(u8, row[0], "{ top: 0 }")) @as(usize, 10) else 0], nested, &read.list, read.room.text);
    };
    for ([_][2][]const u8{ .{ "[a='&']", "& [a=\"&\"]" }, .{ "[a=','] &", "[a=\",\"] &" }, .{ "&::before,&[a]", "&::before, &[a]" }, .{ "> .a, + b", "& > .a, & + b" }, .{ "&:hover", "&:hover" }, .{ ".a &,b", ".a &, & b" }, .{ "> &", "& > &" }, .{ "&&.a", "&&.a" }, .{ "a&, *&", "a&, &" } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var nested = try Read.of(row[0], true) orelse return error.NotPlain;
        defer nested.deinit();
        try testing.expectEqualStrings(row[1], nested.room.text);
        plain.check(testing.allocator, row[0], true, &nested.list, nested.room.text);
    }

    for ([_][]const u8{ "", " ", "{", ".", "a.", ".a,", ",.a", ".a,,b", "> a", "a >", "a > > b", "A", "a:First-Child", ":BEFORE", "::Before", "aB", "a|b", "*|*", ":is(a", "a:not(.b", ":not()", ":is( )", ":not(a b", ":not(,a)", ":not(a,)", ":not(> a)", ":not(&)", ":not(a{)", ":not(a::before)", ":where(:after)", ":not(.a))", ":NOT(a)", "::not(a)", ".not(a)", ":not (a)", ":not(a)b", ":nth-child(2)", ":has(a)", ":lang(en)", ":is(:not(:where(a)))", ":host()", ":host(a b)", ":host(a,b)", ":host(a>b)", ":host(::before)", ":host(:not(a))", ":host(a", "::host(a)", ":HOST(a)", ":host-context(a)", ":slotted(a)", "::slotted()", "::slotted(a b)", "::slotted(a,b)", "::slotted(::before)", "::slotted(:is(a))", "::slotted(a)::before", "::slotted(a):hover", "::slotted(a) b", ":not(::slotted(a))", ":is(:not(:host(a)))", "::part(a)", "::before a", "::before:hover", "::before::after", "a:after b", ":::before", ": :before", "[a", "[]", "[1]", "[A]", "[a|b]", "[*|a]", "[|a]", "[a=]", "[a=1]", "[a=b c]", "[a='b]", "[a='\\62']", "[a='b\n']", "[a='\"']", "[a=b x]", "[a=b i i]", "[a=b i=]", "[a~b]", "[a~ =b]", "[a]b", "[a]*", "a b)", ".1", "#1", ".-1", ".--a", "--x:hover", "-", "a*", "**", ".a*", "&", ".a &", ".\\e9", ".a\\\n", ".a\\", ".\\-", ".\\-1", ".-\\31", ".a\\:\u{e9}", ".\\0", "\\61", ":ho\\ver", "::be\\fore", "[a\\:b]", ".\u{e9}", "a/**/b", "a;b", "a}", "a\"b\"", "50%", "a -1" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(plain.Counts.of(text, false) == null);
    }
    // One in the middle of a compound that has more, and several beside each other: each compound's parts stand in a row.
    for ([_][]const u8{ "a.b:not(.c.d,e.f).g:is(h,i):where(j:not(k),l).m > n:not(o) p", ":not(:not(a,b),:not(c)):not(:not(d))" }) |text| {
        var read = try Read.of(text, false) orelse return error.NotPlain;
        defer read.deinit();
        plain.check(testing.allocator, text, false, &read.list, read.room.text);
        for (read.room.simples) |*simple| if (simple.* == .Universal) return error.NotWritten;
    }
    // Names that are no pseudo-class and no pseudo-element: they show when it is written.
    for ([_][]const u8{ ":nope", "a::nope", "a::hover", ":-internal-list-box", ":-webkit-nope", "::-webkit-" }) |text| try testing.expectError(error.NoSelector, Read.of(text, false));
}

test "whatever the text, a plain selector is what the parser reads" {
    const pieces = [_][]const u8{ "a", "div", ".a", ".b", "#a", "#b", ":hover", ":active", ":root", ":scope", ":nope", ":first-child", "::before", ":after", "::-webkit-x", "::cue", "[", "]", "[a]", "[b=c]", "[type='d e' i]", "[lang|=\"f\"]", "=", "'", ":", ".", "#", "*", "*", "&", "&", ">", "+", "~", ",", ",", " ", " ", " ", "\n", "\t ", "-a", "-", "--", "1", "x-y", "_", "A", ".", "\\", "\\:", "\\&", "\\/2", "\\31 ", "\\32", "\\-", "\\e9 ", ".sm\\:b", ":not(", ":is(", ":where(", ":not(", ":host(", "::slotted(", ")", ")", ")", ")" };
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var taken: usize = 0;
    var refused: usize = 0;
    for (0..30_000) |_| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (0..random.uintLessThan(usize, 9)) |_| try text.appendSlice(testing.allocator, pieces[random.uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("`{s}`\n", .{text.items});
        for ([_]bool{ false, true }) |nested| {
            var read = Read.of(text.items, nested) catch |err| switch (err) {
                error.NoSelector => {
                    refused += 1;
                    // (`::-webkit-X`, which the parser writes in lower case, is the parser's.)
                    if (std.mem.indexOf(u8, text.items, "::-webkit-") != null) continue;
                    // (These leave out what is no selector.)
                    if (std.mem.indexOf(u8, text.items, ":is(") != null or std.mem.indexOf(u8, text.items, ":where(") != null) continue;
                    const copy = try testing.allocator.dupe(u8, text.items);
                    try testing.expectError(error.InvalidSelector, selector.parseCssomOwned(testing.allocator, copy, .{ .nesting = if (nested) .style else null }));
                    continue;
                },
                else => return err,
            } orelse continue;
            defer read.deinit();
            taken += 1;
            plain.check(testing.allocator, text.items, nested, &read.list, read.room.text);
        }
    }
    try testing.expect(taken > 2_000 and refused > 100);
}

/// A list of selectors at random, with lists in them down to `deep` levels: valid ones, but for a word that is no pseudo-class now and then. One of
/// a rule's may end with a pseudo-element.
fn anyList(random: std.Random, text: *std.ArrayList(u8), deep: usize, of: enum { rule, argument }) !void {
    const a = testing.allocator;
    const space = [_][]const u8{ "", "", " ", "\n " };
    for (0..1 + random.uintLessThan(usize, 3)) |i| {
        if (i != 0) try text.append(a, ',');
        try text.appendSlice(a, space[random.uintLessThan(usize, space.len)]);
        for (0..1 + random.uintLessThan(usize, 3)) |j| {
            if (j != 0) try text.appendSlice(a, ([_][]const u8{ " ", ">", " + ", "~ ", "  " })[random.uintLessThan(usize, 5)]);
            const parts = [_][]const u8{ ".a", ".b", "#c", ":hover", ":active", ":root", "[d]", "[e='f,g) h']", ".i\\:j" };
            const first = ([_][]const u8{ "", "", "k", "*" })[random.uintLessThan(usize, 4)];
            try text.appendSlice(a, first);
            for (0..@max(@intFromBool(first.len == 0), random.uintLessThan(usize, 4))) |_| {
                if (deep != 0 and random.uintLessThan(usize, 3) == 0) {
                    try text.appendSlice(a, ([_][]const u8{ ":not(", ":is(", ":where(" })[random.uintLessThan(usize, 3)]);
                    try anyList(random, text, deep - 1, .argument);
                    try text.append(a, ')');
                } else if (deep != 0 and random.uintLessThan(usize, 12) == 0) {
                    try anyHost(random, text, ":host(");
                } else try text.appendSlice(a, if (random.uintLessThan(usize, 200) == 0) ":nope" else parts[random.uintLessThan(usize, parts.len)]);
            }
        }
        if (of == .rule and random.uintLessThan(usize, 6) == 0) try anyHost(random, text, "::slotted(");
        try text.appendSlice(a, space[random.uintLessThan(usize, space.len)]);
    }
}

/// `function` and one compound selector at random in it.
fn anyHost(random: std.Random, text: *std.ArrayList(u8), function: []const u8) !void {
    const a = testing.allocator;
    try text.appendSlice(a, function);
    try text.appendSlice(a, ([_][]const u8{ "", " " })[random.uintLessThan(usize, 2)]);
    try text.appendSlice(a, ([_][]const u8{ "*", "k", ".a", ":hover", "[d]" })[random.uintLessThan(usize, 5)]);
    for (0..random.uintLessThan(usize, 3)) |_| try text.appendSlice(a, ([_][]const u8{ ".b", "#c", ":root", "[e='f,g) h']", ".i\\:j" })[random.uintLessThan(usize, 5)]);
    try text.appendSlice(a, ([_][]const u8{ ")", " )" })[random.uintLessThan(usize, 2)]);
}

test "lists in lists are what the parser reads, each compound's parts in a row" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var taken: usize = 0;
    var deepest: usize = 0;
    for (0..6_000) |i| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try anyList(random, &text, 1 + i % 3, .rule);
        errdefer std.debug.print("`{s}`\n", .{text.items});
        for ([_]bool{ false, true }) |nested| {
            var read = Read.of(text.items, nested) catch |err| switch (err) {
                error.NoSelector => continue,
                else => return err,
            } orelse continue;
            defer read.deinit();
            taken += 1;
            deepest = @max(deepest, read.room.lists.len);
            plain.check(testing.allocator, text.items, nested, &read.list, read.room.text);
        }
    }
    try testing.expect(taken > 4_000 and deepest > 8);
}

const SharedList = selector.nesting.SharedList;

/// A sealed list of the selectors of `text`.
fn sealed(text: []const u8, parent: ?*SharedList) !*SharedList {
    var list = try selector.parseWithOptions(testing.allocator, text, .{});
    defer list.deinit();
    return SharedList.create(testing.allocator, &list, parent);
}

test "a parent's selectors in one block are those that the parts would be, and so are its rules'" {
    const parent = try sealed("p.q > #r:hover, *", null);
    defer parent.unref();
    try testing.expect(parent.behind != 0);
    const pieces = [_][]const u8{ "&", "&", "a", ".b", "#c", ":hover", "*", " ", " ", " > ", " + ", "~", "," };
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var compared: usize = 0;
    for (0..5_000) |_| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (0..1 + random.uintLessThan(usize, 8)) |_| try text.appendSlice(testing.allocator, pieces[random.uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("`{s}`\n", .{text.items});
        var read = Read.of(text.items, true) catch continue orelse continue;
        defer read.deinit();
        const node = try SharedList.create(testing.allocator, &read.list, parent);
        defer node.unref();
        try testing.expect(node.behind != 0 and node.isUnchanged());
        var parts = try selector.nesting.resolve(testing.allocator, &read.list, parent.actualList());
        defer parts.deinit();
        try testing.expect(plain.same(node.actualList(), &parts));
        // It has names of its own, for as long as it is.
        const text_of_rule = @intFromPtr(read.room.text.ptr);
        for (node.actualList().selectors) |*complex| for (complex.compound.simple_selectors) |simple| if (simple == .Class) {
            const at = @intFromPtr(simple.Class.class_name.ptr);
            try testing.expect(at < text_of_rule or at >= text_of_rule + read.room.text.len);
        };
        compared += 1;
    }
    try testing.expect(compared > 500);
    // Each of them held its parent, and let go.
    try testing.expectEqual(@as(u32, 1), parent.refs);
    // One with a list in it, or with a word that is no name's, is made of parts.
    for ([_][]const u8{ ":is(.a)", "[a]", "a::before", ":nth-child(2)", "\\61" }) |text| {
        const node = try sealed(text, null);
        defer node.unref();
        try testing.expect((node.behind == 0) == !std.mem.eql(u8, text, "\\61"));
    }
}

/// Whether the process ends when the last hold on `node` goes, in a build that looks at it then alone: asked in a child of this one.
fn endsAtTheLast(node: *SharedList) !bool {
    const pid = std.c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        // (What the failed check says is of no use here.)
        const nowhere = std.c.open("/dev/null", .{ .ACCMODE = .WRONLY });
        _ = std.c.dup2(nowhere, 2);
        node.letGo(.at_end);
        std.c._exit(0);
    }
    var status: c_int = 0;
    if (std.c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    const s: u32 = @bitCast(status);
    return !(std.c.W.IFEXITED(s) and std.c.W.EXITSTATUS(s) == 0);
}

test "a write into a sealed selector is found when its last holder lets it go, as the shipped build looks" {
    // The two forms: in one block, and in parts.
    for ([_][]const u8{ ".a.b > c", ".a:is(.b)" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        const node = try sealed(text, null);
        defer node.unref();
        try testing.expect(!try endsAtTheLast(node));
        const simple = &node.actualList().selectors[0].compound.simple_selectors[0];
        const saved = simple.*;
        simple.* = .{ .Universal = .{} };
        const found = endsAtTheLast(node);
        simple.* = saved;
        try testing.expect(try found);
        try testing.expect(node.isUnchanged());
    }
}
