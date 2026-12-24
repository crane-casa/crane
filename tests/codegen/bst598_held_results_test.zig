//! Held results and kept objects (GitHub #598, #764; src/webidl/codegen/
//! held_results.zig): the operations that answer an object with no native
//! half, and the [SameObject] attributes whose object is one that its node
//! keeps - what codegen writes for them, and what it refuses.

const std = @import("std");
const testing = std.testing;
const codegen = @import("codegen");
const types = codegen.types;
const writer = codegen.writer;
const held_results = codegen.held_results;

const list = [_]held_results.Entry{.{
    .interface = "Desk",
    .operation = "readView",
    .argument = 0,
    .chain = &.{ "View", "BaseView" },
    .spec = "\"Return a live View of page\"",
}};

const kept_list = [_]held_results.Kept{.{
    .definer = "Viewed",
    .attribute = "view",
    .field = "view_object",
    .chain = &.{ "View", "BaseView" },
    .spec = "\"Return the View whose page is this\"",
}};

/// The kept objects of one attribute of an interface `Page`, whose own interface is `interface` with no parent.
fn keptOf(comptime interface: []const u8) [1]held_results.Kept {
    return .{.{ .definer = "Page", .attribute = "of", .field = "of_object", .chain = &.{interface}, .spec = "" }};
}

const Parsed = struct {
    arena: std.heap.ArenaAllocator,
    model: codegen.ir.IR,
    file: types.IDLFile,

    fn of(idl: []const u8) !Parsed {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        errdefer arena.deinit();
        const file = try codegen.idl_parser.Parser.parse(arena.allocator(), idl);
        var model = try codegen.ir.IR.init(arena.allocator());
        for (file.interfaces) |interface| try model.addInterface(interface, "test.idl");
        for (file.dictionaries) |dictionary| try model.addDictionary(dictionary, "test.idl");
        for (file.includes) |statement| try model.processIncludes(&.{statement});
        return .{ .arena = arena, .model = model, .file = file };
    }

    fn deinit(self: *Parsed) void {
        self.arena.deinit();
    }

    const Members = struct { attributes: []const types.Attribute, operations: []const types.Operation };

    fn members(self: *Parsed, name: []const u8) !Members {
        const allocator = self.arena.allocator();
        var attributes: std.ArrayList(types.Attribute) = .empty;
        var operations: std.ArrayList(types.Operation) = .empty;
        for (self.model.interfaces.get(name).?.members.items) |member| {
            if (member.asAttribute()) |attribute| try attributes.append(allocator, attribute);
            if (member.asOperation()) |operation| try operations.append(allocator, operation);
        }
        return .{ .attributes = attributes.items, .operations = operations.items };
    }
};

const plain =
    \\interface Page { };
    \\interface BaseView { [CEReactions] attribute DOMString text; readonly attribute unsigned long length;
    \\  getter DOMString item(unsigned long index); [CEReactions] undefined put([LegacyNullToEmptyString] DOMString value); };
    \\interface View : BaseView { attribute DOMString side; };
    \\interface Desk { [NewObject] View readView(Page page, optional DOMString? part); undefined close(); };
    \\
;

test "an operation's entry becomes a row of held_results and its held delegate; an interface with none has neither" {
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeHeldResults(&buffer.writer, "DeskImpl", "Desk", &list);
    try testing.expect(std.mem.indexOf(u8, buffer.written(), "pub const held_results = .{\n        .{ \"call_readView\", 0, \"View\" },\n    };\n") != null);
    try testing.expect(std.mem.indexOf(u8, buffer.written(), "pub const held_call_readView = DeskImpl.held_call_readView;\n") != null);
    var none: std.Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    try writer.writeHeldResults(&none.writer, "PageImpl", "Page", &list);
    try testing.expectEqualStrings("", none.written());
}

