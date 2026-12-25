# Testing: A script kept in a Zig multi-line string has no escapes; run it alone first

**Date**: 2026-12-24
**Lesson**: Text in a `\\` string is what it is: a shell script's `\r` is written `\r` there, not `\\r`. A stand-in program that a test starts is run by itself, against something small, before the test is.

**Why**: Zig's multi-line strings process nothing, so an escape doubled out of habit reaches the script as two characters. The
script still runs, and what it does wrong shows somewhere else.

**What Happened**: A test of `perf_bench run` (GitHub #1162) starts a made-up browser, a bash script in a `\\` string that asks the
benchmark's server for its page. Its `printf` had `\\r\\n`, so the request had no end, the server waited for the rest of it, and
the browser hung until the page's time limit of ten minutes, launch after launch. From outside it was a red run that takes long
on a busy host. Fourteen minutes went by before a look at the processes showed one `bash` waiting in `cat`.

**Fix**:
1. Write the script's escapes once. Only the format's own braces are doubled (`{{`, `}}`), where the string is a format.
2. Take the script out of the string and run it once by itself; here a `python3 -m http.server` was enough to see both requests.
3. Give a page of such a test a time limit of its own (`.timeout_s = 20`): a stand-in that hangs then fails, and says so.

**Takeaway**: **A red run that takes longer than its green would is looked at, not waited for; and a stand-in is tried alone before it stands in.**
