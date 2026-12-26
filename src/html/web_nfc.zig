//! Web NFC's messages and records (specs/w3c/web-nfc.md, "Data Representation", "Writing content" and "Parsing content"; GitHub #223): what a page gives is made
//! into the records that would be written on a tag, which refuses what no tag could have, and the bytes of the records in a record are read back.
//!
//! No adapter reads or writes a tag here, and NDEFReader has none of its three methods for that. The records are plain data all the same: an app makes them, and
//! passes them on to what has an adapter.
//!
//! Chrome for Android is the one browser with Web NFC (third_party/blink/renderer/modules/nfc/ndef_record.cc). Where the text and web-platform-tests' web-nfc
//! differ, which Chrome passes, this is as the tests are, and says so.

const std = @import("std");
const dom = @import("dom");
const dictionaries = @import("dictionaries");
const engine = @import("engine");
const interfaces = @import("interfaces");
const mimesniff = @import("mimesniff");
const runtime = @import("runtime");
const url = @import("url");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const NDEFMessageInit = dictionaries.NDEFMessageInit;
const NDEFRecordInit = dictionaries.NDEFRecordInit;
const text = runtime.exception_text;

/// What the attributes of an NDEFRecord return.
const Attributes = struct {
    recordType: runtime.USVString,
    mediaType: ?runtime.USVString,
    id: ?runtime.USVString,
    encoding: ?runtime.USVString,
    lang: ?runtime.USVString,
    /// A DataView.
    data: ?runtime.JSValue,
};
pub const RecordState = dom.dictionary_event.DictionaryObject(interfaces.NDEFRecord, Attributes);
/// What NDEFMessage's one attribute returns: a frozen array of its records.
const Records = struct { records: runtime.JSValue };
pub const MessageState = dom.dictionary_event.DictionaryObject(interfaces.NDEFMessage, Records);

/// The constructor steps of NDEFRecord.
pub fn initializeRecord(record: *Instance, given: NDEFRecordInit) !void {
    var arena: std.heap.ArenaAllocator = .init(record.ctx.allocator);
    defer arena.deinit();
    var maker: Maker = .{ .realm = record.ctx, .arena = arena.allocator() };
    defer maker.end();
    // 1. "The result of running create NDEF record given recordInit, "", and 0." 2. "Run initialize an NDEFRecord".
    try keepIn(record, try maker.shown(given, try maker.record(given, .none, 0)));
}

/// The constructor steps of NDEFMessage.
pub fn initializeMessage(message: *Instance, given: NDEFMessageInit) !void {
    var arena: std.heap.ArenaAllocator = .init(message.ctx.allocator);
    defer arena.deinit();
    var maker: Maker = .{ .realm = message.ctx, .arena = arena.allocator() };
    defer maker.end();
    // "Create NDEFRecord objects": 1. "the result of running create NDEF message given messageInit, "", and 0."
    const output = try maker.message(given, .none, 0);
    // 2-3. A new NDEFRecord for each.
    const records = try arena.allocator().alloc(Record, output.len);
    for (given.records, output, records) |one, ndef, *record| record.* = try maker.shown(one, ndef);
    const array = try maker.objects(records, .frozen);
    defer array.release();
    try MessageState.keep(message, Records{ .records = array.value });
}

/// "Convert NDEFRecord.data bytes": the records that the data of `record` is made of, OWNED by the caller; null where it is no NDEF message.
pub fn recordsIn(record: *Instance) !?runtime.JSValue {
    const allocator = record.ctx.allocator;
    const kind = try RecordState.get(record, .recordType);
    defer if (kind.len > 0) allocator.free(kind);
    // 3-5. The text has a local type refused with the rest, and the tests have its records: "Only smart-poster, external type and local type records could have
    // embedded records".
    const context: Context = if (std.mem.eql(u8, kind, "smart-poster")) .smart_poster else if (std.mem.startsWith(u8, kind, ":") or try isExternalType(allocator, kind))
        .external
    else
        return text.fail(error.NotSupportedError, "A record of this type has no records in it.");
    // 1. "The value of record's data attribute": what a page has made of it since.
    const view = (try RecordState.get(record, .data)) orelse return null;
    const held: engine.Owned = .{ .value = view };
    defer held.release();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const bytes = (try engine.getCopyOfBufferSourceBytes(record.ctx, view, arena.allocator())) orelse return null;
    var maker: Maker = .{ .realm = record.ctx, .arena = arena.allocator() };
    defer maker.end();
    const records = (try maker.parse(bytes, context)) orelse return null;
    return (try maker.objects(records, .sequence)).take();
}