test "each interface of the result's chain gets its own members as functions of the object it is of, with their conversion tables and no reactions" {
    var parsed = try Parsed.of(plain);
    defer parsed.deinit();
    const base = try parsed.members("BaseView");
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try testing.expectEqual(@as(usize, 0), held_results.ancestorsOnChain(&list, "BaseView").?.len);
    try writer.writeHeldMembers(&buffer.writer, "BaseViewImpl", "BaseView", base.attributes, base.operations, null, &parsed.model, &.{});
    const written = buffer.written();
    for ([_][]const u8{
        "pub const held = struct {",
        "pub const Meta = BaseView.Meta;",
        "pub const State = BaseView.State;",
        "pub const get_text = BaseViewImpl.held_get_text;",
        "pub const set_text = BaseViewImpl.held_set_text;",
        "pub const get_length = BaseViewImpl.held_get_length;",
        "pub const call_item = BaseViewImpl.held_call_item;",
        "pub const call_put = BaseViewImpl.held_call_put;",
        "pub const legacy_null_to_empty = .{",
        ".{ \"call_put\", 0b1 },",
    }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, written });
        try testing.expect(std.mem.indexOf(u8, written, wanted) != null);
    }
    for ([_][]const u8{ "set_length", "ce_reactions", "CEReactions.begin", "side" }) |unwanted| {
        errdefer std.debug.print("not wanted: {s}\nin:\n{s}\n", .{ unwanted, written });
        try testing.expect(std.mem.indexOf(u8, written, unwanted) == null);
    }
    // An heir's has its ancestors' too, by their own.
    var heir: std.Io.Writer.Allocating = .init(testing.allocator);
    defer heir.deinit();
    const view = try parsed.members("View");
    try writer.writeHeldMembers(&heir.writer, "ViewImpl", "View", view.attributes, view.operations, null, &parsed.model, held_results.ancestorsOnChain(&list, "View").?);
    for ([_][]const u8{ "pub const get_side = ViewImpl.held_get_side;", "pub const get_text = BaseView.held.get_text;", "pub const call_put = BaseView.held.call_put;" }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, heir.written() });
        try testing.expect(std.mem.indexOf(u8, heir.written(), wanted) != null);
    }
    try testing.expect(held_results.ancestorsOnChain(&list, "Page") == null);
}

test "a kept attribute is a row of kept_objects wherever its mixin is included, and its object's members keep their reactions" {
    var parsed = try Parsed.of(plain ++
        \\interface mixin Viewed { [SameObject, PutForwards=text] readonly attribute View view; };
        \\interface Sheet { readonly attribute DOMString name; };
        \\Sheet includes Viewed;
    );
    defer parsed.deinit();
    try held_results.checkKept(&parsed.model, &kept_list, .every);
    const sheet = try parsed.members("Sheet");
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeKeptObjects(&buffer.writer, .{ .interface_name = "Sheet" }, sheet.attributes, &kept_list);
    errdefer std.debug.print("{s}\n", .{buffer.written()});
    try testing.expect(std.mem.indexOf(u8, buffer.written(), "pub const kept_objects = .{\n        .{ \"get_view\", \"View\", \"view_object\", \"\", 1 },\n    };\n") != null);
    var none: std.Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    const page = try parsed.members("Page");
    try writer.writeKeptObjects(&none.writer, .{ .interface_name = "Page" }, page.attributes, &kept_list);
    try testing.expectEqualStrings("", none.written());

    const base = try parsed.members("BaseView");
    var view: std.Io.Writer.Allocating = .init(testing.allocator);
    defer view.deinit();
    try writer.writeKeptMembers(&view.writer, &kept_list, "BaseViewImpl", "BaseView", base.attributes, base.operations, null, &parsed.model);
    for ([_][]const u8{
        "pub const kept = struct {",
        "pub const kept_view = 1;",
        "    pub const kept_views = .{ kept };\n",
        "pub const get_text = BaseViewImpl.kept_get_text;",
        "pub const set_text = runtime.CEReactions.reacting(BaseViewImpl.kept_set_text);",
        "pub const call_item = BaseViewImpl.kept_call_item;",
        "pub const call_put = runtime.CEReactions.reacting(BaseViewImpl.kept_call_put);",
        "pub const ce_reactions = .{\n            \"set_text\",\n            \"call_put\",\n        };",
    }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, view.written() });
        try testing.expect(std.mem.indexOf(u8, view.written(), wanted) != null);
    }
}

/// A legacy platform object (WebIDL 3.9), as DOMStringMap is.
const named =
    \\interface Table { getter DOMString (DOMString name); [CEReactions] setter undefined (DOMString name, DOMString value);
    \\  [CEReactions] deleter undefined (DOMString name); };
    \\
;

