//! The Update algorithm's step 7 (Service Workers Appendix A): the script
//! fetch with its fetch hook's checks - the MIME type, the maximum scope
//! (`Service-Worker-Allowed`) - and the byte-for-byte comparison of the main
//! script and, when it is unchanged, of every imported script, which decides
//! hasUpdatedResources. On the job thread, with the registry's lock not held.
//! It fetches nothing itself: it says what is to be fetched next and hears what
//! came of it (`Update`), so that whoever fetches need not stand still meanwhile
//! (run.zig; GitHub #2120).
//!
//! Stated deviations:
//! - A response whose status is not an ok status is a network error before
//!   its MIME type is looked at (a TypeError, not step 7's SecurityError):
//!   the browsers check the status first - Chromium's
//!   ServiceWorkerNewScriptLoader fails on the response code before the MIME
//!   check - and WPT registration-tests-script.js "Registering non-existent
//!   script" expects a TypeError for a 404 served as text/html.
//! - An imported script whose fetch is a network error is left out of the
//!   updated resource map (step 21.5 stores the network error; a worker that
//!   then imports it gets a network error either way).
//! - A module worker's imported modules ARE compared, as step 21 compares a
//!   classic worker's imported scripts: the spec's fetch hook returns a
//!   non-top-level fetch uncompared (Update step 7's hook, step 4), but
//!   Chrome, Firefox and Safari all update a worker whose imported module
//!   changed (update-bytecheck.https.html and -cors-import's module cases,
//!   8/8 in each, wpt.fyi df642c4142) - golden rule 2, the browsers.
//!   Chromium compares every script the installed version stored
//!   (ServiceWorkerUpdateChecker). The modules are the ones the worker's
//!   graph fetched while it was parsed or installing
//!   (Registry.addModuleScript), fetched again here with the graph's request
//!   (destination "serviceworker", mode "cors", credentials "omit").
//!
//! Spec: https://w3c.github.io/ServiceWorker/#update-algorithm

const std = @import("std");
const Allocator = std.mem.Allocator;
const html = @import("html");
const html_core = @import("html_core");
const fetch = @import("fetch");
const registry_mod = @import("registry.zig");
const scope_mod = @import("scope.zig");

const script_fetch = html_core.workers.script_fetch;
const Resource = script_fetch.ServiceWorkerResource;

/// A "bad import script response": a network error (never handed back
/// here), a status that is not an ok status, or a MIME type that is not a
/// JavaScript MIME type. (Kept in step with "fetch a classic worker-imported
/// script".)
pub fn isBadImportScriptResponse(response: *const Resource) bool {
    if (response.status < 200 or response.status > 299) return true;
    return !html.module_script.isJavaScriptMimeType(response.content_type);
}

