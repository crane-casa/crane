//! Lane node650 (GitHub #650): what the adapter keeps for each interface is
//! found by the key its vtable carries (runtime.VTable.interface_key), where
//! every wrapper made looked its interface's name up twice. The two ways must
//! give one answer for every interface, and a vtable with no key - one
//! written by hand - is looked up by its name.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const fixture = @import("evt657_page.zig");

const bindings = v8.interface_bindings;

test "node650: an interface's wrapper facts by its vtable's key are those by its name, for every interface" {
    @setEvalBranchQuota(1_000_000);
    var asked: usize = 0;
    var born_changed: usize = 0;
    inline for (comptime @typeInfo(interfaces).@"struct".decl_names) |decl_name| {
        const Interface = @field(interfaces, decl_name);
        // hasdecl: every generated interface (src/webidl/interfaces/) declares `pub const Meta` and, unless it is a mixin, `pub const vtable`; the root's other declarations are none
        if (@typeInfo(Interface) != .@"struct" or !@hasDecl(Interface, "Meta") or !@hasDecl(Interface, "vtable")) continue;
        // hasdecl: every generated interface's Meta declares `pub const name`
        if (comptime !@hasDecl(Interface.Meta, "name")) continue;
        const vtable: *const runtime.VTable = &Interface.vtable;
        try testing.expectEqualStrings(Interface.Meta.name, vtable.name);
        try testing.expectEqual(runtime.interfaceKey(Interface.Meta.name), vtable.interface_key);
        const by_name = bindings.wrapperFactsOf(vtable.name);
        const by_key = bindings.wrapperFactsFor(vtable);
        try testing.expectEqual(by_name.born_changed, by_key.born_changed);
        try testing.expectEqual(by_name.state_blocks.ptr, by_key.state_blocks.ptr);
        try testing.expectEqual(by_name.state_blocks.len, by_key.state_blocks.len);
        asked += 1;
        if (by_key.born_changed) born_changed += 1;
    }
    std.debug.print("{d} interfaces, {d} born changed\n", .{ asked, born_changed });
    try testing.expect(asked > 1000 and born_changed >= 20);
}

test "node650: a vtable with no key is looked up by its name, and a name no interface has finds nothing" {
    var by_hand = interfaces.Event.vtable;
    by_hand.interface_key = 0;
    try testing.expect(bindings.wrapperFactsFor(&by_hand).born_changed);
    by_hand.name = "NoSuchInterface";
    try testing.expect(!bindings.wrapperFactsFor(&by_hand).born_changed);
    by_hand.interface_key = runtime.interfaceKey("NoSuchInterface");
    try testing.expect(!bindings.wrapperFactsFor(&by_hand).born_changed);
    try testing.expect(runtime.interfaceKey("") != 0);
}

test "node650: a registered interface is found by its vtable's key as by its name" {
    var page = try fixture.Page.make();
    defer page.end();
    // Wraps of a node, of an object an operation returns and of one its
    // constructor makes: each registers its interface if nothing has.
    try fixture.expect(page.realm,
        \\[document.createElement('div'), document.createTextNode('t'), document.createRange(), new Event('x'), new Headers()]
        \\  .map((o) => Object.prototype.toString.call(o)).join(' ')
    , "[object HTMLDivElement] [object Text] [object Range] [object Event] [object Headers]");
    const isolate = v8.ffi.v8_Isolate_GetCurrent().?;
    const storage = v8.isolate_templates.getTemplateStorage(isolate).?;
    inline for (.{ interfaces.HTMLDivElement, interfaces.Text, interfaces.Range, interfaces.Event, interfaces.Headers }) |Interface| {
        const by_name = storage.registered.get(Interface.Meta.name) orelse return error.NotRegistered;
        const by_key = v8.isolate_templates.registeredFor(storage, &Interface.vtable) orelse return error.NotFoundByKey;
        try testing.expectEqual(by_name.template, by_key.template);
        try testing.expectEqual(by_name.index, by_key.index);
        var by_hand = Interface.vtable;
        by_hand.interface_key = 0;
        try testing.expectEqual(by_name.index, v8.isolate_templates.registeredFor(storage, &by_hand).?.index);
    }
    var none = interfaces.Event.vtable;
    none.name = "NoSuchInterface";
    none.interface_key = runtime.interfaceKey("NoSuchInterface");
    try testing.expect(v8.isolate_templates.registeredFor(storage, &none) == null);
}
