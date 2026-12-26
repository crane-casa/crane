# Workflow: A service that you start on a host runs every duty it has

**Date**: 2026-12-26
**Lesson**: A background service is started for one of its duties and does all of them. Where it has never run, the first pass of each finds everything that has gathered since, and does it at once.

**Why**: The queue keeper of the pool (`tmp/remote/crane-wq.sh`) hands a quiet host to the next measurement. From the same loop it also trims its host's build caches once an hour. The installer starts a keeper wherever none runs.

**What Happened**: I installed a repair of the queue's cancel on six hosts (2026-12-26). Five had a keeper, the sixth, the newest, had never had one, and the installer said so in one line: "keeper started". Nobody had missed it, because no measurement had ever been queued there. Its first act was the hourly trim. Some 1,300 GB of build caches stood against a budget of 200 GB that had been written into a file days before and never applied. In 96 seconds it removed about 1 TB, and with it warm caches of lanes at work that had not built there for an hour. No source and no result was lost, only the time of the next builds.

**Fix**: The budget was raised to what the disk allows, and the next pass was watched. Before a service is started where it has not run:
- list what its loop does, not what you start it for;
- for every duty that removes, moves or stops something, run its dry form first (`crane-cache-trim.sh plan` prints what it would remove);
- read the configuration that it will find. A number that nothing has used yet has not been tried.

**Takeaway**: **"It was not running" is a finding, not a gap to close in passing. Ask what the first pass of each duty would do before you start a service, and say so to whoever owns the host.**
