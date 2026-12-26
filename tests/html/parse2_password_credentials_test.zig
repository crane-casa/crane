//! A page that keeps its user's password after a sign-in makes a PasswordCredential and stores it (Credential Management 1, 3 and 4; GitHub #223).
//! The constructor kept nothing, and the store refused it: a page that waits for that never went on. Chrome 160 without a window, which has nobody
//! to ask either, resolves it (wpt-results/lanes/parse2/evidence/credentials-chrome160-firefox162.txt); Firefox and Safari have no such interface.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

/// An expression, which may be a promise, and what it is as a string.
const Row = struct { []const u8, []const u8 };

const helper_script =
    \\globalThis.all = (c) => c === null ? 'null' : c === undefined ? 'undefined' : [c.id, c.type, c.password ?? c.provider, c.protocol, c.name, c.iconURL].map(String).join('|');
    \\globalThis.user = '<input name=u autocomplete=username value=me>';
    \\globalThis.formOf = (fields) => { const f = document.createElement('form'); f.innerHTML = fields; return f; };
    \\globalThis.fromForm = (fields) => new PasswordCredential(formOf(fields));
    \\globalThis.me = { id: 'me', password: 'secret' };
    \\globalThis.account = { id: 'me', provider: 'https://idp.test' };
    \\globalThis.answers = [];
    \\globalThis.ask = (index, f) => (async () => { try { answers[index] = String(await f()); } catch (e) { answers[index] = e.name + ': ' + e.message; } })();
;

const rows = [_]Row{
    // 3.2 and 3.3.5.
    .{ "all(new PasswordCredential({ ...me, origin: 'https://a.test', name: 'I', iconURL: 'https://a.test/i.png' }))", "me|password|secret|undefined|I|https://a.test/i.png" },
    // The origin need not be said: it is not in Chrome's definition, and the web's own tests leave it out.
    .{ "all(new PasswordCredential(me))", "me|password|secret|undefined||" },
    .{ "new PasswordCredential({ id: 'me', password: '' })", "TypeError: Failed to construct 'PasswordCredential': 'password' must not be empty." },
    .{ "new PasswordCredential({ id: '', password: 'a' })", "TypeError: Failed to construct 'PasswordCredential': 'id' must not be empty." },
    .{ "new PasswordCredential({ ...me, origin: '' })", "TypeError: Failed to construct 'PasswordCredential': 'origin' must not be empty." },
    .{ "(() => { try { new PasswordCredential({ id: 'me' }); } catch (e) { return e.name; } })()", "TypeError" },
    .{ "[new PasswordCredential(me) instanceof Credential, String(new PasswordCredential(me))].join()", "true,[object PasswordCredential]" },
    // 3.3.4: what a form says of its fields with `autocomplete`.
    .{ "all(fromForm(user + '<input name=p type=password autocomplete=\"current-password\" value=secret><input name=n autocomplete=\"section-a NICKNAME\" value=I><input name=i autocomplete=photo value=https://a.test/me.png>'))", "me|password|secret|undefined|I|https://a.test/me.png" },
    // A new password is the one, before the old one and after it.
    .{ "fromForm(user + '<input name=a autocomplete=current-password value=old><input name=b autocomplete=new-password value=new>').password", "new" },
    .{ "fromForm(user + '<input name=b autocomplete=new-password value=new><input name=a autocomplete=current-password value=old>').password", "new" },
    // What the form would not send is not asked.
    .{ "fromForm(user + '<input name=b autocomplete=new-password value=new disabled><input name=a autocomplete=current-password value=old>').password", "old" },
    .{ "fromForm(user + '<input autocomplete=current-password value=old>')", "TypeError: Failed to construct 'PasswordCredential': 'password' must not be empty." },
    .{ "fromForm('<input name=a autocomplete=current-password value=old>')", "TypeError: Failed to construct 'PasswordCredential': 'id' must not be empty." },
    // 4.1 and 4.2.
    .{ "all(new FederatedCredential({ ...account, name: 'I' }))", "me|federated|https://idp.test|null|I|" },
    .{ "new FederatedCredential({ ...account, protocol: 'openidconnect' }).protocol", "openidconnect" },
    .{ "new FederatedCredential({ id: 'me', provider: '' })", "TypeError: Failed to construct 'FederatedCredential': 'provider' must not be empty." },
    // 2.5.3: nobody grants the store, and the page is told nothing of it.
    .{ "navigator.credentials.store(new PasswordCredential(me))", "undefined" },
    .{ "navigator.credentials.store(new FederatedCredential(account))", "undefined" },
    // 2.5.4.
    .{ "navigator.credentials.create({ password: me }).then(all)", "me|password|secret|undefined||" },
    .{ "navigator.credentials.create({ password: formOf(user + '<input name=p autocomplete=current-password value=secret>') }).then(all)", "me|password|secret|undefined||" },
    .{ "navigator.credentials.create({ password: formOf(user) }).then(all)", "TypeError: Failed to execute 'create' on 'CredentialsContainer': 'password' must not be empty." },
    .{ "navigator.credentials.create({ federated: account }).then(all)", "me|federated|https://idp.test|null||" },
    .{ "navigator.credentials.create({ password: me, federated: account })", "NotSupportedError: Exactly one credential type must be requested." },
    // 2.5.1: there is none, and none to choose from.
    .{ "navigator.credentials.get({ password: true }).then(all)", "null" },
    .{ "navigator.credentials.get({ password: true, federated: { providers: ['https://idp.test'] }, mediation: 'silent' }).then(all)", "null" },
    .{ "navigator.credentials.get({ password: true, mediation: 'conditional' })", "TypeError: A password credential does not support conditional mediation." },
    .{ "navigator.credentials.get({ password: false })", "NotSupportedError: No supported credential type was requested." },
    // What the user has said stays with the page, and goes with the object.
    .{ "(() => { let c = new PasswordCredential(me); c = null; TestUtils.gc(); return new PasswordCredential(me).id; })()", "me" },
};

