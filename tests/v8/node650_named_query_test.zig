//! Lane node650 (GitHub #945): whether an object has a named property is asked of the object itself (engines/v8 named_members.zig
//! `answerQuery`), as the property's value is: `"x" in el.dataset`, and each name of an Object.keys. The generic steps made a list
//! of every name the object has for each question.
//!
//! The answers are those of WebIDL's named property visibility algorithm (3.9.7): for a dataset, whose names hide the prototype's
//! ([LegacyOverrideBuiltIns]) and which has no property of script's but a Symbol's; for a form, whose names an own property
//! hides; and an attribute map, whose names its prototype's members hide, is not asked so.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

/// The adapter's counters count in Debug alone.
const counts = builtin.mode == .debug;

fn directCalls(page: *Page) !i64 {
    return counterOf(page, "direct_member_calls");
}

fn counterOf(page: *Page, comptime name: []const u8) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    return if (read.value < 0) error.NoSuchCounter else read.value;
}

const objects =
    \\globalThis.el = document.createElement('div');
    \\el.setAttribute('data-id', '7'); el.setAttribute('data-to-string', 's'); el.setAttribute('data-', 'empty'); el.setAttribute('title', 't'); el.setAttribute('item', 'i');
    \\globalThis.data = el.dataset; globalThis.attrs = el.attributes;
    \\globalThis.form = document.createElement('form');
    \\globalThis.control = (name) => { const input = document.createElement('input'); input.name = name; form.append(input); };
    \\control('one'); control('submit');
    \\// Of each name: whether it is in the object, is a property of its own, and is an enumerable one.
    \\globalThis.says = (o, ...names) => names.map((n) => [n in o, Object.hasOwn(o, n), Object.prototype.propertyIsEnumerable.call(o, n)].map(Number).join('')).join();
    \\'ok'
;

test "an object says itself which names it has, and what hides them does" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    // Twice: a name's text is found where the first question left it.
    for (0..2) |_| {
        // A supported name is an enumerable property of its own, one that the prototype has too; the prototype's others are inherited.
        try page_mod.expect(page.realm, "says(data, 'id', 'toString', '', 'valueOf', 'none', 'Id')", "111,111,111,100,000,000");
        try page_mod.expect(page.realm, "Object.keys(data).join('|') + ' ' + JSON.stringify({ ...data })", "id|toString| {\"id\":\"7\",\"toString\":\"s\",\"\":\"empty\"}");
        // [LegacyUnenumerableNamedProperties]; and an attribute with the name of a member is no property of the map.
        try page_mod.expect(page.realm, "says(attrs, 'title', 'item', 'none')", "110,100,000");
        // A form's: the name of a control hides the prototype's member.
        try page_mod.expect(page.realm, "says(form, 'one', 'submit', 'reset', 'none')", "110,110,100,000");
    }
    // A property that script gave the form hides the control that takes its name later.
    try page_mod.ok(page.realm, "form.mine = 5; form.other = 6; control('mine'); data[Symbol.for('s')] = 1; 'ok'");
    try page_mod.expect(page.realm, "says(form, 'mine', 'other') + ' ' + form.mine + ' ' + (Symbol.for('s') in data)", "111,111 5 true");
    // The names change with the element and the form.
    try page_mod.ok(page.realm, "delete data.id; data.late = 1; el.removeAttribute('data-to-string'); form.elements[0].remove(); 'ok'");
    try page_mod.expect(page.realm, "says(data, 'id', 'late', 'toString') + ' ' + says(form, 'one', 'submit')", "000,111,100 000,110");
}

test "a question about a data set's names is the object's own to answer" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    const before = try directCalls(&page);
    try page_mod.ok(page.realm, "let there = 0; for (let i = 0; i < 100; i++) if ('id' in data) there++; there === 100 ? 'ok' : 'no'");
    try testing.expect(try directCalls(&page) >= before + 100);
}

test "the names of an object are answered in one list, with no handle for each" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    try expectFewHandles(&page, &.{ "Object.keys(data)", "Reflect.ownKeys(data)", "Object.getOwnPropertyNames(data)" });
}

/// Each of `lists`, three names or entries of `data`'s, makes less than a handle a time.
fn expectFewHandles(page: *Page, comptime lists: []const []const u8) !void {
    inline for (lists) |names| {
        try page_mod.ok(page.realm, names ++ ".length === 3 ? 'ok' : 'no'");
        const before = try counterOf(page, "globals_created");
        try page_mod.ok(page.realm, "(() => { let there = 0; for (let i = 0; i < 100; i++) there += " ++ names ++ ".length; return there === 300 ? 'ok' : 'no'; })()");
        const made = try counterOf(page, "globals_created") - before;
        errdefer std.debug.print("{s}: {d} handles for a hundred\n", .{ names, made });
        try testing.expect(made < 100);
    }
}

