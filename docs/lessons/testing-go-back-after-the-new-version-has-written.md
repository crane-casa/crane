# Testing: Go back only after the new version has written

**Date**: 2026-12-26
**Lesson**: A test of an update and a rollback lets each version write before the other one comes, and it runs the version that is published, not a model of it.

**Why**: A version that is out does not learn any more. What the new one writes has to be something that the old one can read or does not see, and that cannot be repaired after the new one is out as well.

**What Happened**: The check of a published release went from 0.1.0 to the new version and back, on one profile directory. The new version only read what 0.1.0 had kept there, and the check passed. On December 26, 2026 a trial of another change let the new version write too, and 0.1.0 failed at each cache that it had added to (GitHub #1697). A third turn showed the worse half: the new version kept an index of each cache, 0.1.0 changed a cache without it, and the new version then failed at its own index for good (GitHub #1696). The store's own tests had a profile of an earlier version, and never went back.

**Fix**: Take the published program and the new one by turns: the old one writes, the new one reads and writes, the old one reads and writes, the new one reads. Compare everything that a page can ask at each turn, in every kind of storage. Keep the file that comes of it as the unit test's fixture: it has bytes that nobody would have made up.

**Takeaway**: **There, back and there again, and everybody writes.** What a new version puts on the disk is under a key that the old one does not look at, unless the old one can read it.
