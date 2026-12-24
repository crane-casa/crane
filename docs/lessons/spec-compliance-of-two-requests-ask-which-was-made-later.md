# Spec Compliance: Of Two Requests, Ask Which Was Made Later

**Date**: 2026-12-23
**Lesson**: When two requests meet, a rule about who asks gets half of the cases wrong; the time at which the user acted decides them all.

**Why**: "The user's wish comes before the page's" sounds like a question of who. But a page acts for its user, and a page acts late. The code that runs now may do what the user
asked for before the thing that is on its way, or after it, and the stack looks the same.

**What Happened**: HTML ignores whatever is asked for while a Back loads its page, a click on a link as well (GitHub #975), and lets the last one win while an address loads, a
timer of the old page as well (GitHub #985). Chrome asks whether the page has a user activation, one of the last five seconds. That gets the click and the timer right, and
loses the Back in the page that every site has: `history.back(); setTimeout(() => { location.href = '/' }, 400)`, the way out for a page with nothing behind it. On a slow line the
click's own activation, older than the Back, ends the Back. So does a slow handler of a click that the user has taken back by pressing Back.

**Fix**: The thing that is on its way keeps the time at which it was asked for, and what a page asks for carries the time of the user's act, or none
(`apply_history_step.Asker`). It wins if the act is newer. One comparison replaced four rules that each asked something else: the browser's side, an activation, a reload, a
traversal by its kind.

**Takeaway**: **Do not ask who is asking; ask what the user did last.** Write down when each request was made, and compare. To find the cases, take each pair of requests and let
the slow one be the first, then the second.