/// A record as script has it. The strings and the bytes are of the maker's arena, or a constant's.
const Record = struct {
    record_type: []const u8,
    media_type: ?[]const u8 = null,
    id: ?[]const u8 = null,
    encoding: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    data: ?[]const u8 = null,
};

/// `record` is what the attributes of `object` return from now on.
fn keepIn(object: *Instance, record: Record) !void {
    const realm = object.ctx;
    const view: ?engine.Owned = if (record.data) |bytes| view: {
        const buffer = try engine.createArrayBuffer(realm, bytes);
        defer buffer.release();
        break :view try engine.createArrayBufferView(realm, .data_view, buffer.value, 0, bytes.len);
    } else null;
    defer if (view) |made| made.release();
    try RecordState.keep(object, Attributes{
        .recordType = record.record_type,
        .mediaType = record.media_type,
        .id = record.id,
        .encoding = record.encoding,
        .lang = record.lang,
        .data = if (view) |made| made.value else null,
    });
}

/// A record as it is on a tag: its header's TNF, and the fields TYPE, ID and PAYLOAD.
const Ndef = struct {
    tnf: Tnf,
    type: []const u8 = "",
    id: ?[]const u8 = null,
    payload: []const u8 = "",
    /// The string or the bytes that it was made of, which script has as its data; null where that is the payload.
    given: ?[]const u8 = null,

    const Tnf = enum(u3) { empty = 0, well_known = 1, mime = 2, absolute_url = 3, external = 4, unknown = 5, unchanged = 6, reserved = 7 };

    fn isWellKnown(self: *const Ndef, name: []const u8) bool {
        return self.tnf == .well_known and std.mem.eql(u8, self.type, name);
    }
};

/// What a record is in: nothing, or the payload of a record of that kind.
const Context = enum { none, smart_poster, external, local };

/// The data of a record, by the types that the algorithms tell apart.
const Data = union(enum) {
    string: []const u8,
    bytes: []const u8,
    message: NDEFMessageInit,
    /// Absent, or a value of none of these types.
    other,
};

