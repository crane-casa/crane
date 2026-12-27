//! Permissions B (Automated testing): the name rule of WebDriver's
//! "Set Permission" extension command (B.1.1), for the remote ends that set
//! a Browser's permission store (the WPT runner's test_driver.set_permission;
//! later src/webdriver).

const types = @import("types.zig");
const query = @import("query.zig");

/// Permissions B.1.1 step 4: "Let typedDescriptor be the object rootDesc
/// refers to, converted to an IDL value of permission descriptor type
/// matching the result of Get(rootDesc, "name")". The set of names that HAVE
/// a permission descriptor type is each implementation's own: the powerful
/// features it keeps a permission state for. Firefox 160's remote end
/// converts to its PermissionDescriptor, whose PermissionName enum is the
/// list its permissions.query answers (remote/marionette/driver.sys.mjs
/// permissions_setPermission -> dom/permission/Permissions.cpp
/// ParseSetParameters; dom/webidl/Permissions.webidl). Chrome's maps each
/// name to a PermissionType it implements (ChromeDriver ExecuteSetPermission
/// -> CDP Browser.setPermission, Chrome 157.0.8103.78
/// content/browser/devtools/protocol/browser_handler.cc
/// PermissionDescriptorToPermissionType).
///
/// Crane's set is the same rule: the names permissions.query answers for
/// (query.supports). Chrome's other names (sensors, idle-detection,
/// window-management, local-fonts, nfc, background-*) are features Crane keeps
/// no permission state for, so they stay refused, as in Firefox.
///
/// ClipboardPermissionDescriptor's allowWithoutGesture, and Chrome's
/// allowWithoutSanitization, are not read here: what is set is the one state
/// that each of the clipboard's permissions has, and nothing makes a page read
/// or write without the user (query.resultState).
pub fn setPermissionName(name: []const u8) ?types.PermissionName {
    return query.supportedName(name);
}