test "what copies the properties of an object with a named setter makes no object for the descriptor of each" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    try expectFewHandles(&page, &.{ "Object.keys({ ...data })", "Object.entries(data)", "Object.values(Object.assign({}, data))", "Object.keys(Object.getOwnPropertyDescriptors(data))" });
}

test "the names of a data set are made in one block each, whatever hyphens they had" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    const names = [_][2][]const u8{ .{ "data-", "" }, .{ "data--", "-" }, .{ "data-a", "a" }, .{ "data-a-b", "aB" }, .{ "data--a", "A" }, .{ "data---a-", "-A-" }, .{ "data-a--b-c", "a-BC" }, .{ "data-1-2", "1-2" }, .{ "data-a.b-c", "a.bC" }, .{ "data-one-more-than-most-names-have-of-letters-and-hyphens", "oneMoreThanMostNamesHaveOfLettersAndHyphens" } };
    inline for (names) |name| {
        try page_mod.ok(page.realm, "(() => { const e = document.createElement('p'); e.setAttribute('" ++ name[0] ++ "', 1); return Object.keys(e.dataset).join('|') === '" ++ name[1] ++ "' && Object.keys(e.dataset).length === 1 && e.dataset['" ++ name[1] ++ "'] === '1' ? 'ok' : Object.keys(e.dataset).join('|'); })()");
    }
    // How often the list asks its allocator: once a name, and for itself.
    const element = try page_mod.platformObject(page.realm, "el");
    var asked: testing.FailingAllocator = .init(testing.allocator, .{});
    const map = @import("interfaces").DOMStringMap.kept;
    const listed = try map.getSupportedPropertyNames(element, asked.allocator());
    defer {
        for (listed) |*name| name.deinit(testing.allocator);
        testing.allocator.free(listed);
    }
    try testing.expectEqual(3, listed.len);
    try testing.expect(asked.allocations <= 3 + 2);
}

test "a named property's descriptor is a data property's, writable where there is a named setter" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    const told = "globalThis.told = (o, n) => { const d = Object.getOwnPropertyDescriptor(o, n); return d ? [typeof d.value, Reflect.ownKeys(d).join('.'), Number(d.writable), Number(d.enumerable), Number(d.configurable)].join() : 'none'; }; 'ok'";
    try page_mod.ok(page.realm, told);
    const keys = "value.writable.enumerable.configurable";
    // With a setter: a data set, whose index-like names are names too.
    try page_mod.ok(page.realm, "el.setAttribute('data-5', 'five'); 'ok'");
    try page_mod.expect(page.realm, "['id', 'toString', '', '5', 'none', 'valueOf'].map((n) => told(data, n)).join(' ')", "string," ++ keys ++ ",1,1,1 string," ++ keys ++ ",1,1,1 string," ++ keys ++ ",1,1,1 string," ++ keys ++ ",1,1,1 none none");
    try page_mod.expect(page.realm, "JSON.stringify({ ...data }) + JSON.stringify(Object.entries(data).length) + Object.assign({ late: 1 }, data)[5]", "{\"5\":\"five\",\"id\":\"7\",\"toString\":\"s\",\"\":\"empty\"}4five");
    // Without one: an attribute map, whose names are not enumerable, and a form.
    try page_mod.expect(page.realm, "[told(attrs, 'title'), told(attrs, 0), told(attrs, 'item'), told(form, 'one'), told(form, 0), told(form, 'none')].join(' ')", "object," ++ keys ++ ",0,0,1 object," ++ keys ++ ",0,1,1 none object," ++ keys ++ ",0,0,1 object," ++ keys ++ ",0,1,1 none");
    // What a definition asks of the descriptor it finds.
    try page_mod.expect(page.realm, "[Reflect.defineProperty(data, 'id', { value: '8' }), data.id, Reflect.defineProperty(data, 'id', { get() { return 9; } }), data.id, Object.isFrozen(data)].join()", "true,8,false,8,false");
}

