//! What the constraint validation API says of a page's controls (HTML 4.10.21) once what it found is kept (GitHub #946): after changes of every
//! kind, in any order, what the page would say if nobody had asked before.
//!
//! parse2_validity_cases.js has the page, the changes and the specification's answers; Chrome 160 comes to the end of it too.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_validity_cases.js");

fn changes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    for ([_][]const u8{ "validityCases(150, 7919)", "validityCases(150, 15838)", "validityCases(150, 31676)" }) |walk| {
        const answer = try page.evaluate(walk);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings("right", answer);
    }
}

test "what a control's constraints come to is right after each change of the page (GitHub #946)" {
    try helpers.onFreshThread(changes);
}

fn typed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<input id=text minlength=3 maxlength=4><input id=mail type=email minlength=3><input id=many type=number required><textarea id=area minlength=3 maxlength=4></textarea>';
        \\globalThis.said = () => [...document.body.children].map(e => ['valueMissing', 'typeMismatch', 'tooLong', 'tooShort', 'badInput'].filter(n => e.validity[n]).join('+') || (e.checkValidity() ? 'valid' : 'WRONG')).join(' ');
    );
    // `steps` of the page, the text that a user then types into each control, and what is said of it.
    for ([_]struct { []const u8, ?[]const u8, []const u8 }{
        .{ "", null, "valid valid valueMissing valid" },
        .{ "", "ab", "tooShort typeMismatch+tooShort valueMissing+badInput tooShort" },
        .{ "", "abcde", "tooLong typeMismatch valueMissing+badInput tooLong" },
        .{ "text.maxLength = 5; area.maxLength = 5; mail.type = 'text'; many.required = false;", null, "valid valid badInput valid" },
        .{ "text.minLength = area.minLength = 4;", "", "valid valid valid valid" },
        // What script writes is nobody's edit, long or short.
        .{ "for (const e of document.body.children) e.value = '123456789';", null, "valid valid valid valid" },
        .{ "", "12", "tooShort tooShort valid tooShort" },
        .{ "for (const e of document.body.children) e.value = '';", null, "valid valid valid valid" },
    }) |step| {
        if (step[0].len != 0) try page.run(step[0]);
        if (step[1]) |text| for ([_][]const u8{ "text", "mail", "many", "area" }) |name| {
            const held = try page.browser.evaluateScript(name);
            defer held.release();
            const control = engine.convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NotAPlatformObject;
            try testing.expect(try dom.form_controls.userEdit(control, .{ .text = text, .selection_start = @intCast(text.len), .selection_end = @intCast(text.len) }));
        };
        const said = try page.evaluate("said()");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(step[2], said);
    }
}

test "what a user typed is too long or too short until script or the user writes another (GitHub #946)" {
    try helpers.onFreshThread(typed);
}
