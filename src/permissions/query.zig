//! Pure rules for the Permissions API's live query implementation.
//! The legacy storage/registry types are not a Browser permission store.
const types = @import("types.zig");

/// Permissions 6.2.1 step 4: "If rootDesc.name is not supported, return a
/// promise rejected with a TypeError": the powerful features that Crane has
/// and asks the permission of, default unsupported. A page that is told
/// "granted" goes on to call what the permission is for, so no name of a
/// feature that Crane does not have is among them: the sensors, background
/// sync and fetch, local fonts and the others that Chrome 160 answers for and
/// Firefox 162 and Safari 27 mostly refuse.
///
/// The list was the browser majority's (aligned wpt.fyi stable runs
/// 6218298311311360, 4877098740350976, 5164107446878208), and Storage Access
/// and the two of Local Network Access 2.6 were added as features that Crane
/// asks permission for (GitHub #1168). The clipboard's two and the older name
/// of the local network's are Chrome's alone (GitHub #1679, [ruling cmds1-41];
/// docs/deviations.md): Crane asks both before a read and a write
/// (html.async_clipboard), and a client can grant them.
pub fn supportedName(name: []const u8) ?types.PermissionName {
    const parsed = types.PermissionName.fromString(name) orelse return null;
    return if (supports(parsed)) parsed else null;
}

/// Whether Crane has the feature that `name` is of, and asks its permission.
pub fn supports(name: types.PermissionName) bool {
    return switch (name) {
        .geolocation, .notifications, .push, .persistent_storage, .midi, .storage_access, .screen_wake_lock, .camera, .microphone, .local_network, .loopback_network, .local_network_access, .clipboard_read, .clipboard_write => true,
        else => false,
    };
}

/// Permissions 5.1 steps 2 and 8, before a Browser has a permission store or
/// an adapter that governs permissions: insecure contexts deny; secure ones
/// use the ungoverned platform default.
pub fn defaultState(name: types.PermissionName, is_secure_context: bool) types.PermissionState {
    if (!is_secure_context) return .denied;
    // A page writes to the clipboard as the user acts on it, and nobody is
    // asked (html.async_clipboard): the user agent's own default (Clipboard
    // API 9, "complete control over the default settings"), Chrome's too.
    return if (name == .clipboard_write) .granted else .prompt;
}

/// `defaultState` of the permission `name`, for a settings object whose origin is,
/// or is not, its top-level origin.
///
/// A deviation from Permissions 5.1, by which a frame's state is the page's:
/// notifications, and push, which is the same permission, are the page's own to
/// ask for. A frame of another origin has "denied" where nobody has said
/// anything, so that an advertisement cannot ask in the name of the page. Chrome
/// and Firefox say so too, and Safari denies its request. What a client grants the
/// page holds for its frames (docs/deviations.md).
pub fn defaultStateOf(name: types.PermissionName, is_secure_context: bool, is_top_level_origin: bool) types.PermissionState {
    if (!is_top_level_origin and (name == .notifications or name == .push)) return .denied;
    return defaultState(name, is_secure_context);
}

/// What a page is told of `state`, the state that the permission of
/// `descriptor` has.
pub fn resultState(descriptor: types.PermissionDescriptor, state: types.PermissionState) types.PermissionState {
    return switch (descriptor.name) {
        // Storage Access 4's query algorithm step 2: do not reveal a denied
        // storage-access permission.
        .storage_access => if (state == .denied) .prompt else state,
        // Neither a read nor a write is made without the user's activation,
        // whatever was granted: Clipboard API 9, "always require a user
        // gesture", where `allowWithoutGesture: true` is always denied.
        .clipboard_read, .clipboard_write => if (descriptor.withoutGesture()) .denied else state,
        else => state,
    };
}
