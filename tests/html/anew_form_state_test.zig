//! What a page's controls held, and which control of the page's next document gets it (HTML 7.4.6.5, "persisted user state"): the head of
//! src/html/forms/form_state.zig says what is kept, and how a control is known again. Each case here is a page that somebody left and came back to, which
//! was made anew meanwhile, a little different. (GitHub #2225.) forms1b2_form_state_test.zig has each kind of control.
const std = @import("std");
const html = @import("html");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

const testing = std.testing;
const form_state = html.forms.form_state;

/// A page that was left, and the one that is there when its user comes back.
const Visit = struct {
    /// Expressions that are the body's markup, then and now.
    was: []const u8,
    /// What its user did.
    did: []const u8,
    /// The new page's, where it is another one.
    is: ?[]const u8 = null,
    /// What scripts, or the user, do in the new page before its controls have their turn.
    first: []const u8 = "",
    /// What is asked then, and the answer. `values` says the value of each control; `V` finds an element.
    ask: []const u8 = "values()",
    says: []const u8,
};

const prelude =
    \\globalThis.V = selector => document.querySelector(selector);
    \\globalThis.values = () => [...document.querySelectorAll('input, select, textarea')].map(e => e.value).join();
    \\globalThis.each = () => document.querySelectorAll('input').forEach((e, i) => e.value = i + 1);
;

fn come(page: helpers.Page, visit: Visit) !void {
    const document = page.browser.current_context.?.document_instance.?;
    try make(page, visit.was);
    try page.run(visit.did);
    const bytes = try form_state.save(testing.allocator, document);
    defer if (bytes) |kept| testing.allocator.free(kept);
    try make(page, visit.is orelse visit.was);
    try page.run(visit.first);
    if (bytes) |kept| form_state.setStateForNewControls(document, kept);
    try page.settle();
    try testing.expect(!form_state.hasStates(document));
    const said = try page.evaluate(visit.ask);
    defer testing.allocator.free(said);
    testing.expectEqualStrings(visit.says, said) catch |err| {
        std.debug.print("was {s}\nis  {s}\n", .{ visit.was, visit.is orelse "the same" });
        return err;
    };
}

fn make(page: helpers.Page, markup: []const u8) !void {
    const source = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = {s};", .{markup});
    defer testing.allocator.free(source);
    try page.run(source);
}

fn Visits(comptime visits: []const Visit) type {
    return struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(prelude);
            inline for (visits) |visit| try come(page, visit);
        }
    };
}

test "a control with an ID of its own is known by it, whatever came before it or wherever it went" {
    try helpers.onFreshThread(Visits(&.{
        // One more of the name in front, with names and without.
        .{ .was = "'<input id=a name=x><input id=b name=x>'", .did = "each()", .is = "'<input id=c name=x><input id=a name=x><input id=b name=x>'", .says = ",1,2" },
        .{ .was = "'<input id=a><input id=b>'", .did = "each()", .is = "'<input id=c><input id=b><input id=a>'", .says = ",2,1" },
        // Into another form.
        .{ .was = "'<form action=1><input id=i name=x></form><form action=2><input name=x></form>'", .did = "V('#i').value = 'T'", .is = "'<form action=1></form><form action=2><input name=x><input id=i name=x></form>'", .says = ",T" },
        // An ID that two have is nobody's.
        .{ .was = "'<input id=a name=x><input id=a name=y>'", .did = "each()", .is = "'<input id=a name=y><input id=a name=x>'", .says = "2,1" },
        // With one name as well, or none, their places tell them apart, as in a page without IDs.
        .{ .was = "'<input id=a name=x><input id=a name=x>'", .did = "each()", .says = "1,2" },
        .{ .was = "'<input id=a><input id=a><input id=a>'", .did = "each()", .is = "'<input id=a><input id=a>'", .says = "1,2" },
        // Another control has the ID now: a page can number its IDs anew each time.
        .{ .was = "'<input id=r1 name=mail><input id=r2 name=city>'", .did = "each()", .is = "'<input id=r1 name=city><input id=r2 name=mail>'", .says = "2,1" },
        // And another ID with the old name is the old control.
        .{ .was = "'<input id=a name=x>'", .did = "each()", .is = "'<input id=b name=x>'", .says = "1" },
    }).run);
}