const Maker = struct {
    realm: runtime.Context,
    arena: Allocator,
    /// The messages in the records, whose values are held until the last of them is read.
    converted: std.ArrayList(engine.Converted(NDEFMessageInit)) = .empty,

    fn end(self: *Maker) void {
        for (self.converted.items) |one| one.release(self.arena);
    }

    /// "Create NDEF message" for an NDEFMessageInit.
    fn message(self: *Maker, source: NDEFMessageInit, context: Context, depth: u16) anyerror![]Ndef {
        // 2. "If source's records is empty, throw a TypeError. Increment recordsDepth by one. If recordsDepth > 32, throw a TypeError."
        if (source.records.len == 0) return text.fail(error.TypeError, "An NDEF message has at least one record.");
        if (depth == 32) return text.fail(error.TypeError, "There are more than 32 NDEF messages in one another.");
        // 4.
        const output = try self.arena.alloc(Ndef, source.records.len);
        for (source.records, output) |given, *ndef| ndef.* = try self.record(given, context, depth + 1);
        // 5. "Check created records".
        if (context == .smart_poster) try checkPoster(output);
        return output;
    }

    /// "Create NDEF record".
    fn record(self: *Maker, given: NDEFRecordInit, context: Context, depth: u16) anyerror!Ndef {
        const kind = std.meta.stringToEnum(Kind, given.recordType);
        if (kind == null) try self.checkName(given.recordType, context);
        if (given.mediaType != null and kind != .mime) return text.fail(error.TypeError, "A record has a mediaType only where its recordType is 'mime'.");
        const data = try self.dataOf(given);
        var ndef = if (kind) |known| try self.standardRecord(known, given, data, context, depth) else try self.namedRecord(given, data, context, depth);
        ndef.given = switch (data) {
            .string, .bytes => |bytes| bytes,
            .message, .other => null,
        };
        return ndef;
    }

    fn standardRecord(self: *Maker, kind: Kind, given: NDEFRecordInit, data: Data, context: Context, depth: u16) !Ndef {
        switch (kind) {
            // "Map empty record to NDEF".
            .empty => {
                if (given.id != null) return text.fail(error.TypeError, "An empty record has no id.");
                return .{ .tnf = .empty };
            },
            .text => return self.textRecord(given, data),
            // "Map a URL to NDEF". The payload is a byte for how the URL begins, and the rest of it.
            .url => {
                const serialized = try self.serializedUrl(try self.stringOf(data));
                const prefix = prefixOf(serialized);
                return .{ .tnf = .well_known, .type = "U", .id = given.id, .payload = try std.mem.concat(self.arena, u8, &.{ &.{prefix}, serialized[prefixes[prefix].len..] }) };
            },
            // "Map binary data to NDEF".
            .mime => return .{ .tnf = .mime, .type = try self.mimeType(given.mediaType), .id = given.id, .payload = try bytesOf(data) },
            // "Map smart poster to NDEF".
            .@"smart-poster" => {
                if (data != .message) return text.fail(error.TypeError, "The data of a smart poster is an NDEFMessageInit.");
                return .{ .tnf = .well_known, .type = "Sp", .id = given.id, .payload = try self.encoded(try self.message(data.message, .smart_poster, depth)) };
            },
            // "Map absolute-URL to NDEF". It has no payload: its type is the URL.
            .@"absolute-url" => {
                if (context == .smart_poster) return text.fail(error.TypeError, "A smart poster has no record of an absolute URL.");
                const string = try self.stringOf(data);
                _ = try self.serializedUrl(string);
                return .{ .tnf = .absolute_url, .type = string, .id = given.id };
            },
            // The text has this type in its tables and in what it parses, and forgets it here; the tests have it.
            .unknown => return .{ .tnf = .unknown, .id = given.id, .payload = try bytesOf(data) },
        }
    }

    const Kind = enum { empty, text, url, mime, @"smart-poster", @"absolute-url", unknown };

    /// "Create NDEF record" step 3, "Otherwise": a local type, `:act`, or an external one, `example.com:act`.
    fn checkName(self: *Maker, name: []const u8, context: Context) !void {
        if (std.mem.startsWith(u8, name, ":")) {
            if (context == .none) return text.failWith(error.TypeError, "{f} is the type of a record that is in another one.", .{text.quoted(name)});
            if (!isLocalType(name[1..])) return text.failWith(error.TypeError, "{f} is not a valid local type.", .{text.quoted(name)});
        } else if (!try isExternalType(self.arena, name)) return text.failWith(error.TypeError, "{f} is not a valid record type.", .{text.quoted(name)});
    }

    fn namedRecord(self: *Maker, given: NDEFRecordInit, data: Data, context: Context, depth: u16) !Ndef {
        const name = given.recordType;
        const is_local = std.mem.startsWith(u8, name, ":");
        var ndef: Ndef = .{ .tnf = if (is_local) .well_known else .external, .type = name[1..], .id = given.id };
        if (!is_local) {
            // "Map external data to NDEF": the domain as it is written in ASCII.
            const colon = std.mem.indexOfScalar(u8, name, ':').?;
            const domain = try url.idna.domainToASCII(self.arena, name[0..colon], false);
            ndef.type = try std.mem.concat(self.arena, u8, &.{ domain, name[colon..] });
            if (ndef.type.len > 255) return text.fail(error.TypeError, "An external type is no longer than 255 bytes.");
        }
        switch (data) {
            .bytes => |bytes| ndef.payload = bytes,
            .message => |inner| ndef.payload = try self.encoded(try self.message(inner, if (is_local) .local else .external, depth)),
            .string, .other => return text.failWith(error.TypeError, "The data of a record of the type {f} is a BufferSource or an NDEFMessageInit.", .{text.quoted(name)}),
        }
        // "Map local type to NDEF" steps 6 and 7: how large a file is, in four bytes, and what is to be done with it, in one.
        if (context == .smart_poster) {
            if (ndef.isWellKnown("s") and (data != .bytes or ndef.payload.len != 4)) return text.fail(error.TypeError, "The data of the size record ':s' is of four bytes.");
            if (ndef.isWellKnown("act") and (data != .bytes or ndef.payload.len != 1)) return text.fail(error.TypeError, "The data of the action record ':act' is of one byte.");
        }
        return ndef;
    }

    /// "Map text to NDEF": a byte for the encoding and for how long the language is, the language, the text.
    fn textRecord(self: *Maker, given: NDEFRecordInit, data: Data) !Ndef {
        const encoding = given.encoding orelse "utf-8";
        const bytes = switch (data) {
            .string => |string| if (std.mem.eql(u8, encoding, "utf-8")) string else return text.fail(error.TypeError, "A text that is a string is of the encoding 'utf-8'."),
            .bytes => |bytes| if (std.meta.stringToEnum(enum { @"utf-8", @"utf-16", @"utf-16le", @"utf-16be" }, encoding) != null)
                bytes
            else
                return text.failWith(error.TypeError, "{f} is no encoding of a text record.", .{text.quoted(encoding)}),
            .message, .other => return text.fail(error.TypeError, "The data of a text record is a string or a BufferSource."),
        };
        const language = try self.languageOf(given);
        if (language.len > 63) return text.fail(error.SyntaxError, "The language of a text record is no longer than 63 bytes.");
        const header: u8 = @as(u8, if (std.mem.eql(u8, encoding, "utf-8")) 0 else 0x80) | @as(u8, @intCast(language.len));
        return .{ .tnf = .well_known, .type = "T", .id = given.id, .payload = try std.mem.concat(self.arena, u8, &.{ &.{header}, language, bytes }) };
    }

    /// The language that a text record says that it is in: its own, or "the document element's lang attribute", or else "en".
    fn languageOf(self: *Maker, given: NDEFRecordInit) ![]const u8 {
        if (given.lang) |language| return language;
        const document = dom.animations.registry.documentOfRealm(self.realm) orelse return "en";
        const root = (try interfaces.Document.get_documentElement(document)) orelse return "en";
        const language = (try interfaces.Element.call_getAttribute(root, .initInterned("lang"))) orelse return "en";
        return if (language.len() == 0) "en" else self.arena.dupe(u8, language.asSlice());
    }

    /// The MIME type `given`, serialized; that of any bytes where it is none.
    fn mimeType(self: *Maker, given: ?[]const u8) ![]const u8 {
        const parsed = (try mimesniff.parseMimeType(self.arena, given orelse "")) orelse return "application/octet-stream";
        return mimesniff.serializeMimeTypeToBytes(self.arena, parsed);
    }

    fn serializedUrl(self: *Maker, string: []const u8) ![]const u8 {
        return dom.encoding_parse.encodingParseAndSerializeUtf8(self.arena, string, null) catch |err| switch (err) {
            error.SyntaxError => text.failWith(error.SyntaxError, "{f} is not a valid URL.", .{text.quoted(string)}),
            error.OutOfMemory => error.OutOfMemory,
        };
    }

    fn dataOf(self: *Maker, given: NDEFRecordInit) !Data {
        const value = given.data orelse return .other;
        switch (engine.typeOf(self.realm, value)) {
            .string => return .{ .string = try engine.convertToUSVString(self.realm, value, self.arena) },
            .object => {
                if (try engine.getCopyOfBufferSourceBytes(self.realm, value, self.arena)) |bytes| return .{ .bytes = bytes };
                try self.converted.ensureUnusedCapacity(self.arena, 1);
                const converted = try engine.convertFromJS(NDEFMessageInit, self.realm, value, self.arena);
                self.converted.appendAssumeCapacity(converted);
                return .{ .message = converted.value };
            },
            else => return .other,
        }
    }

    fn stringOf(_: *Maker, data: Data) ![]const u8 {
        return if (data == .string) data.string else text.fail(error.TypeError, "The data of a record of a URL is a string.");
    }

    /// "Initialize an NDEFRecord": what script has of the record that `given` made `ndef` of.
    fn shown(self: *Maker, given: NDEFRecordInit, ndef: Ndef) !Record {
        const kind = std.meta.stringToEnum(Kind, given.recordType);
        // 2-6.
        var out: Record = .{ .record_type = given.recordType, .id = given.id };
        if (kind == .mime) out.media_type = ndef.type;
        if (kind == .text) {
            out.encoding = given.encoding orelse "utf-8";
            out.lang = try self.languageOf(given);
        }
        // 8-11.
        if (kind != .empty) out.data = ndef.given orelse ndef.payload;
        return out;
    }

    /// The bytes of `records` on a tag: the first says that a message begins, the last that it ends.
    fn encoded(self: *Maker, records: []const Ndef) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (records, 0..) |ndef, index| {
            const id = ndef.id orelse "";
            if (ndef.type.len > 255 or id.len > 255) return text.fail(error.TypeError, "The type and the id of a record that is in another one are no longer than 255 bytes.");
            const is_short = ndef.payload.len < 256;
            try out.append(self.arena, @bitCast(Header{ .tnf = ndef.tnf, .has_id = ndef.id != null, .is_short = is_short, .ends = index + 1 == records.len, .begins = index == 0 }));
            try out.append(self.arena, @intCast(ndef.type.len));
            if (is_short) try out.append(self.arena, @intCast(ndef.payload.len)) else {
                var length: [4]u8 = undefined;
                std.mem.writeInt(u32, &length, std.math.cast(u32, ndef.payload.len) orelse return error.TypeError, .big);
                try out.appendSlice(self.arena, &length);
            }
            if (ndef.id != null) try out.append(self.arena, @intCast(id.len));
            for ([_][]const u8{ ndef.type, id, ndef.payload }) |field| try out.appendSlice(self.arena, field);
        }
        return out.items;
    }

    const Header = packed struct(u8) { tnf: Ndef.Tnf, has_id: bool, is_short: bool, is_chunk: bool = false, ends: bool, begins: bool };

    /// "Parse records from bytes": null where they are no NDEF message.
    fn parse(self: *Maker, bytes: []const u8, context: Context) !?[]Record {
        // 1-3.
        var records: std.ArrayList(Record) = .empty;
        var known: std.ArrayList(Ndef) = .empty;
        var reader: Reader = .{ .bytes = bytes };
        while (reader.at < bytes.len) {
            // 3.1-3.8. "As chunked records are not allowed as sub records, the CF field is ignored."
            if (bytes.len - reader.at < 3) return null;
            const header: Header = @bitCast((reader.take(1) orelse return null)[0]);
            if (reader.at == 1 and !header.begins) return null;
            const type_length = (reader.take(1) orelse return null)[0];
            const payload_length: usize = if (header.is_short) (reader.take(1) orelse return null)[0] else std.mem.readInt(u32, (reader.take(4) orelse return null)[0..4], .big);
            const id_length: usize = if (header.has_id) (reader.take(1) orelse return null)[0] else 0;
            // 3.9-3.11.
            const kind = reader.take(type_length) orelse return null;
            const id = reader.take(id_length) orelse return null;
            const payload = reader.take(payload_length) orelse return null;
            const ndef: Ndef = .{ .tnf = header.tnf, .type = kind, .id = if (header.has_id) id else null, .payload = payload };
            // 3.12-3.13.
            if (try self.read(ndef, context)) |one| try records.append(self.arena, one);
            try known.append(self.arena, ndef);
            // 3.14.
            if (!header.ends) continue;
            if (context == .smart_poster) try countPoster(known.items);
            break;
        } else if (bytes.len == 0) return null;
        return records.items;
    }

    const Reader = struct {
        bytes: []const u8,
        at: usize = 0,

        fn take(self: *Reader, count: usize) ?[]const u8 {
            if (self.bytes.len - self.at < count) return null;
            defer self.at += count;
            return self.bytes[self.at..][0..count];
        }
    };

    /// "Parse an NDEF record". An id that it has not is null: the text has the empty string there, and the tests have null.
    fn read(self: *Maker, ndef: Ndef, context: Context) !?Record {
        var out: Record = .{ .record_type = "", .id = if (ndef.id) |id| try self.utf8(id) else null, .data = ndef.payload };
        switch (ndef.tnf) {
            .empty => return .{ .record_type = "empty" },
            .well_known => if (std.mem.eql(u8, ndef.type, "T")) {
                out.record_type = "text";
                // "Parse an NDEF text record".
                if (ndef.payload.len == 0) return .{ .record_type = "text", .id = out.id };
                const length: usize = ndef.payload[0] & 0x3F;
                if (ndef.payload.len < 1 + length) return text.fail(error.TypeError, "A text record ends within its language.");
                out.lang = try self.utf8(ndef.payload[1..][0..length]);
                out.encoding = if (ndef.payload[0] & 0x80 == 0) "utf-8" else "utf-16be";
                out.data = ndef.payload[1 + length ..];
            } else if (std.mem.eql(u8, ndef.type, "U")) {
                out.record_type = "url";
                // "Parse an NDEF URL record".
                if (ndef.payload.len == 0) return .{ .record_type = "url", .id = out.id };
                if (ndef.payload[0] < prefixes.len) out.data = try std.mem.concat(self.arena, u8, &.{ prefixes[ndef.payload[0]], ndef.payload[1..] });
            } else if (std.mem.eql(u8, ndef.type, "Sp")) {
                out.record_type = "smart-poster";
            } else {
                if (!isLocalType(ndef.type)) return text.fail(error.TypeError, "A record is of no type that Web NFC knows.");
                if (context == .smart_poster) {
                    if (ndef.isWellKnown("s") and ndef.payload.len != 4) return text.fail(error.TypeError, "The data of the size record ':s' is of four bytes.");
                    if (ndef.isWellKnown("act") and ndef.payload.len != 1) return text.fail(error.TypeError, "The data of the action record ':act' is of one byte.");
                }
                out.record_type = try std.mem.concat(self.arena, u8, &.{ ":", ndef.type });
            },
            .mime => {
                out.record_type = "mime";
                out.media_type = try self.mimeType(ndef.type);
            },
            .absolute_url => {
                out.record_type = "absolute-url";
                out.data = ndef.type;
            },
            .external => {
                // "Parse an NDEF external type record": null for one that is no external type.
                if (!try isExternalType(self.arena, ndef.type)) return null;
                const colon = std.mem.indexOfScalar(u8, ndef.type, ':').?;
                const domain = url.idna.domainToUnicode(self.arena, ndef.type[0..colon], false) catch |err| return if (err == error.OutOfMemory) err else null;
                out.record_type = try std.mem.concat(self.arena, u8, &.{ domain, ndef.type[colon..] });
            },
            .unknown => out.record_type = "unknown",
            .unchanged, .reserved => return text.fail(error.TypeError, "A record is of no type that Web NFC knows."),
        }
        return out;
    }

    fn utf8(self: *Maker, bytes: []const u8) ![]const u8 {
        return if (std.unicode.utf8ValidateSlice(bytes)) bytes else std.fmt.allocPrint(self.arena, "{f}", .{std.unicode.fmtUtf8(bytes)});
    }

    /// An NDEFRecord for each of `records`, in an array of the realm: OWNED.
    fn objects(self: *Maker, records: []const Record, comptime what: enum { frozen, sequence }) !engine.Owned {
        const made = try self.arena.alloc(dom.same_object.Link, records.len);
        const values = try self.arena.alloc(runtime.JSValue, records.len);
        var count: usize = 0;
        // (One that has a wrapper is the collector's.)
        errdefer for (made[0..count]) |link| link.instance.releaseIfUnwrapped(link.generation);
        for (records, made, values) |one, *link, *value| {
            const object = try interfaces.NDEFRecord.init(self.realm.allocator, self.realm);
            link.* = .to(object);
            count += 1;
            try keepIn(object, one);
            value.* = .fromInstance(object);
        }
        return if (what == .frozen) engine.createFrozenArray(self.realm, values) else engine.createSequenceOfValues(self.realm, values);
    }
};

