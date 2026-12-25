//! A large classic script's text, parsed by a thread of the engine's from the moment it is there until the script runs (GitHub #1369).
//!
//! HTML has "fetch a classic script" end with "create a classic script", whose ParseScript is the largest part of what most scripts cost before they do
//! anything. Nothing sees when it happens: a parse error is told when the script runs. So the page's thread hands the text over as soon as the response's body
//! is there, goes on with its other work, and finishes the script in no time when its turn comes (engine.ScriptSource.parsed). 42 scripts of 5.9 MB, those of a
//! recorded page: 653 M instructions of the page's thread when it parses them itself, 5 M when another thread does.
//!
//! The browsers: Blink has V8 parse a script while its bytes come in, whatever its size, and tells nobody that the script is loaded before the parse is over
//! (bindings/core/v8/script_streamer.cc, ResourceScriptStreamer::StreamingComplete). Gecko has a helper thread parse a script of 5,000 characters or more once
//! it is there, and has it ready when that is done; a script that is shorter it parses when it runs (dom/script/ScriptLoader.cpp,
//! AttemptOffThreadScriptCompile and ProcessOffThreadRequest). WebKit parses on the page's thread. Crane does as Gecko does: the whole text goes over at once,
//! since most responses are there within a few milliseconds of their first byte, and the element is marked as ready when the parse has stopped.
//!
//! A script that a parser waits for is not handed over: it is needed at once, and the parse and two turns of the loop would stand between
//! (script_execution.zig `isAwaitedByParser`).
//!
//! What it costs: V8 keeps a copy of the text for as long as it parses, and the text is needed after that, where V8 has found an error or where the script is
//! made: twice the text while a parse runs, once until the script has run, nothing then (`script_element.State.takeSource`).
const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");

/// A shorter text is parsed where it runs: a thread made for it, and the turn of the loop that its end takes, are not worth 2 M instructions.
pub const shortest: usize = 30 * 1024;

pub const Parse = struct {
    agent: *engine.Agent,
    stream: *engine.ScriptStream,

    /// Another thread's parse of `text`, all of it, for a script that will run in a realm of `realm`'s agent; `ended` hears of its end. Null: the script is
    /// parsed where it runs, as it is short, the engine has no such parse, or four of them run in the process already.
    pub fn begin(realm: runtime.Context, text: []const u8, ended: engine.ScriptStreamEnded) ?Parse {
        if (text.len < shortest) return null;
        const agent = realm.agent orelse return null;
        const stream = engine.scriptStreamBegin(agent, ended) catch return null;
        const parse: Parse = .{ .agent = agent, .stream = stream };
        engine.scriptStreamPush(stream, text) catch {
            parse.release();
            return null;
        };
        engine.scriptStreamEnd(stream);
        return parse;
    }

    /// Its script has run, or will not: a parse that still runs is ended.
    pub fn release(self: Parse) void {
        engine.scriptStreamRelease(self.agent, self.stream);
    }
};
