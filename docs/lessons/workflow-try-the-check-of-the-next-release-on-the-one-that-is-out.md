# Workflow: Try the check of the next release on the one that is out

**Date**: 2026-12-25
**Lesson**: A check that can only run after something is published should run first on the last thing that was published. What is wrong with the check itself then shows on a quiet day.

**Why**: It is the one part of a release that no rehearsal reaches, because a rehearsal publishes nothing. So it runs for the first time on the day of the release, when a fault in the check and a fault in the release look the same.

**What Happened**: `crane_release step check` installs the published files on hosts that have nothing of Crane and says of each thing whether it is right. Its scripts were read, and passed `bash -n`. Run on v0.1.0, with v0.1.0 as the release before it as well, they showed in five minutes what reading had not:
- the arm64 host has Docker, and the account that runs the check may not use it;
- the C program of the check called a function that is newer than the release, so it tested the check's own idea of the library, and not what a reader of the documentation builds;
- `curl ... | bash` ends well when `curl` finds nothing, because `bash` is then given an empty script;
- the check removes the container's image when it brought it, and asked for the image by its name. An image that was there had lost its name, so the check took it for its own and removed it.

**Fix**: The check on the arm64 host works in a home directory of its own. The C program is the example of the documentation, taken from the tag that is checked. The scripts have `set -o pipefail`. The images that were there before are remembered by their IDs. What the older version cannot have right (its example prints no version) was known before the run, and written down.

**Takeaway**: **Whatever can run only after publishing has a dress rehearsal all the same: the last release.**