fn bytesOf(data: Data) ![]const u8 {
    return if (data == .bytes) data.bytes else text.fail(error.TypeError, "The data of a record of this type is a BufferSource.");
}

/// "Check created records": a smart poster has its URL first.
fn checkPoster(records: []Ndef) !void {
    try countPoster(records);
    for (records, 0..) |ndef, index| if (ndef.isWellKnown("U")) {
        std.mem.copyBackwards(Ndef, records[1 .. index + 1], records[0..index]);
        records[0] = ndef;
        return;
    };
}

/// "If records does not contain exactly one URI record, or if it contains more than one type record, size record or action record, throw a TypeError."
fn countPoster(records: []const Ndef) !void {
    var counts: [4]usize = @splat(0);
    for (records) |*ndef| for ([_][]const u8{ "U", "t", "s", "act" }, &counts) |name, *count| {
        if (ndef.isWellKnown(name)) count.* += 1;
    };
    if (counts[0] != 1) return text.fail(error.TypeError, "A smart poster has one record of a URL.");
    if (counts[1] > 1 or counts[2] > 1 or counts[3] > 1) return text.fail(error.TypeError, "A smart poster has one record of its type, its size and its action at most.");
}

/// "Validate local type", of what is behind the colon: "If localTypeName does not start with a lowercase character or a number, return false", and ASCII, as the
/// tests have it. (Step 4 would refuse each that is of the type of another in its message, itself among them; the tests have none of that.)
fn isLocalType(name: []const u8) bool {
    if (name.len == 0 or name.len > 255) return false;
    if (!std.ascii.isLower(name[0]) and !std.ascii.isDigit(name[0])) return false;
    for (name) |byte| if (!std.ascii.isAscii(byte)) return false;
    return true;
}

