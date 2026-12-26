//! The credentials that a page makes of what its user has typed in: a password, and an account of a federated identity provider
//! (Credential Management 1, 3 and 4; GitHub #223).
//!
//! Crane keeps no such credential and has nobody to ask whether one may be kept. So what a page stores is stored nowhere, and what it
//! asks for is not there, as in a browser whose user has said no: the page is told neither, and goes on. Chrome 160 without a window
//! answers the same (wpt-results/lanes/parse2/evidence/credentials-chrome160-firefox162.txt); Firefox and Safari have neither interface.

const std = @import("std");
const dictionaries = @import("dictionaries");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const client = @import("client.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const exception_text = runtime.exception_text;

/// What a PasswordCredential is made with: the data itself (3.3.5, "Create a PasswordCredential from PasswordCredentialData"), or what a form
/// says of its fields (3.3.4). BORROWED from `args`, or `arena`'s.
pub fn passwordData(arena: Allocator, realm: runtime.Context, args: interfaces.PasswordCredential.ConstructorArgs) !dictionaries.PasswordCredentialData {
    const data = switch (args) {
        .PasswordCredentialData => |data| data,
        .HTMLFormElement => |form| try dataOfForm(arena, realm, form),
    };
    // 3.3.5 step 2. (Of the origin where it is given: specs/supplementary/credential-origin.idl.)
    try refuseEmpty(&.{ .{ "id", data.base.id }, .{ "origin", data.origin orelse "-" }, .{ "password", data.password } });
    return data;
}

/// 4.2 step 2 of "Create a FederatedCredential from FederatedCredentialInit".
pub fn checkFederated(data: dictionaries.FederatedCredentialInit) !void {
    try refuseEmpty(&.{ .{ "id", data.base.id }, .{ "origin", data.origin orelse "-" }, .{ "provider", data.provider } });
}

/// "If any of the following are the empty string, throw a TypeError exception."
fn refuseEmpty(values: []const struct { []const u8, []const u8 }) error{TypeError}!void {
    for (values) |value| if (value[1].len == 0) return exception_text.failWith(error.TypeError, "'{s}' must not be empty.", .{value[0]});
}

/// 3.3.4: "Create a PasswordCredential from an HTMLFormElement", as far as its data, for a page of `realm`, whose origin is the credential's.
fn dataOfForm(arena: Allocator, realm: runtime.Context, form: *Instance) !dictionaries.PasswordCredentialData {
    // 1-2.
    const global = dom.global_settings.liveGlobalOf(realm) orelse return error.InvalidStateError;
    var data: dictionaries.PasswordCredentialData = .{ .base = .{ .id = "" }, .origin = try client.originOf(arena, global), .password = "" };
    // 3. "The result of executing the FormData constructor on form."
    const form_data = try interfaces.FormData.call_constructor(realm, .passed(form), .notPassed());
    defer form_data.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(form_data));
    // 4. (The form's elements: of those that are not submittable, a fieldset and an output, `formData` has none.)
    const elements = try interfaces.HTMLFormElement.get_elements(form);
    // 5.
    var new_password_observed = false;
    // 6.
    var index: u32 = 0;
    while (try interfaces.HTMLCollection.call_item(elements, index)) |field| : (index += 1) {
        // 6.1.
        const autocomplete = (try attribute(arena, field, "autocomplete")) orelse continue;
        // 6.2-6.3.
        const name = (try attribute(arena, field, "name")) orelse continue;
        const value = switch ((try interfaces.FormData.call_get(form_data, name)) orelse continue) {
            // (BORROWED from the entry.)
            .usvstring => |text| text,
            // (A file is no text of any of these.)
            .file => continue,
        };
        // 6.4.
        var tokens = std.mem.tokenizeAny(u8, autocomplete, "\t\n\x0c\r ");
        while (tokens.next()) |token| {
            const what = Token.of(token) orelse continue;
            const kept = try arena.dupe(u8, value);
            switch (what) {
                .@"new-password" => {
                    data.password = kept;
                    new_password_observed = true;
                },
                .@"current-password" => if (!new_password_observed) {
                    data.password = kept;
                },
                .photo => data.iconURL = kept,
                .name, .nickname => data.name = kept,
                .username => data.base.id = kept,
            }
        }
    }
    // 7-9.
    return data;
}

/// The autofill detail tokens that 3.3.4 step 6.4 asks for.
const Token = enum {
    @"new-password",
    @"current-password",
    photo,
    name,
    nickname,
    username,

    fn of(token: []const u8) ?Token {
        for (std.enums.values(Token)) |one| if (std.ascii.eqlIgnoreCase(@tagName(one), token)) return one;
        return null;
    }
};

/// The value of the attribute `name` of `element`, a copy of `arena`'s.
fn attribute(arena: Allocator, element: *Instance, comptime name: []const u8) !?[]const u8 {
    var value = (try interfaces.Element.call_getAttribute(element, .initInterned(name))) orelse return null;
    defer value.deinit(element.ctx.allocator);
    return try arena.dupe(u8, value.asSlice());
}
