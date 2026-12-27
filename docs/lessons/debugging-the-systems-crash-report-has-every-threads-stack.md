# Debugging: The system's crash report has the stack of every thread - read what the others waited for first

**Date**: 2026-12-27
**Lesson**: When a check of the engine's own ends the process, the trace that it prints is of the thread that failed, which is often not the one at fault. The system's report of the same crash has all of them. On macOS it is there without asking: `~/Library/Logs/DiagnosticReports/<program>-<time>.ips`, a line of JSON and then the report as JSON (`threads[].frames[].symbol`, `triggered` for the one that failed). On Linux, a core dump and lldb give the same.

**Why**: "Out of memory" on a compile thread says nothing of who should have made room. Four causes fitted the printed trace, two of them in V8. In the reports the agent's own thread stood in `Isolate::ClearCachesForTesting`, in all fourteen of them: Crane was waiting for that very compile.

**What Happened**: GitHub #1964. A test ended its process in one run of fifty on macOS: "CALL_AND_RETRY_LAST", from `CodeGenerator::PrepareCodeOnBackground`. V8 puts the code of a compile on the agent's heap from the compile's thread. A heap at its limit is collected, or has the limit raised, by the agent's thread alone, and V8 does not ask a thread that is parked - which it is while it waits for the compiles. Crane waits so before a critical memory notice, before a collection that somebody asks for, and so at an agent's end.

**Fix**:
1. Let a failure that comes in one run of fifty come: a file of tests a few hundred times, eight at once at a low priority (two minutes), then read the reports of all of them side by side.
2. Before the agent's thread waits for V8's threads, look whether the heap has room for what they make. Where it has not, collect first, with this thread at hand, and do not wait at all if that gives none.
3. Test the decision, not the end of the process. The first test filled a heap to its last page, so that V8 ended the process each time without the repair. But "full" is more than no page left: what the last collection found dead shows up only when its page has been swept and somebody asks for more than V8 knows of. A run took up to half a minute, and with the repair it still failed at times, in the filling. The one that stayed holds a compile, at one of V8's synchronization points, beside a heap that is merely short of room, and asks whether the agent's thread began to wait, and how often the heap had been collected by then. Those are events, and no page is counted.

**Takeaway**: **A thread that waits for the engine's own threads cannot serve them. Make the room first, or do not wait. And before a theory about the thread that failed, read what the others were doing.**
