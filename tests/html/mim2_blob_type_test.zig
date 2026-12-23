//! The Blob that a Request's or a Response's blob() makes has the MIME type
//! Fetch extracts from the headers, serialized, as its type, whatever the body
//! is (GitHub #481) - and a Blob gives the type it has back to a header, byte for
//! byte.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

/// Run `steps`, the body of an async function with `same(actual, expected, what)`,
/// to its end, in a page of its own on a thread of its own.
fn runSteps(comptime steps: []const u8) !void {
    const Run = struct {
        fn run(failure: *?anyerror) void {
            check() catch |err| {
                failure.* = err;
            };
        }

        fn check() !void {
            const allocator = testing.allocator;
            const browser = try Browser.init(allocator, .{ .snapshot_path = "" });
            defer browser.deinit();
            const context = browser.current_context orelse return error.NoContext;
            const started = try browser.evaluateScript(
                \\globalThis.answer = "pending";
                \\(async () => {
                \\  const same = (actual, expected, what) => {
                \\    if (actual !== expected) throw new Error(`${what}: ${JSON.stringify(actual)}, not ${JSON.stringify(expected)}`);
                \\  };
            ++ "\n" ++ steps ++ "\n" ++
                \\})().then(() => { answer = "pass"; }, error => { answer = String(error); });
            );
            started.release();
            const waiting: give_up.Deadline = .default();
            while (waiting.on("answer")) {
                const answer = try context.evaluateScriptToString("answer", allocator);
                defer allocator.free(answer);
                if (!std.mem.eql(u8, answer, "pending")) return testing.expectEqualStrings("pass", answer);
                _ = try browser.runEventLoopBlocking(1);
            }
            return error.PromiseDidNotSettle;
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

test "blob() gives the MIME type Fetch extracts from the headers, serialized, whatever the body is" {
    try runSteps(
        \\const bodies = {
        \\  text: () => "x",
        \\  "no bytes": () => "",
        \\  "no body": () => null,
        \\  "a stream": () => new ReadableStream({ start(controller) { controller.enqueue(new Uint8Array([120])); controller.close(); } }),
        \\};
        \\const types = [
        \\  // Type, subtype and names in lower case, a value as it is.
        \\  ["TEXT/HTML; CHARSET=GBK", "text/html;charset=GBK"],
        \\  ["multipart/form-data; boundary=AaB03x", "multipart/form-data;boundary=AaB03x"],
        \\  // Of two parameters of one name, the first.
        \\  ["Text/Plain; A=First;A=Second", "text/plain;a=First"],
        \\  ["text/plain;a=\"x y\"", "text/plain;a=\"x y\""],
        \\  // Of several values, the last that is a MIME type, with the charset of an earlier one of its essence.
        \\  ["text/html;charset=gbk, text/html;x=y", "text/html;x=y;charset=gbk"],
        \\  ["text/html, garbage, */*", "text/html"],
        \\  ["x/x;a=\u00ff", "x/x;a=\"\u00ff\""],
        \\  ["garbage", ""],
        \\  ["", ""],
        \\];
        \\for (const kind of ["Request", "Response"]) {
        \\  for (const [name, body] of Object.entries(bodies)) {
        \\    for (const [type, expected] of types) {
        \\      const headers = { "Content-Type": type };
        \\      const object = kind === "Request" ? new Request("https://str652.test/", { method: "POST", body: body(), duplex: "half", headers }) : new Response(body(), { headers });
        \\      same((await object.blob()).type, expected, `${kind}, ${name}, ${JSON.stringify(type)}`);
        \\    }
        \\  }
        \\}
    );
}

test "a form that was kept as a Blob is read again, in whatever case its boundary is" {
    try runSteps(
        \\const form = new FormData();
        \\form.append("name", "value");
        \\const kept = await new Response(form).blob();
        \\same((await new Response(kept).formData()).get("name"), "value", "a form of Crane's own");
        \\const text = "--AaB03x\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nvalue\r\n--AaB03x--\r\n";
        \\const sent = await new Response(text, { headers: { "Content-Type": "multipart/form-data; boundary=AaB03x" } }).blob();
        \\same((await new Response(sent).formData()).get("name"), "value", "a boundary in capitals");
    );
}

test "a Blob's type is the same bytes again in a header" {
    try runSteps(
        \\const type = "x/x;a=\"\u00ff\"";
        \\const blob = await new Response("x", { headers: { "Content-Type": type } }).blob();
        \\same(new Response(blob).headers.get("Content-Type"), type, "a Response's");
        \\same(new Request("https://str652.test/", { method: "POST", body: blob }).headers.get("Content-Type"), type, "a Request's");
        \\const url = URL.createObjectURL(blob);
        \\same((await fetch(url)).headers.get("Content-Type"), type, "a blob: URL's");
        \\URL.revokeObjectURL(url);
        \\const form = new FormData();
        \\form.append("file", blob);
        \\const bytes = new Uint8Array(await new Response(form).arrayBuffer());
        \\same([bytes.indexOf(0xff) > 0, bytes.includes(0xc3)].join(), "true,false", "a form's part");
    );
}