/// Update step 7, and the fetch hook's steps 7-22, for one job: `next` says what is to be fetched, `heard` what came of it, and so on until there is nothing
/// more; then `finish` has what the registry resumes with (`Registry.updateFetched`).
pub const Update = struct {
    allocator: Allocator,
    /// BORROWED until `finish`, or `deinit`.
    plan: *const registry_mod.FetchPlan,
    outcome: registry_mod.FetchOutcome = .{},
    /// 10. policyContainer, from the main script's response. OWNED.
    policy: ?fetch.internal.PolicyContainer = null,
    at: union(enum) {
        main_script,
        /// Step 21: the newest worker's resource with this index is looked at again.
        imported: usize,
        over,
    } = .main_script,

    pub const Ask = struct {
        /// Serialized. The plan's.
        url: []const u8,
        kind: script_fetch.ServiceWorkerResourceKind,
        bypass_http_cache: bool,
    };

    /// One that is not finished.
    pub fn deinit(self: *Update) void {
        self.fail(.network);
    }

    /// What is to be fetched now, until `heard`; null: nothing more.
    pub fn next(self: *Update) ?Ask {
        const plan = self.plan;
        switch (self.at) {
            // "Fetch a classic worker script" (or a module graph's root) with the
            // fetch hook's steps 1-6: no-cache per step 2.
            .main_script => return .{ .url = plan.script_url, .kind = .main_script, .bypass_http_cache = plan.bypass_http_cache },
            .imported => |*i| {
                const newest = &plan.newest.?;
                // 21.1.1. Not the main script.
                while (i.* < newest.resources.len and std.mem.eql(u8, newest.resources[i.*].url, plan.script_url)) i.* += 1;
                if (i.* == newest.resources.len) {
                    self.at = .over;
                    return null;
                }
                // 21.1.2-4. A request with no-cache per 21.3.
                // A module worker's imported module is fetched as its graph
                // fetched it (script_fetch's `.imported_module`).
                return .{ .url = newest.resources[i.*].url, .kind = if (newest.worker_type == .module) .imported_module else .imported_script, .bypass_http_cache = plan.bypass_http_cache_for_imports };
            },
            .over => return null,
        }
    }

    /// What came of the fetch that `next` named (taken).
    pub fn heard(self: *Update, got: error{ NetworkError, OutOfMemory }!Resource) void {
        self.take(got) catch self.fail(.network);
    }

    /// The outcome, with the script resource's policy container handed to the registry's keeping (`wrap`, which takes it).
    pub fn finish(self: *Update, wrap: *const fn (allocator: Allocator, container: fetch.internal.PolicyContainer) ?*anyopaque) registry_mod.FetchOutcome {
        var outcome = self.outcome;
        self.outcome = .{};
        if (self.policy) |container| outcome.policy = wrap(self.allocator, container);
        self.policy = null;
        self.at = .over;
        return outcome;
    }

    fn fail(self: *Update, failure: registry_mod.FetchOutcome.Failure) void {
        for (self.outcome.resources.items) |*r| r.deinit(self.allocator);
        self.outcome.resources.deinit(self.allocator);
        self.outcome = .{ .failure = failure };
        if (self.policy) |*container| container.deinit();
        self.policy = null;
        self.at = .over;
    }

    fn take(self: *Update, got: error{ NetworkError, OutOfMemory }!Resource) Allocator.Error!void {
        var response = got catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NetworkError => return switch (self.at) {
                .imported => |*i| i.* += 1,
                .main_script, .over => self.fail(.network),
            },
        };
        defer response.deinit();
        switch (self.at) {
            .main_script => try self.takeMainScript(&response),
            .imported => |i| {
                self.at = .{ .imported = i + 1 };
                try self.takeImported(&self.plan.newest.?.resources[i], &response);
            },
            .over => {},
        }
    }

    fn takeMainScript(self: *Update, response: *Resource) Allocator.Error!void {
        const allocator = self.allocator;
        const plan = self.plan;
        // Not an ok status: a network error (see the file's deviations).
        if (response.status < 200 or response.status > 299) {
            self.fail(if (@import("fetch").internal.isRedirectStatus(response.status)) .moved else .status);
            self.outcome.detail.status = response.status;
            return;
        }
        // 7. Not a JavaScript MIME type: Reject Job Promise with a
        // "SecurityError", and a network error.
        if (!html.module_script.isJavaScriptMimeType(response.content_type)) {
            self.fail(.type);
            self.outcome.detail = .ofType(std.mem.trim(u8, response.content_type[0 .. std.mem.indexOfScalar(u8, response.content_type, ';') orelse response.content_type.len], " \t"));
            return;
        }
        // 8-16. The maximum scope: a header that does not parse is a network
        // error; a scope outside it a "SecurityError".
        const allowed = scope_mod.scopeIsAllowed(allocator, plan.script_url, plan.scope_url, response.service_worker_allowed) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NetworkError => return self.fail(.network),
        };
        if (!allowed) return self.fail(.scope);
        // 10. policyContainer, from the response - handed over at the end.
        self.policy = response.takePolicyContainer();
        // 17-18. updatedResourceMap[url] = response.
        try self.add(plan.script_url, response);
        // 19. A response not from the local cache: the last update check time.
        if (response.from_network) self.outcome.checked_network = true;

        self.at = .over;
        // 20. hasUpdatedResources: no newest worker, another script url or type,
        // or another body.
        const newest = plan.newest orelse {
            self.outcome.has_updated_resources = true;
            return;
        };
        const stored_main = storedResource(newest.resources, plan.script_url);
        if (!std.mem.eql(u8, newest.script_url, plan.script_url) or newest.worker_type != plan.worker_type or stored_main == null or !std.mem.eql(u8, stored_main.?.body, response.body)) {
            self.outcome.has_updated_resources = true;
            return;
        }
        // 21. Unchanged main script, and classic scripts were imported - or,
        // for a module worker, its graph imported modules (see the file's
        // deviations): each is fetched again and compared - every one, so the
        // map is complete.
        if (newest.classic_scripts_imported or newest.worker_type == .module) self.at = .{ .imported = 0 };
    }

    fn takeImported(self: *Update, stored: *const registry_mod.Resource, fetched: *const Resource) Allocator.Error!void {
        // 21.1.5. updatedResourceMap[importUrl] = fetchedResponse.
        try self.add(stored.url, fetched);
        // 21.1.7. The last update check time.
        if (fetched.from_network) self.outcome.checked_network = true;
        // 21.1.8. A bad response is ignored for the comparison.
        if (isBadImportScriptResponse(fetched)) return;
        // 21.1.9. Another body: updated (the loop goes on).
        if (!std.mem.eql(u8, fetched.body, stored.body)) self.outcome.has_updated_resources = true;
    }

    fn add(self: *Update, url: []const u8, response: *const Resource) Allocator.Error!void {
        try self.outcome.resources.ensureUnusedCapacity(self.allocator, 1);
        self.outcome.resources.appendAssumeCapacity(try resourceOf(self.allocator, url, response));
    }
};

fn storedResource(resources: []const registry_mod.Resource, url: []const u8) ?*const registry_mod.Resource {
    for (resources) |*r| if (std.mem.eql(u8, r.url, url)) return r;
    return null;
}

fn resourceOf(allocator: Allocator, url: []const u8, response: *const Resource) Allocator.Error!registry_mod.Resource {
    const owned_url = try allocator.dupe(u8, url);
    errdefer allocator.free(owned_url);
    const body = try allocator.dupe(u8, response.body);
    errdefer allocator.free(body);
    return .{ .url = owned_url, .body = body, .content_type = try allocator.dupe(u8, response.content_type) };
}