fn answered() !void {
    const url = "https://parse2-credentials.test/page";
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    try page.runScript(helper_script);
    for (rows, 0..) |row, index| {
        const source = try std.fmt.allocPrint(testing.allocator, "ask({d}, () => {s});", .{ index, row[0] });
        defer testing.allocator.free(source);
        try page.runScript(source);
    }
    try loop_settle.settle(browser);
    var wrong: usize = 0;
    for (rows, 0..) |row, index| {
        const source = try std.fmt.allocPrint(testing.allocator, "String(answers[{d}])", .{index});
        defer testing.allocator.free(source);
        const said = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

test "parse2_password_credentials: a password and an account of a provider have what they were made with, and are kept nowhere" {
    try helpers.onFreshThread(answered);
}

/// A page as sites have it: it signs its user in, keeps the password where the browser can, and goes on.
fn signedIn() !void {
    const url = "https://parse2-credentials.test/sign-in";
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(
        \\<!doctype html><form id=signin><input name=user autocomplete=username><input name=pass type=password autocomplete=current-password><button>Sign in</button></form>
        \\<p id=state>signed out</p>
        \\<script>
        \\signin.onsubmit = async (event) => {
        \\  event.preventDefault();
        \\  state.textContent = 'signing in';
        \\  if (window.PasswordCredential) await navigator.credentials.store(new PasswordCredential(signin));
        \\  state.textContent = 'signed in';
        \\};
        \\</script>
    , .{ .base_url = url });
    try loop_settle.settle(browser);
    try page.runScript("signin.user.value = 'me'; signin.pass.value = 'secret'; signin.querySelector('button').click();");
    try loop_settle.settle(browser);
    const said = try page.evaluateScriptToString("state.textContent", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("signed in", said);
}

test "parse2_password_credentials: a page that stores its user's password after a sign-in goes on" {
    try helpers.onFreshThread(signedIn);
}
