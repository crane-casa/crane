# Architecture: A State Set in a New Case Is Read With Its Old Meaning

**Date**: 2026-12-26
**Lesson**: Before a state that exists is set for something new, list every place that reads it and ask what each will do in the new case.

**Why**: "This agent is killed" looked like one fact. It was read in some fifteen places. All but one asked "may its script run?", and that one asked "is
somebody else going to answer its clients?". For the only kind of agent that a host had ever killed, a tab's, both have the same answer.

**What Happened**: GH #1587. `terminate()` asked the engine once to end a worker's script, and some workers ran on. The engine had the right operation,
`killAgent`: no script, callback or microtask of the agent begins again. With it each worker ended, 11 kinds of them, on three systems and under the thread
checker. The whole DevTools suite then failed in two tests that no search for "worker" or "terminate" in the repair's own files had named: a command that waits for
a busy worker was not answered at the worker's end any more. The adapter's `onSend` drops what a killed agent tells its clients, because the host of a crashed tab
answers for it later. Nobody does that for a worker.

**Fix**:
1. `grep` for the readers of the state (here `isExceeded` and `memoryLimitExceeded`), not for its writers, and write one line for each: what it does today, and
   what it will do for the new case.
2. A reader that means something else gets its own question: `onSend` asks whether the agent is a tab's now (`Inspector.hasWindows`), and not only whether it is
   killed.
3. Run the whole suites of the areas that read it, before anything else is measured. By name, 288 worker tests had passed.

**Takeaway**: **A flag is as many facts as it has kinds of readers: read them all before you set it for a new kind of thing.**
