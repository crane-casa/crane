# Workflow: A reserve goes down only on a measurement

**Date**: 2026-12-25
**Lesson**: A figure that protects something - memory kept free, a time limit, a size limit - may go up on an estimate. It goes down only when the thing itself has been measured, on the system that runs it.

**Why**: An estimate by likeness cannot show what is different. A reserve that is too large costs some waiting. One that is too small takes a host down for everybody who works on it.

**What Happened**: Lane nightly1's release tool keeps memory free for each of the nightly's builds. It had one figure for each target: 35 GB for linux-arm64, from its program. When the programs got a step that holds more than anything before it, the libraries, which have no such step, got figures of their own. Nobody had ever measured a library build for Linux. So they were given what the Mac's library for the same processor had held, and a quarter more: 24 GB instead of 35. The first real run held 32.5 GB. It did no harm only because the host had 33 GB left at that moment.

The tool said so itself: "WARNING: its largest process held 32500 MB, and 24576 MB are kept free for it". And it was another record of what builds really hold that had shown, some hours earlier, that the figures for the programs were out of date too. Another lane's change had raised them by up to 7 GB on the day after they were measured.

**Fix**:
1. Let the program that uses the figure measure what happens, and warn when the figure is too low.
2. Until there is a measurement, keep the largest figure that is known.
3. Before a landing, read the measurements once more. On each pool host `~/crane-mem-roots.log` has a line for each build: its name, the most that it held in MB, and its seconds. Hold the figures to them in a test.

**Takeaway**: **A reserve goes up on an estimate and down only on a measurement.** The library was like the Mac's in everything that came to mind, and held 72 % more.
