# Workflow: A Script That Runs Browsers Asks Whether the Host Is Open Before Each One

**Date**: 2026-12-25
**Lesson**: Looking at the pool's status once, before a long round, says nothing about the hour in which the round runs.

**Why**: A host closes for a timed window by a file on it, and the build jobs ask for that file by themselves. A round that a lane starts
by hand over ssh asks nobody.

**What Happened**: A round of 44 recordings and 128 runs of two browsers was started on a host whose status had been looked at twenty
minutes before. The host closed in between for a race check, whose time the round took a part of.

**Fix**: The one function that starts a browser reads `~/crane-pool-closed` first and refuses, naming the notice; the runner of many
runs asks again before each of them and says which it left out; and every such process lowers its own priority when it starts.

**Takeaway**: **Put the question into the function that starts the browser, so that no script can forget it.**
