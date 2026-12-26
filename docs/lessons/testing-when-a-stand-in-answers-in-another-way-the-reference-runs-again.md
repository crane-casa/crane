# Testing: When a Stand-In Answers in Another Way, the Reference Runs Again

**Date**: 2026-12-25
**Lesson**: A change of the server that both sides are measured against makes every earlier run of the reference one of another server.

**Why**: A comparison holds the server fixed and changes the browser. When the server is a tool of one's own - a replay of a recorded page,
a fixture, a stub - it is changed as easily as the tests are, and the stored runs do not say which version of it they saw.

**What Happened**: 43 recorded pages were served to a browser and to two builds of Crane. For one bug the replay's answer to an address that
is not in the recording was given a type and a body, as servers do. Hours later the newer build had up to 74 console lines a page that the
browser had not: "blocked by ORB" where it had said "404". It read as a regression of that day's builds, in five pages. The browser's runs
were from before the change, when the same answer was empty and passed.

**Fix**: Give the stand-in a version that each run writes down, and compare runs of one version alone. After a change of it, run the
reference again for what the change can reach, or keep the old answer for the old comparison.

**Takeaway**: **Before you blame the newer build, ask whether both sides saw the same server.**