test "a kept legacy platform object has its anonymous operations, with their reactions, and the names it answers for" {
    var parsed = try Parsed.of(named);
    defer parsed.deinit();
    const table = try parsed.members("Table");
    var kept: std.Io.Writer.Allocating = .init(testing.allocator);
    defer kept.deinit();
    try writer.writeKeptMembers(&kept.writer, &keptOf("Table"), "TableImpl", "Table", table.attributes, table.operations, null, &parsed.model);
    for ([_][]const u8{
        "pub const call_getter = TableImpl.kept_call_getter;",
        "pub const call_setter = runtime.CEReactions.reacting(TableImpl.kept_call_setter);",
        "pub const call_deleter = runtime.CEReactions.reacting(TableImpl.kept_call_deleter);",
        "pub const getSupportedPropertyNames = TableImpl.kept_getSupportedPropertyNames;",
        "pub const isSupportedPropertyName = if (@hasDecl(TableImpl, \"isSupportedPropertyName\")) TableImpl.kept_isSupportedPropertyName else {};",
        "pub const ce_reactions = .{\n            \"call_setter\",\n            \"call_deleter\",\n        };",
    }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, kept.written() });
        try testing.expect(std.mem.indexOf(u8, kept.written(), wanted) != null);
    }
    // What an operation answers has none: a held object's named properties are its prototype's.
    var held: std.Io.Writer.Allocating = .init(testing.allocator);
    defer held.deinit();
    try writer.writeHeldMembers(&held.writer, "TableImpl", "Table", table.attributes, table.operations, null, &parsed.model, &.{});
    for ([_][]const u8{ "call_getter", "SupportedPropertyName", "direct_" }) |unwanted| {
        errdefer std.debug.print("not wanted: {s}\nin:\n{s}\n", .{ unwanted, held.written() });
        try testing.expect(std.mem.indexOf(u8, held.written(), unwanted) == null);
    }
}

test "a kept object's view has the direct members of its interface where its impl has them for one" {
    var parsed = try Parsed.of("interface DOMTokenList { readonly attribute unsigned long length; attribute DOMString value; [CEReactions] undefined add(DOMString... tokens); boolean supports(DOMString token); };");
    defer parsed.deinit();
    const list_members = try parsed.members("DOMTokenList");
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeKeptMembers(&buffer.writer, &keptOf("DOMTokenList"), "DOMTokenListImpl", "DOMTokenList", list_members.attributes, list_members.operations, null, &parsed.model);
    errdefer std.debug.print("{s}\n", .{buffer.written()});
    for ([_][]const u8{
        "pub const direct_length = if (@hasDecl(DOMTokenListImpl, \"kept_direct_length\")) DOMTokenListImpl.kept_direct_length else {};",
        "pub const direct_value = if (@hasDecl(DOMTokenListImpl, \"kept_direct_value\")) DOMTokenListImpl.kept_direct_value else {};",
        "pub const direct_add = if (@hasDecl(DOMTokenListImpl, \"kept_direct_add\")) DOMTokenListImpl.kept_direct_add else {};",
    }) |wanted| try testing.expect(std.mem.indexOf(u8, buffer.written(), wanted) != null);
    // `supports` has no direct member on any object.
    try testing.expect(std.mem.indexOf(u8, buffer.written(), "direct_supports") == null);
}

test "a kept list whose indexed getter answers for the whole of it says so of its view too" {
    var parsed = try Parsed.of("interface NodeList { getter Node? item(unsigned long index); readonly attribute unsigned long length; }; interface Node { };");
    defer parsed.deinit();
    const list_members = try parsed.members("NodeList");
    var entry = keptOf("NodeList");
    entry[0].view = "child_nodes";
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeKeptMembers(&buffer.writer, &entry, "NodeListImpl", "NodeList", list_members.attributes, list_members.operations, null, &parsed.model);
    errdefer std.debug.print("{s}\n", .{buffer.written()});
    for ([_][]const u8{
        "pub const direct_item = NodeListImpl.kept_child_nodes.kept_direct_item;",
        "pub const direct_item_run = NodeListImpl.kept_child_nodes.kept_direct_item_run;",
        "pub const direct_item_place = NodeListImpl.kept_child_nodes.kept_direct_item_place;",
    }) |wanted| try testing.expect(std.mem.indexOf(u8, buffer.written(), wanted) != null);
}

