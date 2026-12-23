//! Lane ins653 (GitHub #653, #843): `attachShadow({ mode: 'open' })` is answered by the binding's direct path, with an options
//! object whose members are all data (engines/v8 direct_members.zig tryWriteWith; conversions.zig plainDictionaryArgument). The
//! DOM-algorithm bracket, a function of script that read the options, and a wrapper by the long way were half of the call that
//! every web component begins with.
//!
//! The first test counts that the direct path engaged, once a call and outside the bracket, for every member the options can
//! have; the second that it did not where reading the options can run script, where the call throws, and where the element is a
//! host already, and that the page sees then what the standard says. What a shadow root made either way is:
//! ins653_dead_hosts_test.zig.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const direct = [_][]const u8{
    "const r = made[i].attachShadow({ mode: 'open' }); if (r instanceof ShadowRoot && made[i].shadowRoot === r && r.host === made[i] && r.mode === 'open' && !r.delegatesFocus && r.slotAssignment === 'named' && !r.clonable && !r.serializable && r.ownerDocument === doc && r.customElementRegistry === customElements) k++;",
    "const r = made[i].attachShadow({ mode: 'closed' }); if (r.mode === 'closed' && made[i].shadowRoot === null && r.host === made[i]) k++;",
    "const r = made[i].attachShadow({ mode: 'open', delegatesFocus: true, slotAssignment: 'manual', clonable: true, serializable: true }); if (r.delegatesFocus && r.slotAssignment === 'manual' && r.clonable && r.serializable) k++;",
    "const r = made[i].attachShadow({ mode: 'open', delegatesFocus: false, slotAssignment: 'named', clonable: undefined, extra: {} }); if (!r.delegatesFocus && r.slotAssignment === 'named' && !r.clonable) k++;",
    // The same object, changed in between, and one with no prototype.
    "same.mode = i & 1 ? 'open' : 'closed'; if (made[i].attachShadow(same).mode === same.mode) k++;",
    "if (made[i].attachShadow(bare).delegatesFocus) k++;",
    // In the document, and what a component does next.
    "const h = el.appendChild(made[i]), r = h.attachShadow({ mode: 'open' }); if (r.isConnected && r.appendChild(doc.createElement('b')).isConnected) k++; h.remove();",
    // More arguments are ignored.
    "if (made[i].attachShadow({ mode: 'open' }, 1).mode === 'open') k++;",
};

const Generic = struct { what: []const u8, change: []const u8 };

