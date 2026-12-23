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
    try writer.writeHeldMembers(&buffer.writer, .held, "BaseViewImpl", "BaseView", base.attributes, base.operations, null, &parsed.model, &.{});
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
    try writer.writeHeldMembers(&heir.writer, .held, "ViewImpl", "View", view.attributes, view.operations, null, &parsed.model, held_results.ancestorsOnChain(&list, "View").?);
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
    try testing.expect(std.mem.indexOf(u8, buffer.written(), "pub const kept_objects = .{\n        .{ \"get_view\", \"View\", \"view_object\", \"view\" },\n    };\n") != null);
    var none: std.Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    const page = try parsed.members("Page");
    try writer.writeKeptObjects(&none.writer, .{ .interface_name = "Page" }, page.attributes, &kept_list);
    try testing.expectEqualStrings("", none.written());

    const base = try parsed.members("BaseView");
    var view: std.Io.Writer.Allocating = .init(testing.allocator);
    defer view.deinit();
    try writer.writeHeldMembers(&view.writer, .kept, "BaseViewImpl", "BaseView", base.attributes, base.operations, null, &parsed.model, &.{});
    for ([_][]const u8{
        "pub const kept = struct {",
        "pub const kept_view = true;",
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