/// Tabs of a page, and of a page's side: one interface, which reads another thing of the page for each.
const views = [_]held_results.Kept{
    .{ .definer = "Page", .attribute = "view", .field = "view_object", .chain = &.{ "View", "BaseView" }, .spec = "" },
    .{ .definer = "Page", .attribute = "tabs", .view = "top", .field = "tabs_object", .chain = &.{ "SideTabs", "Tabs" }, .spec = "" },
    .{ .definer = "Page", .attribute = "sideTabs", .view = "side", .field = "side_tabs_object", .chain = &.{ "SideTabs", "Tabs" }, .spec = "" },
    .{ .definer = "Sheet", .attribute = "sideTabs", .view = "side", .field = "side_tabs_object", .chain = &.{ "SideTabs", "Tabs" }, .spec = "" },
};

const tabs =
    \\interface BaseView { };
    \\interface View : BaseView { };
    \\interface Tabs { readonly attribute unsigned long length; [CEReactions] undefined add(DOMString tab); };
    \\interface SideTabs : Tabs { };
    \\interface Page { [SameObject] readonly attribute View view; [SameObject] readonly attribute SideTabs tabs; [SameObject] readonly attribute SideTabs sideTabs; };
    \\interface Sheet { [SameObject] readonly attribute SideTabs sideTabs; };
    \\
;

test "an interface whose kept objects are of more than one attribute has a view for each, and every kind has its number" {
    for ([_]u8{ 1, 2, 3, 3 }, &views) |number, *entry| try testing.expectEqual(number, held_results.numberOf(&views, entry));
    var parsed = try Parsed.of(tabs);
    defer parsed.deinit();
    try held_results.checkKept(&parsed.model, &views, .every);
    const sheet = try parsed.members("Sheet");
    var row: std.Io.Writer.Allocating = .init(testing.allocator);
    defer row.deinit();
    try writer.writeKeptObjects(&row.writer, .{ .interface_name = "Sheet" }, sheet.attributes, &views);
    errdefer std.debug.print("{s}\n", .{row.written()});
    try testing.expect(std.mem.indexOf(u8, row.written(), ".{ \"get_sideTabs\", \"SideTabs\", \"side_tabs_object\", \"\", 3 },") != null);

    const base = try parsed.members("Tabs");
    var own: std.Io.Writer.Allocating = .init(testing.allocator);
    defer own.deinit();
    try writer.writeKeptMembers(&own.writer, &views, "TabsImpl", "Tabs", base.attributes, base.operations, null, &parsed.model);
    for ([_][]const u8{
        "    pub const kept_top = struct {",
        "        pub const kept_view = 2;",
        "        pub const get_length = TabsImpl.kept_top.kept_get_length;",
        "        pub const call_add = runtime.CEReactions.reacting(TabsImpl.kept_top.kept_call_add);",
        "    pub const kept_side = struct {",
        "        pub const kept_view = 3;",
        "        pub const get_length = TabsImpl.kept_side.kept_get_length;",
        "    pub const kept_views = .{ kept_top, kept_side };\n",
    }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, own.written() });
        try testing.expect(std.mem.indexOf(u8, own.written(), wanted) != null);
    }
    // An heir's members are its ancestors' of the same view.
    var heir: std.Io.Writer.Allocating = .init(testing.allocator);
    defer heir.deinit();
    try writer.writeKeptMembers(&heir.writer, &views, "SideTabsImpl", "SideTabs", &.{}, &.{}, null, &parsed.model);
    for ([_][]const u8{ "pub const get_length = Tabs.kept_top.get_length;", "pub const call_add = Tabs.kept_side.call_add;" }) |wanted| {
        errdefer std.debug.print("missing: {s}\nin:\n{s}\n", .{ wanted, heir.written() });
        try testing.expect(std.mem.indexOf(u8, heir.written(), wanted) != null);
    }
    // One on no chain has none.
    var none: std.Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    try writer.writeKeptMembers(&none.writer, &views, "SheetImpl", "Sheet", sheet.attributes, &.{}, null, &parsed.model);
    try testing.expectEqualStrings("", none.written());
}