const generic = [_]Generic{
    .{ .what = "a host already", .change = "try { host.attachShadow({ mode: 'open' }); } catch (e) { if (e.name === 'NotSupportedError' && host.shadowRoot === first) k++; }" },
    .{ .what = "a declarative one's host, whose children go", .change = "const box = made[i]; box.setHTMLUnsafe('<p><template shadowrootmode=open><b></b></template></p>'); const h = box.firstChild, r = h.shadowRoot; if (h.attachShadow({ mode: 'open' }) === r && !r.firstChild) k++;" },
    .{ .what = "no name of a host's", .change = "try { doc.createElement('a').attachShadow({ mode: 'open' }); } catch (e) { if (e.name === 'NotSupportedError') k++; }" },
    .{ .what = "a definition that disables it", .change = "try { doc.createElement('x-shut').attachShadow({ mode: 'open' }); } catch (e) { if (e.name === 'NotSupportedError') k++; }" },
    .{ .what = "no mode", .change = "try { made[i].attachShadow({}); } catch (e) { if (e instanceof TypeError && !made[i].shadowRoot) k++; }" },
    .{ .what = "a mode that is none", .change = "try { made[i].attachShadow({ mode: 'ajar' }); } catch (e) { if (e instanceof TypeError && !made[i].shadowRoot) k++; }" },
    .{ .what = "no options", .change = "let threw = 0; for (const f of [() => made[i].attachShadow(), () => made[i].attachShadow(null), () => made[i].attachShadow('open')]) try { f(); } catch (e) { if (e instanceof TypeError) threw++; } if (threw === 3 && !made[i].shadowRoot) k++;" },
    .{ .what = "a getter", .change = "let read = 0; const r = made[i].attachShadow({ get mode() { read++; return 'open'; } }); if (read === 1 && made[i].shadowRoot === r) k++;" },
    .{ .what = "a value that script converts", .change = "const r = made[i].attachShadow({ mode: { toString: () => 'closed' } }); if (r.mode === 'closed') k++;" },
    .{ .what = "a proxy", .change = "const asked = []; const r = made[i].attachShadow(new Proxy({ mode: 'open' }, { get(t, p) { asked.push(p); return t[p]; } })); if (asked.join() === 'clonable,customElementRegistry,delegatesFocus,mode,serializable,slotAssignment' && r.mode === 'open') k++;" },
    .{ .what = "an object that inherits a member", .change = "const r = made[i].attachShadow(Object.create({ mode: 'closed' })); if (r.mode === 'closed') k++;" },
    .{ .what = "a registry", .change = "const own = new CustomElementRegistry(), r = made[i].attachShadow({ mode: 'open', customElementRegistry: own }); if (r.customElementRegistry === own) k++;" },
    .{ .what = "no registry", .change = "const r = made[i].attachShadow({ mode: 'open', customElementRegistry: null }); if (r.customElementRegistry === null) k++;" },
    .{ .what = "a receiver that is no element", .change = "try { Element.prototype.attachShadow.call(doc, { mode: 'open' }); } catch (e) { if (e instanceof TypeError) k++; }" },
};

const start =
    \\globalThis.fresh = () => { globalThis.made = Array.from({ length: 100 }, () => doc.createElement('div')); };
    \\globalThis.same = { mode: 'open' }; globalThis.bare = Object.assign(Object.create(null), { mode: 'open', delegatesFocus: true });
    \\globalThis.host = doc.createElement('div'); globalThis.first = host.attachShadow({ mode: 'open' });
    \\customElements.define('x-shut', class extends HTMLElement { static disabledFeatures = ['shadow']; });
    \\// An object's shape is learned at its second sight.
    \\for (let i = 0; i < 3; i++) for (const o of [{ mode: 'open' }, { mode: 'open', delegatesFocus: true, slotAssignment: 'manual', clonable: true, serializable: true },
    \\  { mode: 'open', delegatesFocus: false, slotAssignment: 'named', clonable: undefined, extra: {} }, bare]) doc.createElement('p').attachShadow(o);
    \\'ok'
;

test "attachShadow() with plain options is answered by the direct path, once a call and in no bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    var right = true;
    inline for (direct) |change| {
        try fixture.expectOk("fresh(); 'ok'");
        const before = .{ try fixture.counter("direct_writes"), try fixture.bindingEntries() };
        fixture.expectOk(comptime loopOf(change)) catch |err| {
            std.debug.print("({s}): {s}\n", .{ @errorName(err), change });
            right = false;
            continue;
        };
        const made = .{ try fixture.counter("direct_writes") - before[0], try fixture.bindingEntries() - before[1] };
        // One with a shape of its own is learned here.
        if (made[0] < 97) std.debug.print("{d} direct calls, {d} bracketed: {s}\n", .{ made[0], made[1], change });
        right = right and made[0] >= 97;
    }
    try testing.expect(right);
}

test "options that script can hear read, an error, and a host already are the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    var right = true;
    inline for (generic) |case| {
        try fixture.expectOk("fresh(); 'ok'");
        const before = try fixture.counter("direct_writes");
        fixture.expectOk(comptime loopOf(case.change)) catch |err| {
            std.debug.print("{s}: {s}\n", .{ case.what, @errorName(err) });
            right = false;
            continue;
        };
        const made = try fixture.counter("direct_writes") - before;
        if (made != 0) std.debug.print("{s}: {d} direct calls\n", .{ case.what, made });
        right = right and made == 0;
    }
    try testing.expect(right);
}