test "a control without one is known by its place in its form, and by its name alone where only one has it" {
    try helpers.onFreshThread(Visits(&.{
        .{ .was = "'<input><input>'", .did = "each()", .is = "'<input><input><input>'", .says = "1,2," },
        // Its form went: the control stands by itself, or in another one.
        .{ .was = "'<form><input name=x></form>'", .did = "each()", .is = "'<form></form><input name=x>'", .says = "1" },
        // Its form has another action now, or one more control in front.
        .{ .was = "'<form action=1><input name=x></form>'", .did = "each()", .is = "'<form action=2><input name=x></form>'", .says = "1" },
        .{ .was = "'<form action=1><input name=x></form>'", .did = "each()", .is = "'<form action=1><input name=w><input name=x></form>'", .says = ",1" },
        // Forms that changed places are known by their ID, their name, or their action.
        .{ .was = "'<form id=f><input name=x></form><form id=g><input name=x></form>'", .did = "each()", .is = "'<form id=g><input name=x></form><form id=f><input name=x></form>'", .says = "2,1" },
        .{ .was = "'<form name=f><input name=x></form><form name=g><input name=x></form>'", .did = "each()", .is = "'<form name=g><input name=x></form><form name=f><input name=x></form>'", .says = "2,1" },
        .{ .was = "'<form action=f?1><input name=x></form><form action=g><input name=x></form>'", .did = "each()", .is = "'<form action=g><input name=x></form><form action=f?2><input name=x></form>'", .says = "2,1" },
        // Two had the name, and their forms are gone: whose text it is nobody can say.
        .{ .was = "'<form id=f><input name=x></form><form id=g><input name=x></form>'", .did = "V('#g input').value = 'T'", .is = "'<input name=x>'", .says = "" },
        // A name of another kind is another control; the kinds of one line of text are one.
        .{ .was = "'<input name=x>'", .did = "each()", .is = "'<textarea name=x></textarea>'", .says = "" },
        .{ .was = "'<input name=x type=tel>'", .did = "each()", .is = "'<input name=x>'", .says = "1" },
        // A control that nobody touched counts too.
        .{ .was = "'<input name=x><input name=x>'", .did = "document.querySelectorAll('input')[1].value = 'T'", .says = ",T" },
    }).run);
}

test "a button of a group is known by its value, an option by its value and then by its place" {
    const group = "'<input type=radio name=x value=a checked><input type=radio name=x value=b><input type=radio name=x value=c>'";
    try helpers.onFreshThread(Visits(&.{
        .{ .was = group, .did = "V('[value=b]').checked = true", .is = "'<input type=radio name=x value=z>' + " ++ group, .ask = "V(':checked').value", .says = "b" },
        .{ .was = "'<select><option>a<option>b<option>c</select>'", .did = "V('select').value = 'c'", .is = "'<select><option>c<option selected>b<option>a</select>'", .says = "c" },
        .{ .was = "'<select><option>a<option value=v>1<option value=v>2</select>'", .did = "V('select').selectedIndex = 2", .ask = "V('select').selectedIndex", .says = "2" },
        .{ .was = "'<select><option>a<option value=v>1<option value=v>2</select>'", .did = "V('select').selectedIndex = 2", .is = "'<select><option value=v>1<option value=v>2<option>a</select>'", .ask = "V('select').selectedIndex", .says = "1" },
        // The choice is gone: the select is as the page makes it.
        .{ .was = "'<select><option>a<option>b<option>c</select>'", .did = "V('select').value = 'c'", .is = "'<select><option>a<option selected>b</select>'", .says = "b" },
        // Many: all of them let go is a choice as well.
        .{ .was = "'<select multiple><option selected>a<option selected>b</select>'", .did = "for (const o of V('select').options) o.selected = false", .ask = "V('select').selectedOptions.length", .says = "0" },
        .{ .was = "'<select multiple><option>a<option>b<option>c</select>'", .did = "V('select').options[0].selected = V('select').options[2].selected = true", .is = "'<select multiple><option selected>b<option>c<option>d</select>'", .ask = "[...V('select').selectedOptions].map(o => o.value).join()", .says = "c" },
    }).run);
}

test "a control that nobody touched has what its page gives it now" {
    try helpers.onFreshThread(Visits(&.{
        .{ .was = "'<input name=x value=old><input type=checkbox name=c><select name=s><option>a<option>b</select><textarea name=t>old</textarea><input name=y>'", .did = "V('[name=y]').value = 'T'", .is = "'<input name=x value=new><input type=checkbox name=c checked><select name=s><option>a<option selected>b</select><textarea name=t>new</textarea><input name=y>'", .ask = "values() + V('[type=checkbox]').checked", .says = "new,on,b,new,Ttrue" },
        // Written, and what the page had: that is what its user left there.
        .{ .was = "'<input name=x value=old>'", .did = "V('input').value = 'old'", .is = "'<input name=x value=new>'", .says = "old" },
        // Emptied is written too; and after a reset nothing is.
        .{ .was = "'<input name=x value=old><textarea>old</textarea>'", .did = "V('input').value = V('textarea').value = ''", .says = "," },
        .{ .was = "'<form><input name=x value=old></form>'", .did = "V('input').value = 'T'; V('form').reset()", .is = "'<form><input name=x value=new></form>'", .says = "new" },
        // A script of the new page set it while the page loaded; its user's text is what he comes back for.
        .{ .was = "'<input name=x>'", .did = "V('input').value = 'T'", .first = "V('input').value = 'script'", .says = "T" },
    }).run);
}

