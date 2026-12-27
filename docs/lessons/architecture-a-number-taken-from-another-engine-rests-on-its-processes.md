# Architecture: A number taken from another engine rests on its processes

**Date**: 2026-12-26
**Lesson**: An interval or a limit that another engine has chosen is right for the process that it is in. Ask what dies with that process before you take it.

**Why**: Chromium writes its cookies to disk every 30 seconds. They are in its network process, which outlives the browser process and writes them when that one goes,
so a crash costs nothing. Crane took the 30 seconds with the rest of the store's rules, and Crane is one process: the page that crashes takes the jar with it.

**What Happened**: A look at what each browser has kept after a kill (GitHub #1852) had Chrome keep a cookie that was a tenth of a second old, although its source says
30 seconds. With every process of it killed the cookie was gone for 30 seconds, as in Crane. Firefox, whose cookies are the parent process's, hands each change to its
storage thread at once. The code cited Chromium's constant and its file, and was a true copy of the rule; what the rule rests on was in no comment.

**Fix**:
- Beside a constant from another engine, write down which process of that engine it is in, and what becomes of its state when another process dies.
- Measure the promise, not the constant: kill the browser and read what the next start finds, for each of the browsers.
- Where Crane has the same state in one process, the number is Crane's own to choose (docs/deviations.md, "Cookies on disk").

**Takeaway**: **When a browser's behaviour is better than its constant says, another process is at work. Look for it before you copy the constant.**