test "a view's direct members are its container's own, which declares each" {
    var parsed = try Parsed.of("interface DOMTokenList { readonly attribute unsigned long length; [CEReactions] undefined add(DOMString... tokens); };");
    defer parsed.deinit();
    const list_members = try parsed.members("DOMTokenList");
    var entry = keptOf("DOMTokenList");
    entry[0].view = "class";
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeKeptMembers(&buffer.writer, &entry, "DOMTokenListImpl", "DOMTokenList", list_members.attributes, list_members.operations, null, &parsed.model);
    errdefer std.debug.print("{s}\n", .{buffer.written()});
    for ([_][]const u8{
        "pub const direct_length = DOMTokenListImpl.kept_class.kept_direct_length;",
        "pub const direct_add = DOMTokenListImpl.kept_class.kept_direct_add;",
    }) |wanted| try testing.expect(std.mem.indexOf(u8, buffer.written(), wanted) != null);
}

test "kinds of kept objects are refused that share a word of the rare data, or a view's name in one interface, or are too many" {
    var parsed = try Parsed.of(tabs);
    defer parsed.deinit();
    var bad = views;
    // Two kinds in one word.
    bad[2].field = "tabs_object";
    bad[3].field = "tabs_object";
    try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
    // One kind in two.
    bad = views;
    bad[3].field = "another_object";
    try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
    // A view of the ancestor that two heirs share.
    bad = views;
    bad[1].chain = &.{ "View", "BaseView" };
    bad[1].view = null;
    bad[0].chain = &.{"BaseView"};
    try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
    // One more than an object can say.
    var many: [held_results.most_kinds + 1]held_results.Kept = @splat(views[1]);
    var names: [many.len][2]u8 = undefined;
    for (&many, &names, 0..) |*entry, *name, i| {
        name.* = .{ 'v', 'a' + @as(u8, @intCast(i)) };
        entry.view = name;
        entry.field = name;
    }
    try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &many, .every));
}

/// Three interfaces that have a list each of their own kind of thing, and one that every one of them has by its ancestor.
const lists =
    \\interface Row { }; interface List { readonly attribute unsigned long length; };
    \\interface Thing { [SameObject] readonly attribute List all; };
    \\interface Table : Thing { [SameObject] readonly attribute List rows; };
    \\interface Control : Thing { readonly attribute List labels; };
    \\interface Field : Thing { readonly attribute List? labels; };
    \\
;
const list_kinds = [_]held_results.Kept{
    .{ .definer = "Table", .attribute = "rows", .view = "rows", .field = "own_list", .chain = &.{"List"}, .spec = "" },
    labelsOf("Control", false),
    labelsOf("Field", true),
    .{ .definer = "Thing", .attribute = "all", .view = "all", .field = "all_list", .chain = &.{"List"}, .spec = "" },
};

fn labelsOf(comptime definer: []const u8, comptime may_be_null: bool) held_results.Kept {
    return .{ .definer = definer, .attribute = "labels", .view = "labels", .field = "own_list", .chain = &.{"List"}, .same_in_words = true, .may_be_null = may_be_null, .spec = "\"must return that object\"" };
}

test "kinds that no interface has two of have one word between them" {
    var parsed = try Parsed.of(lists);
    defer parsed.deinit();
    try held_results.checkKept(&parsed.model, &list_kinds, .every);
    for ([_]u8{ 1, 2, 2, 3 }, &list_kinds) |number, *entry| try testing.expectEqual(number, held_results.numberOf(&list_kinds, entry));
    // One that an ancestor has is of each of its heirs.
    var bad = list_kinds;
    bad[3].field = "own_list";
    try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
}

test "the specification can say in words that an object is always the same, and that there is none at times" {
    var parsed = try Parsed.of(lists);
    defer parsed.deinit();
    // The entry says what the IDL says: no more, and no less.
    for (0..3) |at| {
        var bad = list_kinds;
        bad[at].same_in_words = !bad[at].same_in_words;
        try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
        bad = list_kinds;
        bad[at].may_be_null = !bad[at].may_be_null;
        try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &bad, .every));
    }
}

test "an attribute whose impl keeps the object under another name than its own says so in its row" {
    var parsed = try Parsed.of(plain ++ "interface Sheet { [SameObject] readonly attribute View view; };");
    defer parsed.deinit();
    var entry = kept_list[0];
    entry.definer = "Sheet";
    entry.own = "wide_view";
    const sheet = try parsed.members("Sheet");
    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeKeptObjects(&buffer.writer, .{ .interface_name = "Sheet" }, sheet.attributes, &.{entry});
    errdefer std.debug.print("{s}\n", .{buffer.written()});
    try testing.expect(std.mem.indexOf(u8, buffer.written(), ".{ \"get_view\", \"View\", \"view_object\", \"wide_view\", 1 },") != null);
}