/// "Validate external type": a domain, a colon, and a name of the letters that it may have. The domain is one that the parser of URLs takes: the text has it be a
/// valid domain string too, whose labels are of 63 letters at most, and the tests have one of 251.
fn isExternalType(allocator: Allocator, name: []const u8) !bool {
    const colon = std.mem.indexOfScalar(u8, name, ':') orelse return false;
    if (colon == 0 or colon + 1 == name.len) return false;
    for (name[colon + 1 ..]) |byte| if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "$'()*+,-.;=@_", byte) == null) return false;
    const domain = url.idna.domainToASCII(allocator, name[0..colon], false) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else false;
    allocator.free(domain);
    return true;
}

/// The NFC Forum's URI Record Type Definition 3.2.2, table 3: what the first byte of a URL's payload stands for.
const prefixes = [_][]const u8{
    "",             "http://www.",  "https://www.", "http://",    "https://",    "tel:",    "mailto:",     "ftp://anonymous:anonymous@",
    "ftp://ftp.",   "ftps://",      "sftp://",      "smb://",     "nfs://",      "ftp://",  "dav://",      "news:",
    "telnet://",    "imap:",        "rtsp://",      "urn:",       "pop:",        "sip:",    "sips:",       "tftp:",
    "btspp://",     "btl2cap://",   "btgoep://",    "tcpobex://", "irdaobex://", "file://", "urn:epc:id:", "urn:epc:tag:",
    "urn:epc:pat:", "urn:epc:raw:", "urn:epc:",     "urn:nfc:",
};

