# Architecture: A realm the caller found is a hint the engine confirms

**Date**: 2026-12-21
**Lesson**: When a caller hands the engine a realm it has already found, so the engine can skip its own lookup, pass it per call as a hint. The engine confirms the hint where it reads the realm before anything runs, and falls back to its own lookup when the hint is wrong. Never keep an id from an earlier moment instead.

**Why**: Two lookups that agree for a plain function can disagree in general.
- DOM inner invoke finds a listener's global through ECMAScript GetFunctionRealm, which follows a bound function's target and a proxy's target.
- WebIDL's call of the listener enters the callback object's associated realm, which V8 answers as the object's creation context.
- For a bound function, or a proxy, the two can be different realms.
- A proxy's answer also changes when the proxy is revoked, so even a correct id kept from addEventListener could go stale.

**What Happened**: Lane evt657 round 3 (GitHub #665) found a listener call looking its realm up twice: about 215 instructions, plus a context-manager hash lookup each time.
- The design proposed keeping the realm's id in the listener record at add time and handing it to the call.
- Writing it showed three problems:
  - the id EventTarget could get is the function realm, not the creation context;
  - getting an id at add time needed a new protocol operation;
  - the kept id would have answered differently from today for bound and proxy listeners.
- The ruling that followed ([ruling evt657-10]) replaced the add-time id with a per-call hint.

**Fix**:
1. `engine.CallbackInterface.realm: ?Context = null` is set per call by the caller: callListener passes the function realm it found, or null when it fell back.
2. The adapter skips its own lookup only for a hint it can use: the same agent, not refused, no isolated worlds.
3. `v8_Callback_Call` compares the creation context with the hint before anything runs. If they differ, or there is no creation context, it returns status 3 and today's id path decides everything.
4. A companion flag, `timing_recorded`, takes effect only when the hint was confirmed. It lets the call leave out a Long Animation Frames entry point that would be nested in the caller's for the same realm.
5. Tests:
   - a hint that names the wrong realm still runs the callback once, in its creation context, and reports there;
   - bound listeners, bound in either realm, report to the realm they did before.

**Takeaway**: **A realm passed across the protocol to save a lookup is a hint for one call, confirmed where the engine reads the realm. A function realm is not a creation context, and an id kept from add time can be wrong from the start or go stale later.**
