//! What the IDL says that takes a number (tools/number_hunt.zig): each operation, constructor and attribute that can be set, with the kinds of its arguments, and the dictionaries that they name. So a member that a
//! specification adds is asked with no line written for it.
const std = @import("std");
const codegen = @import("codegen");
const types = codegen.types;

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Model = struct {
    arena: Allocator,
    /// Of an interface, a mixin or a namespace, what every definition and partial definition of it has.
    members: std.StringArrayHashMapUnmanaged(std.ArrayList(types.Member)) = .empty,
    dictionaries: std.StringArrayHashMapUnmanaged(Dictionary) = .empty,
    typedefs: std.StringHashMapUnmanaged(types.IDLType) = .empty,
    enums: std.StringHashMapUnmanaged(types.Enum) = .empty,
    includes: std.ArrayList(types.Includes) = .empty,

    const Dictionary = struct { base: ?[]const u8 = null, members: std.ArrayList(types.DictionaryMember) = .empty };

    /// `file` outlives the model.
    pub fn add(self: *Model, file: types.IDLFile) Allocator.Error!void {
        for (file.interfaces) |own| if (!own.callback) try self.addMembers(own.name, own.members);
        for (file.namespaces) |own| try self.addMembers(own.name, own.members);
        for (file.dictionaries) |own| {
            const entry = try self.dictionaries.getOrPutValue(self.arena, own.name, .{});
            if (own.inheritance) |base| entry.value_ptr.base = base;
            try entry.value_ptr.members.appendSlice(self.arena, own.members);
        }
        for (file.typedefs) |own| try self.typedefs.put(self.arena, own.name, own.idlType);
        for (file.enums) |own| try self.enums.put(self.arena, own.name, own);
        try self.includes.appendSlice(self.arena, file.includes);
    }

    fn addMembers(self: *Model, name: []const u8, members: []const types.Member) Allocator.Error!void {
        const entry = try self.members.getOrPutValue(self.arena, name, .empty);
        try entry.value_ptr.appendSlice(self.arena, members);
    }

    /// `const DICTS = {..}, OPS = [..]` for the pages: of each member [the interface, "c" for a call, "s" for a static one, "n" for a constructor or "a" for an attribute, its name, the kinds of its arguments].
    pub fn write(self: *Model, w: *Writer) (Writer.Error || Allocator.Error)!void {
        try w.writeAll("const DICTS = {");
        var dictionaries = self.dictionaries.iterator();
        while (dictionaries.next()) |entry| {
            try w.print("\n{f}: [", .{std.json.fmt(entry.key_ptr.*, .{})});
            var name: ?[]const u8 = entry.key_ptr.*;
            // (A base names no dictionary that comes back to it: the generator refuses one.)
            while (name) |own| {
                const its = self.dictionaries.get(own) orelse break;
                for (its.members.items) |member| {
                    try w.print("[{f}, ", .{std.json.fmt(member.name, .{})});
                    try self.writeKind(w, &member.idlType, 0);
                    try w.print(", {d}],", .{@intFromBool(member.required)});
                }
                name = its.base;
            }
            try w.writeAll("],");
        }
        try w.writeAll("\n};\nconst OPS = [");
        var interfaces = self.members.iterator();
        while (interfaces.next()) |entry| {
            try self.writeMembers(w, entry.key_ptr.*, entry.value_ptr.items);
            for (self.includes.items) |own| if (std.mem.eql(u8, own.target, entry.key_ptr.*)) {
                if (self.members.get(own.mixin)) |mixin| try self.writeMembers(w, entry.key_ptr.*, mixin.items);
            };
        }
        try w.writeAll("\n];\n");
    }

    fn writeMembers(self: *Model, w: *Writer, interface: []const u8, members: []const types.Member) (Writer.Error || Allocator.Error)!void {
        for (members) |member| switch (member.type) {
            .operation => {
                const own = member.operation.?;
                const name = own.name orelse continue;
                if (own.special != null and own.special.? == .stringifier) continue;
                try self.writeCall(w, interface, if (own.static) "s" else "c", name, own.arguments);
            },
            .constructor => try self.writeCall(w, interface, "n", "", member.constructor.?.arguments),
            .attribute => {
                const own = member.attribute.?;
                if (own.readonly or own.static or !try self.takesNumber(&own.idlType, 0)) continue;
                try w.print("\n[{f}, \"a\", {f}, [", .{ std.json.fmt(interface, .{}), std.json.fmt(own.name, .{}) });
                try self.writeKind(w, &own.idlType, 0);
                try w.writeAll("]],");
            },
            else => {},
        };
    }

    fn writeCall(self: *Model, w: *Writer, interface: []const u8, how: []const u8, name: []const u8, arguments: []const types.Argument) (Writer.Error || Allocator.Error)!void {
        for (arguments) |argument| {
            if (try self.takesNumber(&argument.idlType, 0)) break;
        } else return;
        try w.print("\n[{f}, \"{s}\", {f}, [", .{ std.json.fmt(interface, .{}), how, std.json.fmt(name, .{}) });
        for (arguments) |argument| {
            try self.writeKind(w, &argument.idlType, 0);
            try w.writeAll(",");
        }
        try w.writeAll("]],");
    }

    /// A typedef of a typedef, a sequence of one, and so on: no specification goes deeper than a few.
    const most_depth = 8;

    /// Whether a number may be given for one of these, or be in what is given: a text may be read as one.
    fn takesNumber(self: *Model, own: *const types.IDLType, depth: usize) Allocator.Error!bool {
        if (depth == most_depth) return false;
        if (own.unionTypes) |all| {
            for (all) |*one| if (try self.takesNumber(one, depth + 1)) return true;
            return false;
        }
        if (try self.listOf(own)) |list| return self.takesNumber(&list.item, depth + 1);
        if (isNumber(own.type) or isText(own.type) or std.mem.eql(u8, own.type, "any") or std.mem.eql(u8, own.type, "object")) return true;
        if (self.typedefs.getPtr(own.type)) |other| return self.takesNumber(other, depth + 1);
        var name: ?[]const u8 = own.type;
        while (name) |one| {
            const its = self.dictionaries.get(one) orelse return false;
            for (its.members.items) |member| if (try self.takesNumber(&member.idlType, depth + 1)) return true;
            name = its.base;
        }
        return false;
    }

    /// ["n"] a number, ["b"] a boolean, ["s"] a text, ["e", its values] an enumeration, ["d", its name] a dictionary, ["q", the kind of its items] a sequence, ["r", the kind of its values] a record, ["o", the interface] an
    /// object, ["*"] anything. Of a union the first of these that takes a number.
    fn writeKind(self: *Model, w: *Writer, own: *const types.IDLType, depth: usize) (Writer.Error || Allocator.Error)!void {
        if (depth == most_depth) return w.writeAll("[\"*\"]");
        if (own.unionTypes) |all| {
            for (all) |*one| if (self.isNumberAtLast(one, 0)) return w.writeAll("[\"n\"]");
            for (all) |*one| if (!isText(one.type) and try self.takesNumber(one, depth + 1)) return self.writeKind(w, one, depth + 1);
            return self.writeKind(w, &all[0], depth + 1);
        }
        if (try self.listOf(own)) |list| {
            try w.writeAll(if (list.is_record) "[\"r\", " else "[\"q\", ");
            try self.writeKind(w, &list.item, depth + 1);
            return w.writeAll("]");
        }
        if (isNumber(own.type)) return w.writeAll("[\"n\"]");
        if (isText(own.type)) return w.writeAll("[\"s\"]");
        if (std.mem.eql(u8, own.type, "boolean")) return w.writeAll("[\"b\"]");
        if (std.mem.eql(u8, own.type, "any") or std.mem.eql(u8, own.type, "object")) return w.writeAll("[\"*\"]");
        if (self.typedefs.getPtr(own.type)) |other| return self.writeKind(w, other, depth + 1);
        if (self.enums.get(own.type)) |its| {
            try w.writeAll("[\"e\", [");
            // (With the quotes that they have in the IDL.)
            for (its.values, 0..) |value, i| try w.print("{s}{s}", .{ if (i == 0) "" else ",", value });
            return w.writeAll("]]");
        }
        return w.print("[\"{s}\", {f}]", .{ if (self.dictionaries.contains(own.type)) "d" else "o", std.json.fmt(own.type, .{}) });
    }

    const List = struct { is_record: bool, item: types.IDLType };

    /// What a sequence, an array or a record is of, which the parser has as a text: it is given to the parser again. Null for what is none.
    fn listOf(self: *Model, own: *const types.IDLType) Allocator.Error!?List {
        const inner = own.generic orelse return null;
        const is_record = std.mem.eql(u8, own.type, "record");
        if (!is_record and !std.mem.eql(u8, own.type, "sequence") and !std.mem.eql(u8, own.type, "FrozenArray") and !std.mem.eql(u8, own.type, "ObservableArray")) return null;
        // (A record's key is a text of some kind, and has no comma in it.)
        const item = if (is_record) inner[(std.mem.indexOfScalar(u8, inner, ',') orelse return null) + 1 ..] else inner;
        const file = codegen.idl_parser.Parser.parse(self.arena, try std.fmt.allocPrint(self.arena, "typedef {s} Item;", .{item})) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("number_hunt: the item of a list is no type: {s} ({t})", .{ inner, err }),
        };
        return .{ .is_record = is_record, .item = file.typedefs[0].idlType };
    }

    fn isNumberAtLast(self: *Model, own: *const types.IDLType, depth: usize) bool {
        if (own.unionTypes != null or own.generic != null or depth == most_depth) return false;
        return isNumber(own.type) or if (self.typedefs.getPtr(own.type)) |other| self.isNumberAtLast(other, depth + 1) else false;
    }
};

