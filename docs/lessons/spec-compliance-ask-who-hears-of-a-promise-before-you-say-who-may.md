# Spec Compliance: Ask who hears of a promise before you say who may

**Date**: 2026-12-23
**Lesson**: The standard says that a removed frame's own function does not run as a promise's reaction. Chrome, Firefox, Safari and Crane all run it. A rule about what must "still not run" needs a look at what runs today.

**Why**: HTML's HostEnqueuePromiseJob asks whether the job's realm may run script, and a document that is not fully active may not. No engine asks that at a job: the question is asked where a callback is invoked, for events, timers and messages.

**What Happened**: GitHub #156 settles the promises that a removed frame's APIs gave. The first form of its ruling had a condition: a reaction of the frame's own still does not run. One promise with three listeners - the page's handler, a function of the frame, an async function of the frame that awaits it - ran all three in all four engines when it was settled after the removal. Written as ruled, the change would have stopped libraries that live in a frame which their page removed, in Crane alone, and nothing in the change needed it.

**Fix**: The probe, `tmp/probes/parse2-156/handlers.html`, and a ruling that leaves what runs a reaction alone. The departure's row in docs/deviations.md says so.

**Takeaway**: **"Still does not" is a claim about today: ask today's engines, your own first, before it becomes a condition.**
