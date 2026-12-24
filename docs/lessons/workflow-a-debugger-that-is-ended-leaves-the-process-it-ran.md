# Workflow: A debugger that is ended leaves the process that it ran

**Date**: 2026-12-24
**Lesson**: A script that starts `lldb --batch ... -- crane ...` and ends lldb has not ended crane: the console is detached, gets PID 1 for a parent and stands there for good. End the whole tree of what a script started, and tie it to the script's own end.

**Why**: lldb runs the program under lldb-server, as that one's child and in a process group of its own. TERM or KILL to lldb ends lldb. The server lets go of the program, which goes on. The script's `finally: p.terminate()` is right for a console that it started itself and wrong for one that a debugger started, and nothing says so: the script exits 0.

**What Happened**: On December 22, 2026 a memory script of lane evt657 (`wmem.py`) ran 13 consoles under lldb on linux-2, to see when V8's page pool gives its pages back. Each run ended as it should, by its own account. A day and a half later the integrator found 13 `crane --remote-debugging-port=0` on that host. The first explanation, that the script had failed before the part that ends the console, was plausible and wrong. The script files that lldb had been given stood beside the profile folders and told the true one.

**Fix**: What starts a console on a pool host ends all that it started, however it ends itself:
1. Before it ends the process, it lists the tree below it (`pgrep -P <pid>`, for each child in turn), ends the first one, and then each of the list by its number.
2. It does so from an exit handler, and turns TERM, HUP and INT into an ordinary exit, so that a dropped connection runs the handler too.
3. For KILL, which no handler sees, a small shell in a session of its own reads a pipe that the script holds: `read -r _; kill -9 $(tree <pid>)`. The pipe closes with the script, whatever ends it.
4. It is tried in all five ways (its own end, an error, TERM, HUP, KILL) with a `sleep` in the console's place before it goes to a host.

**Takeaway**: **After a run under a debugger, look for the program, not for the debugger: `ps -eo pid,ppid,etime,args | grep <console>` on the host, with a parent of 1 for the sign.**
