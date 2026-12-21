# Performance: A callback into the engine costs its handles and entries, not its steps

**Date**: 2026-12-20
**Lesson**: An invocation can keep every spec step and still cost twice what those steps need. Before trimming steps, count what each call makes and takes: Globals created and disposed, realms entered through heap HandleScopes, records looked up under a lock, and fills the build adds. Then run the steps on locals in one engine frame.

**Why**: Crane's protocol hands V8 values across the FFI as Globals, and the adapter grew its callback path one safe helper at a time. Each helper is right on its own: `support.enter`, `CallbackRealm.enter`, `support.associatedRealm`, `Receiver.of`, `callRaw`, the backup-incumbent trampoline. Together they entered the caller's realm, then the callback's realm twice over, and made a Global for each context and for the result. Blink, WebKit and Gecko run the same spec steps as Crane does, but on locals in one frame (Blink's generated invoker and `CallbackInvokeHelper`, WebKit's `JSEventListener::handleEvent`, Gecko's `CallSetup`).

**What Happened**: Lane evt657 (GitHub #657, #665) split events.dispatch (231.4k instructions per op, Chrome 70.8k) with two-point counts and branch stacks, using linux-2 and lane lean1's inlined-frame method. Each listener call after the first cost 8.3k. The steps themselves were a small part of that. The rest:
- V8 call plumbing: 1.45k, including a `std::vector` of arguments per call.
- Three creation-context lookups, each making a `Global<Context>`: 1.18k.
- Three realm entries, each a heap HandleScope and a `v8_Context_Enter`/`Exit` that opened HandleScopes of their own: 1.17k.
- Globals created and disposed, each dispose making four side-table lookups: 0.92k.
- Agent-record lookups under the registry lock: 0.65k. Half of these came from `protocol_realms.realmsOfAgent`. It called the pure-Zig `recordOf` while the accessors beside it had a lock-free path.

The change: one C++ call (`v8_Callback_Call`) for WebIDL 3.11 and 3.12 steps 7-12 on locals, with clean up and the report exactly where they ran before. The realm is found by context id with no handle. The listener's per-call copy of its callback is gone. The listener call fell to 4.1k and events.dispatch to 146.5k. Then `memset` showed among the branch-stack callers (about 185 instructions a call), from the Zig frame that declares an `Arguments` struct of three 32-entry `undefined` arrays: ReleaseSafe fills it with 0xaa on every declaration. Neither a block-scoped nor a function-scoped `@setRuntimeSafety(false)` changed the two-point count (4,120 a listener before and after each). The one call now declares an eight-entry `Arguments` (`ArgumentsWith(8)`), and reads its arguments into eight C++ locals rather than thirty-two (each `Local` constructor zeroes 8 bytes).

**Fix**:
1. Branch-stack the per-call cost and group it by kind: handles, entries, locks, fills. Measure the steps separately (`tmp/evt657/group.py` grouped them that way).
2. Find the realm by context id, and read records through the one already in hand.
3. Run the engine steps in one native frame on locals. Hand the host's own steps (clean up, LoAF recording) to the engine frame as callbacks, so their order stays as it was.
4. Give every fast path a Debug counter, plus a test that it engaged and a test that it did not. Pin the old behaviour at the red commit with tests that pass there.
5. When `memset` shows up in a hot frame, find its callers (branch stacks walked back to the caller) before turning safety off: shrink what is declared `undefined` there, and check the count moved.

**Takeaway**: **A spec-faithful invocation was 2x its cost in handles, realm entries and locks; count those per call from branch stacks first, then do the steps on locals in one engine frame - and check `memset`'s callers for the fills ReleaseSafe adds to what a hot frame declares `undefined`.**
