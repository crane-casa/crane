//! Each function of the service workers' Manager is one that a page's process may call, or the browser's process alone (GitHub #691).
//!
//! Where a page has a process of its own the Manager there has no registry: what a realm asks of it goes to the browser's (`Manager.away`). A function
//! that forgets that finds nothing and says nothing: `client.navigate()` of a page that stayed where it was never settled, for two functions had come
//! from another branch meanwhile, and every test of either branch passed. So a new one is named here, by whoever has looked at where it is called.

const std = @import("std");
const Manager = @import("service_worker").Manager;

/// Called in a page's process, or in a home, too: each asks the browser's Manager there, or says what that process knows by itself.
const pages = [_][]const u8{
    "init",                   "deinit",             "of",                "existingOf",         "lock",            "unlock",               "noteCookieJar",            "hearCookieChanges",
    "addEnvironment",         "removeEnvironment",  "environmentCached", "endpointOf",         "deliverLater",    "clientIdOf",           "environmentMadeContainer", "isActiveWorker",
    "schedule",               "getRegistration",    "getRegistrations",  "getReady",           "workerInfo",      "registrationOfWorker", "navigationPreload",        "update",
    "report",                 "reportEnded",        "reserveClient",     "reserveFor",         "releaseReserved", "ownerFacts",           "controllerOfSameOrigin",   "createClient",
    "createClientControlled", "environmentFocused", "navigateClient",    "navigateBegins",     "navigateOver",    "navigateEnded",        "navigatedToOpaque",        "routeForRealm",
    "routeOfReserved",        "handleFetch",        "moduleClientKind",  "workerHandlesFetch", "postToWorker",    "postToClient",         "cookieSubscriptions",      "matchAll",
    "getClient",              "windowDataFound",    "importStep",        "addImportedScript",  "addModuleScript", "setDevToolsAttached",  "startHere",                "terminateHere",
    "giveHere",
};

/// Called in the browser's process alone: by the end of a page's channel there (away.zig, `ServiceWorkerRelay`), by the thread that runs the registry's jobs (run.zig), its
/// cookies, `Clear-Site-Data` and tests.
const browsers = [_][]const u8{
    "adoptScope",       "useProcesses",        "forgetProcesses", "clearStorageKey",     "match",           "registrationsOf",
    "registrationInfo", "registrationCount",   "runningCount",    "environmentKeys",     "controllerOf",    "terminateRunning",
    "decideFetch",      "updateIfStale",       "windowDataLost",  "workerOfEnvironment", "isOfOrigin",      "originOfWorker",
    "clientSource",     "environmentOfClient", "workerOfOp",      "reservedFacts",       "controllerFacts", "reservedFactsNow",
    "jobFetches",       "fetched",             "usage",           "watch",               "unwatch",
};

const functions = names: {
    @setEvalBranchQuota(20_000);
    var found: []const []const u8 = &.{};
    for (@typeInfo(Manager).@"struct".decl_names) |name| {
        if (@typeInfo(@TypeOf(@field(Manager, name))) == .@"fn") found = found ++ .{name};
    }
    break :names found;
};

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |its| if (std.mem.eql(u8, its, name)) return true;
    return false;
}

test "each function of the Manager is one that a page's process may call, or the browser's alone" {
    var wrong: usize = 0;
    for (functions) |name| {
        if (has(&pages, name) != has(&browsers, name)) continue;
        wrong += 1;
        std.debug.print("Manager.{s}: in a page's process it finds an empty registry. Have it ask `Manager.away` and name it in `pages` (tests/service_worker/away_functions_test.zig), or in `browsers`, not in both.\n", .{name});
    }
    for (pages ++ browsers) |name| {
        if (has(functions, name)) continue;
        wrong += 1;
        std.debug.print("Manager.{s} is no function any more.\n", .{name});
    }
    try std.testing.expectEqual(0, wrong);
}