/// The number of the longest that `serialized` begins with.
fn prefixOf(serialized: []const u8) u8 {
    var best: u8 = 0;
    for (prefixes, 0..) |prefix, number| if (prefix.len > prefixes[best].len and std.mem.startsWith(u8, serialized, prefix)) {
        best = @intCast(number);
    };
    return best;
}

test "the type of a record that is no standard one is a domain with a name, or a name of its own" {
    const allocator = std.testing.allocator;
    for ([_][]const u8{ "example.com:a", "foo.eXamPle.com:bAr*-", "h\xc3\xa5ndv\xc3\xa6rker.dk:abc", "a:$" }) |name| try std.testing.expect(try isExternalType(allocator, name));
    for ([_][]const u8{ "", "xyz", ":xyz", "example.com:", "example.com:x/y", "example.com:hell\xc3\xb6", "a b:c" }) |name| try std.testing.expect(!try isExternalType(allocator, name));
    for ([_][]const u8{ "a", "act", "1b", "xyZ123" }) |name| try std.testing.expect(isLocalType(name));
    for ([_][]const u8{ "", "Xyz", "-xyz", "hell\xc3\xb6", &@as([256]u8, @splat('a')) }) |name| try std.testing.expect(!isLocalType(name));
}

test "a URL begins with the longest of the prefixes that it has" {
    try std.testing.expectEqual(2, prefixOf("https://www.example.com/"));
    try std.testing.expectEqual(4, prefixOf("https://example.com/"));
    try std.testing.expectEqual(30, prefixOf("urn:epc:id:x"));
    try std.testing.expectEqual(0, prefixOf("about:blank"));
}