fn isNumber(name: []const u8) bool {
    const all = [_][]const u8{ "byte", "octet", "short", "unsigned short", "long", "unsigned long", "long long", "unsigned long long", "float", "unrestricted float", "double", "unrestricted double", "bigint" };
    return for (all) |own| {
        if (std.mem.eql(u8, own, name)) break true;
    } else false;
}

fn isText(name: []const u8) bool {
    return std.mem.eql(u8, name, "DOMString") or std.mem.eql(u8, name, "USVString") or std.mem.eql(u8, name, "ByteString") or std.mem.eql(u8, name, "CSSOMString");
}

const testing = std.testing;

fn modelOf(arena: Allocator, source: []const u8) ![]const u8 {
    var model: Model = .{ .arena = arena };
    try model.add(try codegen.idl_parser.Parser.parse(arena, source));
    var out: Writer.Allocating = .init(arena);
    try model.write(&out.writer);
    return out.written();
}

fn expectHas(text: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("not in it: {s}\n{s}\n", .{ wanted, text });
    try testing.expect(std.mem.indexOf(u8, text, wanted) != null);
}

test "a member is there with the kinds of its arguments, a mixin's too, and one that takes no number is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = try modelOf(arena.allocator(),
        \\typedef double Time;
        \\enum Way { "up", "down" };
        \\dictionary Base { long long age; };
        \\dictionary Options : Base { required DOMString name; Time? expires; Way way; };
        \\interface Jar { constructor(unsigned long size); undefined set(Options options); undefined turn(Way way, Jar other); static Jar of(sequence<(double or DOMString)> all); undefined nest(sequence<sequence<unsigned long>> all, record<DOMString, float> sizes); attribute long depth; readonly attribute long width; attribute Jar next; };
        \\partial interface Jar { undefined later(boolean now, unrestricted double x); };
        \\interface mixin Lid { attribute float angle; };
        \\Jar includes Lid;
    );
    try expectHas(text, "\"Options\": [[\"name\", [\"s\"], 1],[\"expires\", [\"n\"], 0],[\"way\", [\"e\", [\"up\",\"down\"]], 0],[\"age\", [\"n\"], 0],],");
    try expectHas(text, "[\"Jar\", \"n\", \"\", [[\"n\"],]],");
    try expectHas(text, "[\"Jar\", \"c\", \"set\", [[\"d\", \"Options\"],]],");
    try expectHas(text, "[\"Jar\", \"s\", \"of\", [[\"q\", [\"n\"]],]],");
    try expectHas(text, "[\"Jar\", \"c\", \"nest\", [[\"q\", [\"q\", [\"n\"]]],[\"r\", [\"n\"]],]],");
    try expectHas(text, "[\"Jar\", \"a\", \"depth\", [[\"n\"]]],");
    try expectHas(text, "[\"Jar\", \"c\", \"later\", [[\"b\"],[\"n\"],]],");
    try expectHas(text, "[\"Jar\", \"a\", \"angle\", [[\"n\"]]],");
    for ([_][]const u8{ "\"turn\"", "\"width\"", "\"next\"" }) |none| try testing.expect(std.mem.indexOf(u8, text, none) == null);
}
