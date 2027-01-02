//! What WebDriver's two ends say to each other (GitHub #2610): the methods and the events of Crane's own domain of the DevTools protocol
//! (docs/devtools.md), the commands by name, the error codes, and how an answer is read. Nothing of a browser is behind it: crane-webdriver, which has
//! none in it, and the remote end in a page (remote.zig) both have it, as the module `webdriver_wire`. In a program that has both ends that is the
//! remote end's module, for a file is in one module of a program alone.

const std = @import("std");

/// The error codes, the timeouts and the forms of the answers.
pub const protocol = @import("protocol.zig");
pub const ErrorCode = protocol.ErrorCode;

pub const method = "Crane.webDriverCommand";
/// A command of WebDriver BiDi, by its own name.
pub const bidi_method = "Crane.bidiCommand";
pub const enable = "Crane.enable";
pub const disable = "Crane.disable";

/// What a client hears once it has enabled the domain.
pub const Event = struct {
    pub const navigation_failed = "Crane.navigationFailed";
    pub const held_by_dialog = "Crane.heldByDialog";
    /// An event of WebDriver BiDi that the client subscribed to, `{method, params}`.
    pub const bidi = "Crane.bidiEvent";
};

/// The commands the remote end runs on its Browser's thread.
pub const Command = enum {
    // 11.2-11.4
    get_window_handles,
    switch_to_window,
    // 10.6
    get_title,
    // 11.6-11.7
    switch_to_frame,
    switch_to_parent_frame,
    // 12.3
    find_element,
    find_elements,
    find_element_from_element,
    find_elements_from_element,
    find_element_from_shadow_root,
    find_elements_from_shadow_root,
    get_active_element,
    get_element_shadow_root,
    // 13.2
    execute_script,
    execute_async_script,
    // 11.8
    get_window_rect,
    set_window_rect,
    maximize_window,
    minimize_window,
    fullscreen_window,
    // 12.4
    is_element_selected,
    get_element_attribute,
    get_element_property,
    get_element_css_value,
    get_element_text,
    get_element_tag_name,
    get_element_rect,
    is_element_enabled,
    // 17.1-17.2
    take_screenshot,
    print_page,
    take_element_screenshot,
    // 12.4.9-12.4.10
    get_computed_role,
    get_computed_label,
    // 12.5
    element_click,
    element_clear,
    element_send_keys,
    // 13.1
    get_page_source,
    // 14
    get_all_cookies,
    get_named_cookie,
    add_cookie,
    delete_cookie,
    delete_all_cookies,
    /// The Storage Access API's extension command (8.1).
    set_storage_access,
    // 15.7-15.8
    perform_actions,
    release_actions,
    // Permissions B.1.1
    set_permission,
    // Reporting 7.1
    generate_test_report,
    // WebAuthn 11.3-11.10
    add_virtual_authenticator,
    remove_virtual_authenticator,
    add_credential,
    get_credentials,
    remove_credential,
    remove_all_credentials,
    set_user_verified,
    set_credential_properties,
    // Of a page that has a process of its own (GitHub #691): what the cookie commands and Set
    // Permission are about, which the browser's process then does (`state_commands.BrowserPart`).
    cookie_scope,
    permission_key,
    permission_heard,
    // Answered once the page has done what the command before had it queue (`state_commands.settle`).
    settle,
};

/// WebAuthn's extension commands (11.3 to 11.10), by the names that they have in `Command`.
pub const WebAuthnCommand = enum {
    add_virtual_authenticator,
    remove_virtual_authenticator,
    add_credential,
    get_credentials,
    remove_credential,
    remove_all_credentials,
    set_user_verified,
    set_credential_properties,
};

pub const Failure = struct {
    code: ErrorCode,
    message: []const u8,
};

/// What the client reads out of an answer's `text`.
pub const Read = union(enum) {
    /// The data, as JSON text. BORROWED from the answer's.
    value: []const u8,
    failure: Failure,
    /// It is no answer of this command: the protocol's own error, say.
    neither,

    /// The strings of a failure stand in `arena`.
    pub fn of(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Read {
        const begin = "\"result\":{\"value\":";
        const at = std.mem.indexOf(u8, text[0..@min(text.len, 64)], begin);
        if (at) |found| {
            const tail = std.mem.lastIndexOf(u8, text, "},\"sessionId\":\"") orelse text.len - 2;
            return .{ .value = text[found + begin.len .. tail] };
        }
        const Failed = struct { result: struct { @"error": ErrorCode, message: []const u8 } };
        const failed = std.json.parseFromSliceLeaky(Failed, arena, text, .{ .ignore_unknown_fields = true }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .neither;
        return .{ .failure = .{ .code = failed.result.@"error", .message = failed.result.message } };
    }
};
