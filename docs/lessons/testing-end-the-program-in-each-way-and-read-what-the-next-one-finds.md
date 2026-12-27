# Testing: End the program in each way that there is, and read what the next one finds

**Date**: 2026-12-26
**Lesson**: What is written to disk later needs every way out of the program to write it, in every mode that has a loop of its own.

**Why**: localStorage goes to the profile up to five seconds after a change and a cookie up to thirty, so the last of them is written by the end of the program.
A way out that does not lead through that end loses them, and nothing says so: the process is gone, as it should be.

**What Happened**: `crane` had a handler for SIGINT and SIGTERM, and `crane --mcp`, whose main thread serves stdin and stdout instead of waiting, had none (GitHub
#1844). An MCP client closes stdin first, which was right, and sends SIGTERM next, which killed the server with a login's cookie. SIGHUP, a terminal that goes away,
did the same to both. The daemon's end had a test, of how long a busy page holds it; none asked what is there afterwards. A program from outside found it in an hour:
two pages that write to every store and say so to a server, an end drawn from Browser.close, SIGINT, SIGTERM and SIGKILL, and a second start on the same directory
that reads everything back.

**Fix**:
- One object has the end of each mode (`tools/orderly_end.zig`), and each way of asking for it leads there.
- For each mode and each signal the test starts a crane on a directory, has a page write, sends the signal, and has a page of a second crane say what it finds
  (tests/cli/bst598_end_signals_test.zig).
- Compare the exit status with what the parent has to know: 0 says that all is written.

**Takeaway**: **A program has as many ends as its modes times the ways to ask. Write that table down, and for each field ask what the next start finds.**
