# Architecture: An Event That Is Not Fired Still Has Someone Waiting for It

**Date**: 2026-12-27
**Lesson**: Where a path ends early because there is no event to fire, whoever waits for what the event stands for must be told all the same.

**Why**: A frame's `load` event does two things: scripts hear it, and the page around the frame stops waiting. The second is not an event, it is a state (`delaying_load`), and it was cleared in the steps
behind the event only.

**What Happened**: apnews.com had no `load` event in Crane (GitHub #460). The frame of an advertiser goes to an address that answers 204 while seven frames in it still load. As it goes, Crane ends those
loads. A frame whose last picture was ended so had its load task queued then; the task saw that the load was ended, fired nothing and returned. The clearing for a load without an event
(`endLoadWithoutEvent`) came later, with the 204, and returned too: the load task had run, so "nothing is left to stop". Each of the two took the other for the one that tells. Nothing was on its way any
more, every frame said `complete`, and the page stayed `interactive` for good.

From outside it looked like slow advertisers: three hosts of the recording never answer, which holds the page as well, in every browser. What told the two apart was a log of what the page waits for, one
line for each start and each end (the log scope `load_delay` at debug), read for the frames that have a start and no end.

**Fix**: The load task that finds its load ended tells the container (`completeLoading` in `src/webidl/impls/Document.zig`), unless the frame is on its way to another page: the delay is that one's then.

**Takeaway**: **For each early return in front of an event, ask what the steps behind the event would have cleared, and clear it there. A state that one side sets and another clears needs a clear on every
way out, the silent ones first.**
