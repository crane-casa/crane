# Architecture: The engine serves an interrupt in a call of the host's too

**Date**: 2026-12-24
**Lesson**: An interrupt that is asked of the engine to stop a script is served at the engine's next check, and that may lie in a call that the host makes itself, with no script there. An order to stop that is given in such a call finds nothing to stop, and waits for whatever runs next. Ask whether a script runs before you ask whose it is.

**Why**: V8 looks at its stack guard wherever its code is entered: `v8::Set::Add` enters a builtin, and so serves what `RequestInterrupt` queued. The realm that is entered there is the one the host works in, so "whose script is this" has an answer though no script runs. `TerminateExecution` sets a flag that the next check reads. What withdraws it is tied to the end of a script (engine.abortInterruptedScript), and there was none to end.

**What Happened**: A client closed a popup, and the first command to the page that had opened it failed with "Execution was terminated", 114 times of 120, a second later too (GitHub #1264). The close asks for the abort of the popup's script. The popup ran none. The end of its realm puts the wrappers that somebody keeps into a Set, in that realm, and the abort was given there. The code said that a request for a tab that runs nothing is dropped, and a test had it so - for tabs that nobody had opened, which share their thread with no page. In a debug build the race went the other way, so the first test that was written for this passed.

**Fix**: `ScriptAbort.interrupted` returns when no script runs (`engine.hasRunningScript`), and leaves the request to the task that settles it. A script of the tab that starts after that - a `pagehide` handler that never returns - is met by the next request, which DevTools repeats while the first is undecided.

**Takeaway**: **A debugger on the release build with a breakpoint on the order itself named the caller in one run, after two readings of the code had named nobody. When a test of a race passes, put both sides on one thread in the order that fails (here: ask for the abort, then close), instead of running it more often.**
