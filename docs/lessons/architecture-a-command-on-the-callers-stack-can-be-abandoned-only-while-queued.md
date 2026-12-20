# Architecture: A command whose context is on its caller's stack can be abandoned only while it is still queued

**Date**: 2026-12-20
**Lesson**: To give a cross-thread call a give-up, share the command with its runner (reference-counted, the last holder frees it) and give it a state the two race for with one compare-and-swap - queued to running in the runner, queued to abandoned in the caller. A caller that wins may return; the runner then skips the command and never touches the caller's context. A caller that loses cannot return at all: the command is writing into the caller's stack, so the only honest give-up there is to end the process by name.

**Why**: BrowserHost.call hands the Browser's thread a `ctx` that lives in the caller's frame (the host API's `Call` structs: createTab's result, listTabs' allocator). A wait with a limit that simply returned would leave the runner writing into a dead frame later. EvaluationWaiter could already give up because everything it shares is on the heap; a `call` shares the caller's own memory, so the give-up has to be decided against the runner, not by the clock alone.

**What Happened**: GH #683. BrowserHost.call and a navigation's start (callNavigation) waited with `done.wait()`, no limit, even in tests that set `test_give_up` (GH #616): a command queued behind a page task that never ends, or on a Browser whose thread blocked, held the test to the launcher's 300 s with nothing naming the wait. The red test held the Browser's thread with a futex-blocked task and called listTabs, call, navigate and createTab from another thread: all four never returned until the test let the thread go after 30 s. With the shared command, each returns error.Timeout within the quiet window, `test_gave_up_call` names it, the log names it with the Browser thread's last reading, and a fence call afterwards proves the abandoned command never ran (its probe flag stayed false; createTab made no tab). Production builds keep the stack command (`callSharesCommand(false)`, pinned by a test).
- A pure "panic on give-up" was the simpler alternative, and was rejected: it ends every test in the launcher's batch, and no in-process test could observe it.

**Fix**:
1. `SharedCommand` on the heap, refs 2 (caller + task), `state: queued | running | abandoned`.
2. Runner: `cmpxchg(queued -> running)`; on failure release and return without running. Drop path the same.
3. Caller on give-up: `cmpxchg(queued -> abandoned)`; on success record the name and return error.Timeout; on failure, if not done, panic naming the call and the thread's state.

**Takeaway**: **Before giving a wait a limit, ask whose memory the waited-for work writes into: if it is the caller's stack, the give-up must win a queued -> abandoned race against the runner, and a give-up that loses the race cannot return.**