test "a kept object is refused when its attribute can change, or can be another object, or its chain is not the IDL's" {
    const bad = [_][]const u8{
        "interface mixin Viewed { [SameObject] attribute View view; };",
        "interface mixin Viewed { readonly attribute View view; };",
        "interface mixin Viewed { [SameObject] readonly attribute View? view; };",
        "interface mixin Viewed { [SameObject] readonly attribute BaseView view; };",
        "interface mixin Viewed { [SameObject] readonly attribute View view; }; interface Taker { undefined take(View view); };",
    };
    for (bad) |idl| {
        var buffer: [2048]u8 = undefined;
        var parsed = try Parsed.of(try std.fmt.bufPrint(&buffer, "{s}{s} interface Sheet {{ }}; Sheet includes Viewed;", .{ plain, idl }));
        defer parsed.deinit();
        errdefer std.debug.print("accepted: {s}\n", .{idl});
        try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &kept_list, .every));
    }
}

test "a model of some of the sources says nothing of an entry it has not all of; in one of every source the entry is stale" {
    for ([_][]const u8{
        "interface Page { };",
        // The interface without the operation, as a fixture's Window has it.
        "interface Page { }; interface Desk { undefined close(); };",
        // The operation and the attribute, with part of the chain.
        "interface Page { }; interface View { }; interface Desk { View readView(Page page); }; interface mixin Viewed { [SameObject] readonly attribute View view; }; interface Sheet { }; Sheet includes Viewed;",
    }) |idl| {
        var parsed = try Parsed.of(idl);
        defer parsed.deinit();
        errdefer std.debug.print("{s}\n", .{idl});
        try held_results.check(&parsed.model, &list, .some);
        try held_results.checkKept(&parsed.model, &kept_list, .some);
        try testing.expectError(error.HeldResult, held_results.check(&parsed.model, &list, .every));
        try testing.expectError(error.HeldResult, held_results.checkKept(&parsed.model, &kept_list, .every));
    }
    // What it has all of is held to the same rules.
    var parsed = try Parsed.of(plain ++ "interface Taker { undefined take(View view); };");
    defer parsed.deinit();
    try testing.expectError(error.HeldResult, held_results.check(&parsed.model, &list, .some));
}

test "an entry is refused when its chain, its argument or its result is not the IDL's, and when a member takes such an object" {
    {
        var parsed = try Parsed.of(plain);
        defer parsed.deinit();
        try held_results.check(&parsed.model, &list, .every);
    }
    const bad = [_][]const u8{
        // The chain ends below the ancestry's root, or is not it.
        "interface Page { }; interface Root { }; interface BaseView : Root { }; interface View : BaseView { }; interface Desk { View readView(Page page); };",
        "interface Page { }; interface BaseView { }; interface View { }; interface Desk { View readView(Page page); };",
        // No such operation, two of them, no argument, an optional one.
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View read(Page page); };",
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(Page page); View readView(Page page, long part); };",
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(); };",
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(optional Page page); };",
        // Another argument a call can give, or must, that says something.
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(Page page, long part); };",
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(Page page, optional DOMString part); };",
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { View readView(Page page, DOMString? part); };",
        // Another result.
        "interface Page { }; interface BaseView { }; interface View : BaseView { }; interface Desk { BaseView readView(Page page); };",
        // A member that takes one: an argument, a sequence's element, a
        // writable attribute, a dictionary's member.
        plain ++ "interface Taker { undefined take(View view); };",
        plain ++ "interface Taker { undefined take(sequence<BaseView> views); };",
        plain ++ "interface Taker { attribute View view; };",
        plain ++ "dictionary Options { BaseView view; };",
    };
    for (bad) |idl| {
        var parsed = try Parsed.of(idl);
        defer parsed.deinit();
        errdefer std.debug.print("accepted: {s}\n", .{idl});
        try testing.expectError(error.HeldResult, held_results.check(&parsed.model, &list, .every));
    }
    // A readonly attribute answers one: an object with an instance.
    var reads = try Parsed.of(plain ++ "interface Reader { readonly attribute View view; };");
    defer reads.deinit();
    try held_results.check(&reads.model, &list, .every);
}
