# Testing: A probe in a window that nobody sees takes its time from the server

**Date**: 2026-12-23
**Lesson**: Safari slows the timers of a hidden window down, more with every minute, and gives it no animation frames. A probe page that waits with `setTimeout` does not end there. Let it ask its own server for the time.

**Why**: Probes run in the background, so that no window takes the focus (`open -g -j`). WebKit throttles the timers of a page that is not visible, and lengthens the interval as the page goes on. A test that waits 20 ms forty times waits for minutes, and looks as if it hung on the case it stands at.

**What Happened**: A page asked 52 works of a removed frame, each with a wait of at most 1.5 seconds. Chrome and Firefox, headless, were done in 20 seconds; Safari had not ended after 160, twice, and a log on the server showed that it had loaded the first frames and then stood. Nothing in the works was at fault.

**Fix**: The page's clock is a loop of `await fetch('/tick')`, which the server answers after 50 ms, and one set of waiters that each tick counts down. One connection carries it, however many cases wait side by side. All four engines ended the page in seconds, and the same page ran in each. Frames cannot be had that way: what needs requestAnimationFrame is asked of Chrome and Firefox, and Safari's answer is left out and said to be.

**Takeaway**: **In a hidden window only the network keeps time: a probe that waits asks its server, and one that stands still has shown nothing about its cases.**
