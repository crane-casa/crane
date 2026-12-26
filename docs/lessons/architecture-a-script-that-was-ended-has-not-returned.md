# Architecture: A script that was ended has not returned

**Date**: 2026-12-25
**Lesson**: Steps that act on what a callback has done by the time that it is over must ask whether it came to its end or was ended by its host, and ask the same of the microtasks behind it.

**Why**: The specifications know two ends of a callback: it returns, or it throws. A browser has a third one. A worker is terminated, a client closes a page that hangs or ends its script, a browser goes: HTML 8.1.4.5 "abort a running script" ends it in the middle, and nothing is thrown. Whoever reads "did it throw?" and hears no takes the half for the whole.

**What Happened**: GitHub #1581. #1471 had moved the commit of an IndexedDB transaction into the task of its last event, so that what a page has finished is there when the page is gone. A worker that was terminated in the middle of `upgradeneeded` looked like one whose handler had asked for all it wanted, so version 1 with one of its two stores was committed, on the disk too, for every page after it. Before #1471 the commit was a task of its own, which a worker that ends never came to: a second defect had hidden the first. The web test for it, `crane/ids-worker-terminated-mid-upgrade.html`, failed in about half of the rounds on a busy machine and never on a quiet one. A script that says where it is and then hangs (`postMessage('here'); for (;;);`) showed eight wrong answers out of fourteen, each of them every time.

**Fix**:

1. The caller of a callback has `error.ScriptAborted` for the callback itself. Nobody has it for the promise reactions behind it: they run in the checkpoint that the callback's clean up performs, and the engine drops the rest of a checkpoint that an abort ends.
2. `engine.scriptsCutShort(agent)` counts both, and what a killed agent does not begin. Read it before and after the steps that call script. Another number: something in between was not run to its end.
3. Then do what the steps do for a callback that throws. For IndexedDB that is to abort the transaction.

**Takeaway**: **"It did not throw" is not "it is done". When something becomes final because script has returned, make a test that stops the script at each step on the way there.** A hang that says where it is makes such a test exact; a race against `terminate()` makes a flake.
