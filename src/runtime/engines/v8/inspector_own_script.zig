//! What V8's inspector says of the binding's own script (kept_answers.zig), taken out of a message before its client reads it.
//!
//! The debugger and coverage pass over a script of an embedder's extension by themselves. Three answers do not: the frames of a CPU profile and of a sampling heap
//! profile name the script, and `[[FunctionLocation]]` of its function says where in it that stands. A client would ask for the source of a script that it was
//! never told of. Here a frame of it becomes what the frame of a native function is - no script and no address, "scriptId":"0" - and the location goes, as a
//! native function has none (GitHub #2114).
const std = @import("std");

/// What V8 calls the script (v8_wrapper.cpp `kKeptAnswersName`).
pub const name = "crane/kept-answers";

const location = "{\"name\":\"[[FunctionLocation]]\",\"value\":{\"type\":\"object\",\"subtype\":\"internal#location\",\"value\":{";
const location_end = "},\"description\":\"Object\"}}";
const address = ",\"url\":\"" ++ name ++ "\",\"lineNumber\":";
const native = "\"scriptId\":\"0\",\"url\":\"\",\"lineNumber\":-1,\"columnNumber\":-1";

/// `text`, a message as inspector_json.zig writes it, without the script `id`. (Its quotes are in no text that a page made: those are escaped.)
pub fn hide(text: *std.ArrayList(u8), id: i32) void {
    var buffer: [32]u8 = undefined;
    const script = std.fmt.bufPrint(&buffer, "\"scriptId\":\"{d}\"", .{id}) catch return;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text.items, from, script)) |at| {
        const after = at + script.len;
        from = after;
        const rest = text.items[after..];
        if (std.mem.startsWith(u8, rest, address)) {
            // `address`, a line, `,"columnNumber":` and a column, which ends its object.
            const length = std.mem.indexOfScalar(u8, rest, '}') orelse continue;
            text.replaceRangeAssumeCapacity(at, script.len + length, native);
            from = at + native.len;
        } else if (std.mem.endsWith(u8, text.items[0..at], location)) {
            const length = std.mem.indexOf(u8, rest, location_end) orelse continue;
            var start = at - location.len;
            var end = after + length + location_end.len;
            // One of a list: a comma goes with it.
            if (end < text.items.len and text.items[end] == ',') end += 1 else if (text.items[start - 1] == ',') start -= 1;
            text.replaceRangeAssumeCapacity(start, end - start, "");
            from = start;
        }
    }
}
