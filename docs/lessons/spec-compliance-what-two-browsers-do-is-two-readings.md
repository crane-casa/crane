# Spec Compliance: What two browsers do is two readings

**Date**: 2026-12-26
**Lesson**: Write "Chrome and Firefox do this" only after you have read or tried it in both. The code of one says nothing about the other.

**Why**: Browsers mostly agree, so the second name costs nothing to write and is mostly right. Where it is wrong nobody notices, because the sentence has a function's name in it, which is the first browser's.

**What Happened**: A cookie for a whole domain stays in a profile when that domain becomes a public suffix (GitHub #1627). A comment said that Chrome and Firefox send such a cookie to the suffix's own host, and named `CookieMonster::GetKey`, which is Chrome's. Firefox leaves the cookie out as it reads its database: `CookieCommons::GetBaseDomainFromHost` has no base domain for a domain cookie of a suffix. So one of the two does what the comment argued against, and the other does what Crane does. It was found the same day, when each claim about a browser had to name all three.

**Fix**: For each browser that the sentence names: open its source at one commit, or try it, and write down the function or the version. Where the source is closed (Safari's cookies are CFNetwork's) and nothing was tried, write "not asked". Then read your sentence again: the reason that it gives may have changed.

**Takeaway**: **A sentence about three browsers is three readings, each with its own function or version.** What was not looked up is not named.
