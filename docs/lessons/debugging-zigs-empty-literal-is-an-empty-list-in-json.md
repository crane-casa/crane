# Debugging: Zig's empty literal is an empty list in JSON

**Date**: 2026-12-24
**Lesson**: `.{}` handed to `anytype` is an empty tuple, and `std.json` writes a tuple as a list: `[]`. An empty object is a value of a struct type without fields: `const nothing: struct {} = .{};`.

**Why**: Nothing in the source looks wrong. `.{ .a = 1 }` is an object and `.{}` reads like the same with nothing in it. The type is chosen where the literal is made, and with no field to name there is only one left.

**What Happened**: The recorder of the counted profile (GitHub #790) talks to Crane over MCP. It said `"capabilities":[]` and `"params":[]`, and the server refused the first message, as it should. The same session in a Python script had worked, so the new code around it was looked at first: the pipes, the order of the messages, the end of the process.

**Fix**: One named constant for the empty object, and a test that compares the lines that go over the pipe with their text, not the values with themselves (tools/release/training.zig, "a session says JSON-RPC, a message a line").

**Takeaway**: **When a peer refuses a message, print the bytes of the message before you read the code that sends it, and hold the bytes in the test.**