// The three token lists, each gone through every way that script has.
test "a token list's items are read from the element, and go into an Array together" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.a = document.createElement('a'); a.className = 'one two  three'; a.rel = 'r s one'; a.setAttribute('part', 'p\\u00e9 q \\u65e5\\u672c'); globalThis.lists = [a.classList, a.relList, a.part]; 'ok'");
    inline for (.{ 0, 1, 2 }) |at| {
        const list = std.fmt.comptimePrint("lists[{d}]", .{at});
        // The text of each index, and none past the last.
        try page_mod.ok(page.realm, "((l) => [0, 1, 2].every((i) => l[i] === l.item(i) && typeof l[i] === 'string') && l[3] === undefined && l.item(3) === null && l.item(-1) === null && l.length === 3 ? 'ok' : 'no')(" ++ list ++ ")");
        inline for (.{ .{ "for (const t of " ++ list ++ ") k += t.length > 0 ? 1 : 0;", 600 }, .{ "for (let j = 0; j < 3; j++) k += " ++ list ++ "[j].length > 0 ? 1 : 0;", 300 }, .{ "k += [..." ++ list ++ "].length;", 100 }, .{ list ++ ".forEach((t) => { k++; });", 100 } }) |way| {
            const direct = try directCalls(&page);
            const handles = try counterOf(&page, "globals_created");
            try page_mod.ok(page.realm, "(() => { let k = 0; for (let i = 0; i < 100; i++) { " ++ way[0] ++ " } return k === 300 ? 'ok' : 'k=' + k; })()");
            const answered = try directCalls(&page) - direct;
            errdefer std.debug.print("{s}: {d} answered at once, {d} handles\n", .{ way[0], answered, (counterOf(&page, "globals_created") catch 0) - handles });
            try testing.expect(answered >= way[1]);
            if (std.mem.indexOf(u8, way[0], "forEach") == null) try testing.expect(try counterOf(&page, "globals_created") - handles < 100);
        }
    }
    try page_mod.expect(page.realm, "lists.map((l) => [...l].join('|')).join(' ')", "one|two|three r|s|one p\u{e9}|q|\u{65e5}\u{672c}");
    // While the element's attribute changes under it, and of a list with more than most have.
    try page_mod.expect(page.realm, "(() => { const seen = []; for (const t of a.classList) { seen.push(t); if (t === 'one') a.classList.remove('two'); if (seen.length < 4) a.classList.add('x' + seen.length); } return seen.join(); })()", "one,three,x1,x2,x3");
    try page_mod.expect(page.realm, "(() => { const names = Array.from({ length: 200 }, (_, i) => 'c' + i); a.className = names.join(' '); return [[...a.classList].join() === names.join(), Array.from(a.classList).length, a.classList[199], a.classList[200]].join(); })()", "true,200,c199,");
    // Script's own @@iterator, a property of the list's own, and an heir of one.
    try page_mod.expect(page.realm, "(() => { a.className = 'x y'; const l = a.classList; l.own = 1; const heir = Object.create(l); let first = [...l].join(), of_heir = heir[1]; DOMTokenList.prototype[Symbol.iterator] = function* () { yield 'mine'; }; const mine = [...l].join(); DOMTokenList.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator]; return [first, of_heir, mine, [...l]].join(' '); })()", "x,y y mine x,y");
}

test "every name that shows is listed, in its order: none, more than most objects have, and any text" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    try page_mod.expect(page.realm, "[document.createElement('p').dataset, document.createElement('p').attributes].map((o) => Reflect.ownKeys(o).length).join()", "0,0");
    // Seventeen names, and a hundred.
    for ([_][]const u8{ "17", "100" }) |count| {
        var source: [512]u8 = undefined;
        try page_mod.ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ const e = document.createElement('p'), want = []; for (let i = 0; i < {s}; i++) {{ e.setAttribute('data-n' + i, i); want.push('n' + i); }} return Object.keys(e.dataset).join() === want.join() && Object.values(e.dataset).join() === [...want.keys()].join() ? 'ok' : Object.keys(e.dataset).join(); }})()", .{count}));
    }
    // A text of two bytes a character, one beyond them, and half a pair, which is no text of UTF-8's: each its own key, after one that is ASCII.
    try page_mod.ok(page.realm, "(() => { const d = document.createElement('p').dataset, want = ['a', 'h\\u00e9', '\\u65e5\\u672c', '\\u{1f600}', 'x\\ud83d', '']; for (const n of want) d[n] = n; const got = Object.keys(d); return got.length === want.length && got.every((n, i) => n === want[i] && d[n] === n) ? 'ok' : JSON.stringify(got); })()");
    // An attribute map lists its indices and then its names, but for one that its prototype has; none of them is enumerable.
    try page_mod.expect(page.realm, "Object.getOwnPropertyNames(attrs).join() + ' ' + Object.keys(attrs).join()", "0,1,2,3,4,data-id,data-to-string,data-,title 0,1,2,3,4");
    // for-in goes on to what the prototype has.
    try page_mod.expect(page.realm, "(() => { DOMStringMap.prototype.extra = 1; const names = []; for (const n in data) names.push(n); delete DOMStringMap.prototype.extra; return names.join('|'); })()", "id|toString||extra");
    try page_mod.expect(page.realm, "JSON.stringify(data) + JSON.stringify(Object.assign({}, data)) + JSON.stringify(Object.entries(data))", "{\"id\":\"7\",\"toString\":\"s\",\"\":\"empty\"}{\"id\":\"7\",\"toString\":\"s\",\"\":\"empty\"}[[\"id\",\"7\"],[\"toString\",\"s\"],[\"\",\"empty\"]]");
}