test "a password is never kept, also after a button has shown it, and nothing of a control that says off" {
    try helpers.onFreshThread(Visits(&.{
        .{ .was = "'<input type=password name=x>'", .did = "V('input').value = 'secret'; V('input').type = 'text'", .is = "'<input name=x>'", .says = "" },
        .{ .was = "'<input type=password name=x>'", .did = "V('input').type = 'text'; V('input').value = 'secret'", .is = "'<input name=x>'", .says = "" },
        // A copy of it.
        .{ .was = "'<input type=password name=x>'", .did = "V('input').value = 'secret'; const copy = V('input').cloneNode(); copy.type = 'text'; V('input').replaceWith(copy)", .is = "'<input name=x>'", .says = "" },
        // The new page asks for a password where the old one had a text.
        .{ .was = "'<input name=x>'", .did = "V('input').value = 'T'", .is = "'<input name=x type=password>'", .says = "" },
        .{ .was = "'<input type=hidden name=x value=h>'", .did = "V('input').value = 'T'", .says = "h" },
        // autocomplete: its own, its form's, and its own against its form's.
        .{ .was = "'<form autocomplete=OFF><input name=x><input name=y autocomplete=on><input name=z autocomplete=nonsense><select><option>a<option>b</select></form>'", .did = "each(); V('select').value = 'b'", .says = ",2,,a" },
        .{ .was = "'<input name=x autocomplete=one-time-code><textarea autocomplete=off></textarea>'", .did = "V('input').value = V('textarea').value = 'T'", .says = "T," },
        .{ .was = "'<input name=x>'", .did = "V('input').value = 'T'", .is = "'<input name=x autocomplete=off>'", .says = "" },
    }).run);
}

test "a custom element hears of its state: a text or a list, and nothing where it told none" {
    const define =
        \\globalThis.heard = [];
        \\customElements.define('x-c', class extends HTMLElement {
        \\  static formAssociated = true;
        \\  constructor() { super(); this.internals = this.attachInternals(); }
        \\  formStateRestoreCallback(state, mode) { heard.push(this.id + mode + ':' + (state instanceof FormData ? JSON.stringify([...state]) : state)); }
        \\});
    ;
    const Run = struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(prelude);
            try page.run(define);
            const said = "heard.splice(0).join()";
            try come(page, .{ .was = "'<x-c name=x id=a></x-c><x-c name=y id=b></x-c>'", .did = "V('#a').internals.setFormValue('value', 'state'); V('#b').internals.setFormValue('alone')", .ask = said, .says = "arestore:state,brestore:alone" });
            try come(page, .{ .was = "'<x-c name=x></x-c>'", .did = "const d = new FormData(); d.append('k', 'v'); d.append('k', 'w'); d.append('f', new File([], 'f')); V('x-c').internals.setFormValue(d)", .ask = said, .says = "restore:[[\"k\",\"v\"],[\"k\",\"w\"]]" });
            try come(page, .{ .was = "'<x-c name=x></x-c><form autocomplete=off><x-c name=y></x-c></form>'", .did = "V('x-c').internals.setFormValue('v', null); V('form x-c').internals.setFormValue('v')", .ask = said, .says = "" });
        }
    };
    try helpers.onFreshThread(Run.run);
}

test "what a user has written into the new page before its controls had their turn stays; and what is given back is kept again" {
    const Run = struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(prelude);
            const document = page.browser.current_context.?.document_instance.?;
            const markup = "'<input name=x><input name=y><textarea></textarea>'";
            try make(page, markup);
            try page.run("each(); V('textarea').value = 'old'");
            const bytes = (try form_state.save(testing.allocator, document)).?;
            defer testing.allocator.free(bytes);
            try make(page, markup);
            inline for (.{ "input", "textarea" }) |name| {
                const control = (try interfaces.Document.call_querySelector(document, .initInterned(name))).?;
                try testing.expect(try dom.form_controls.userEdit(control, .{ .text = "now", .selection_start = 3, .selection_end = 3 }));
            }
            form_state.setStateForNewControls(document, bytes);
            try page.settle();
            const said = try page.evaluate("values()");
            defer testing.allocator.free(said);
            try testing.expectEqualStrings("now,2,now", said);
            // Left again at once.
            const again = (try form_state.save(testing.allocator, document)).?;
            defer testing.allocator.free(again);
            try make(page, markup);
            form_state.setStateForNewControls(document, again);
            try page.settle();
            const later = try page.evaluate("values()");
            defer testing.allocator.free(later);
            try testing.expectEqualStrings("now,2,now", later);
        }
    };
    try helpers.onFreshThread(Run.run);
}

test "a page that nobody touched keeps nothing, and bytes that are no state change nothing" {
    const Run = struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(prelude);
            const document = page.browser.current_context.?.document_instance.?;
            try make(page, "'<form><input value=a><input type=checkbox checked><select><option>a<option selected>b</select><textarea>t</textarea></form>'");
            try testing.expect(try form_state.save(testing.allocator, document) == null);
            for ([_][]const u8{ "", "x", "Crane form state 1\n", "Crane form state 1\n\x00", "Crane form state 0\n" }) |bytes| {
                form_state.setStateForNewControls(document, bytes);
                try testing.expect(form_state.hasStates(document));
                try page.settle();
                try testing.expect(!form_state.hasStates(document));
            }
            const said = try page.evaluate("values()");
            defer testing.allocator.free(said);
            try testing.expectEqualStrings("a,on,b,t", said);
        }
    };
    try helpers.onFreshThread(Run.run);
}
