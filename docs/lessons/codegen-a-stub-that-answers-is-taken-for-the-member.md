# Codegen: A stub that answers is taken for the member

**Date**: 2026-12-25
**Lesson**: A function that looks at nothing and says null, false or nothing at all is taken for the member by the page, the tests and the next reader. It says beside itself whose answer it is: the specification's, or an open issue's.

**Why**: A member that throws "not implemented" is hidden (codegen-an-exposed-stub-is-worse-than-an-absent-member.md) and is found by whoever calls it. One that answers null is on the object, passes the feature test and every test that only asks whether it is there, and looks in the source like the 60 places where null, true or nothing is what the specification says. Of 369 such functions in December 2026, 66 were the specification's own answer and 288 were none; nobody could tell which without reading the specification of each.

**What Happened**: `new PasswordCredential(form)` made an object that kept nothing, and `navigator.credentials.store()` refused it. Every single member of the interface looked harmless on its list. The page that uses it does this after its user has signed in:

```js
if (window.PasswordCredential) await navigator.credentials.store(new PasswordCredential(form));
location = '/home';
```

The feature test says yes, the next line rejects, and the user stays on the sign-in page. A browser without the interface goes on, and so does one that keeps nothing.

The generator's own template made new ones all the time: it wrote `return null;` for a getter that may give null, and an empty body for a constructor.

**Fix** (GitHub #223):
1. `// spec: <the step's words and its section>` or `// not yet: #<issue>` stands above each such function; `zig build lint-impls` fails one with neither. The issues that may be named are a committed list (tools/not_yet_issues.txt), so that who closes one finds what still waits for it.
2. The template of a new impl returns `error.NotImplemented` from every function, so that no member is there before somebody writes it.
3. What to repair first was not the longest list but the page's next line: a constructor whose object goes into a promise that a page waits for, a `start()` that is not there, a width of 0 that a loop divides by.

**Takeaway**: **Ask of a stub not what it answers but what the page does on the line after it: one that lets a feature test pass and then ends the page's work is worth ten that only answer null. And an answer that looks at nothing says whose it is.**
