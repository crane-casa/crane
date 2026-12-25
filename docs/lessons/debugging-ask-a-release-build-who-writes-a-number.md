# Debugging: Ask a release build who writes a number

**Date**: 2026-12-25
**Lesson**: A frozen release console has its line tables, so a debugger can stop at the source line that writes a number, while a recorded page loads, and print who came; no probe has to be built, and no writer has to be guessed.

**Why**: A number that many places move tells whoever compares it that something is another now, and not what. Reading the code gives a list of writers, and each looks like the one. A build that prints the writer takes half an hour, so one is tempted to name the likeliest and to write its fix.

**What Happened**: Four layouts of the whole page were left at the end of a recorded load of rottentomatoes.com (GitHub #1319). A probe had said which of the layout's inputs had moved, by two each time: `Navigables.layout_inputs`, of which the moves for frames were left out already. From the code I took frames that load their documents from a server for the cause, wrote the fix and a commit message that said so, and a red test for it. The test's steps with frames passed before the fix; only a step that I had added for completeness, a window that is opened, failed. The page opens no window.

Three loads of the record under `lldb`, a minute each, had the answer. The first stopped at the line that moves the number and printed the callers: all were `setActiveWindow`. The second stopped at the line that counts the moves for frames as well, and showed which of the first had none after them: four pairs, each from the end of a `javascript:` URL. The third printed the frame's fields there: no parent. The site's script puts a frame in a frame whose script takes both out of the page, and its text still comes as a document.

**Fix**: The process has to let a debugger in, where `ptrace` is limited to descendants (`/proc/sys/kernel/yama/ptrace_scope` is 1). It says so itself, before it becomes the console:

```python
ctypes.CDLL(None).prctl(ctypes.c_int(0x59616d61), ctypes.c_ulong(2 ** 64 - 1), 0, 0, 0)  # PR_SET_PTRACER, any
os.execv(sys.argv[1], sys.argv[1:])
```

Then, attached to the page's process before the page is opened:

```
lldb --batch -p <pid> -o 'breakpoint set -f browsing_context.zig -l 855 -G true -C "bt 16"' -o continue
```

`-G true` goes on after each stop. Zig's inlined copies of the line are found too, and `frame variable a->b->c` in place of `bt` prints fields of what is still in a register. A few hundred stops do not change what a page does.

**Takeaway**: **Before you name the writer of a number, stop at the line that writes it and read who came. And look at which step of a new red test failed: the ones that passed say what the cause is not.**
