/*
 * The MCP server through crane.h, from C (GitHub #521):
 * crane_browser_start_mcp with no options and with each option,
 * crane_browser_stop_mcp, crane_mcp_info_free, and a real request to the
 * server with the bearer token the call returned. And that no page of the
 * library's is in another process (GitHub #2149).
 *
 * Copyright (c) Crane contributors. MIT License.
 */
#include "c_api.h"

#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>

static const char list_pages[] =
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"list_pages\",\"arguments\":{},"
    "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\","
    "\"io.modelcontextprotocol/clientCapabilities\":{}}}}";

static const char new_page[] =
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"new_page\","
    "\"arguments\":{\"url\":\"data:text/html,<title>opened by a client</title>\"},"
    "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\","
    "\"io.modelcontextprotocol/clientCapabilities\":{}}}}";

/* POST /mcp to the server on `port`, with `token` (NULL: none). */
static bool post_mcp(uint16_t port, const char *token, const char *call, char *response, size_t len) {
    char request[2048];
    char authorization[160] = "";
    if (token != NULL) snprintf(authorization, sizeof authorization, "Authorization: Bearer %s\r\n", token);
    snprintf(request, sizeof request,
             "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:%u\r\n%sMCP-Protocol-Version: 2026-07-28\r\n"
             "Content-Type: application/json\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n%s",
             (unsigned)port, authorization, strlen(call), call);
    return crane_c_http(port, request, response, len);
}

CRANE_C_CASE(mcp_start_request_stop) {
    crane_browser_options_t options = crane_c_options();
    crane_browser_t *b = NULL;
    CHECK_OK(crane_c_browser(t, &options, &b));

    /* NULL options: loopback, any free port, no TLS, a fresh token. */
    crane_mcp_info_t info;
    memset(&info, 0, sizeof info);
    CHECK_OK(crane_browser_start_mcp(b, NULL, &info));
    CHECK(info.port != 0);
    CHECK(!info.tls);
    CHECK(info.cert_fingerprint == NULL);
    CHECK(info.bearer_token != NULL);
    CHECK_U64(strlen(info.bearer_token), 64);
    for (const char *c = info.bearer_token; *c; c++) CHECK(isxdigit((unsigned char)*c));
    /* One server per Browser. */
    crane_mcp_info_t again;
    memset(&again, 0xab, sizeof again);
    CHECK_STATUS(crane_browser_start_mcp(b, NULL, &again), CRANE_ERR_INVALID_ARGUMENT);
    CHECK(again.bearer_token == NULL && again.cert_fingerprint == NULL);

    /* A real request with the token lists the Browser's page. */
    static char response[65536];
    CHECK(post_mcp(info.port, info.bearer_token, list_pages, response, sizeof response));
    CHECK_CONTAINS(response, "200 OK");
    CHECK_CONTAINS(response, "about:blank");
    /* Without it: refused. */
    CHECK(post_mcp(info.port, NULL, list_pages, response, sizeof response));
    CHECK_CONTAINS(response, "401");

    /* Stopped, idempotently; the port no longer answers. */
    uint16_t port = info.port;
    CHECK_OK(crane_browser_stop_mcp(b));
    CHECK_OK(crane_browser_stop_mcp(b));
    CHECK(!post_mcp(port, NULL, list_pages, response, sizeof response));
    crane_mcp_info_free(&info);
    CHECK(info.bearer_token == NULL && info.cert_fingerprint == NULL && info.port == 0);
    crane_mcp_info_free(&info);
    crane_mcp_info_free(NULL);

    /* Started again, and left for crane_browser_destroy to stop. */
    CHECK_OK(crane_browser_start_mcp(b, NULL, &info));
    CHECK(info.port != 0);
    crane_mcp_info_free(&info);
    return 0;
}

CRANE_C_CASE(mcp_options) {
    crane_browser_options_t options = crane_c_options();
    crane_browser_t *b = NULL;
    CHECK_OK(crane_c_browser(t, &options, &b));
    crane_mcp_info_t info;
    memset(&info, 0, sizeof info);

    /* What it refuses. */
    crane_mcp_options_t bad = {.struct_size = sizeof bad, .tls = true, .cert_pem = "-----BEGIN CERTIFICATE-----\n"};
    CHECK_STATUS(crane_browser_start_mcp(b, &bad, &info), CRANE_ERR_INVALID_ARGUMENT); /* a cert, no key */
    crane_mcp_options_t no_roots = {.struct_size = sizeof no_roots, .filesystem_root_count = 1};
    CHECK_STATUS(crane_browser_start_mcp(b, &no_roots, &info), CRANE_ERR_INVALID_ARGUMENT);
    crane_mcp_options_t no_origins = {.struct_size = sizeof no_origins, .allowed_origin_count = 1};
    CHECK_STATUS(crane_browser_start_mcp(b, &no_origins, &info), CRANE_ERR_INVALID_ARGUMENT);
    crane_mcp_options_t unsized = {.struct_size = 0};
    CHECK_STATUS(crane_browser_start_mcp(b, &unsized, &info), CRANE_ERR_INVALID_ARGUMENT);

    /* Every option: TLS on loopback with an ephemeral self-signed
     * certificate, heap analysis, a filesystem root, an allowed origin. */
    const char *dir = crane_c_temp_dir(t);
    CHECK(dir != NULL);
    const char *roots[] = {dir};
    const char *origins[] = {"http://localhost:5173"};
    crane_mcp_options_t all = {
        .struct_size = sizeof all,
        .host = "127.0.0.1",
        .port = 0,
        .tls = true,
        .memory_debugging = true,
        .filesystem_roots = roots,
        .filesystem_root_count = 1,
        .allow_unrestricted_paths = false,
        .allowed_origins = origins,
        .allowed_origin_count = 1,
    };
    CHECK_OK(crane_browser_start_mcp(b, &all, &info));
    CHECK(info.port != 0);
    CHECK(info.tls);
    CHECK(info.cert_fingerprint != NULL);
    /* SHA-256 as "AA:BB:...": 32 bytes, 95 characters. */
    CHECK_U64(strlen(info.cert_fingerprint), 95);
    CHECK(info.cert_fingerprint[2] == ':');
    CHECK(info.bearer_token != NULL && strlen(info.bearer_token) == 64);
    crane_mcp_info_free(&info);
    CHECK(info.cert_fingerprint == NULL);
    /* Not stopped here: crane_browser_destroy stops it. */
    return 0;
}

/* All that has a process of its own in `crane --process-per-tab`: pages of two
 * sites, one that a client of the MCP server opens, and a shared worker. The
 * library has them in the process that calls it, whatever the system could
 * give: that process has no child, neither one that lives nor one that has
 * ended (waitpid: ECHILD). And it can ask, to tell its user what a page that
 * fails takes with it. */
CRANE_C_CASE(mcp_and_tabs_start_no_process) {
    crane_browser_options_t options = crane_c_options();
    crane_browser_t *b = NULL;
    CHECK_OK(crane_c_browser(t, &options, &b));
    crane_c_server *server = crane_c_serve(t);
    CHECK(server != NULL);
    char url[128];
    crane_tab_id tab = 0;
    CHECK_OK(crane_c_open(b, crane_c_server_url(server, "/page", url, sizeof url), &tab));
    char json[512];
    CHECK_OK(crane_c_eval(b, tab,
                          "new Promise((done) => {"
                          " const worker = new SharedWorker(URL.createObjectURL(new Blob(['onconnect = (e) => e.ports[0].postMessage(42)'])));"
                          " worker.port.onmessage = (e) => done(e.data); })",
                          CRANE_EVAL_AWAIT_PROMISE, json, sizeof json));
    CHECK_STR(json, "{\"type\":\"number\",\"value\":42}");
    CHECK_OK(crane_c_open(b, "data:text/html,<title>another site</title>", &tab));
    CHECK_EVAL(b, tab, "document.title", "{\"type\":\"string\",\"value\":\"another site\"}");

    crane_mcp_info_t info;
    memset(&info, 0, sizeof info);
    CHECK_OK(crane_browser_start_mcp(b, NULL, &info));
    static char response[65536];
    CHECK(post_mcp(info.port, info.bearer_token, new_page, response, sizeof response));
    CHECK_CONTAINS(response, "200 OK");
    CHECK_CONTAINS(response, "opened by a client");
    crane_mcp_info_free(&info);

    CHECK(!crane_has_page_processes());
    int status = 0;
    errno = 0;
    CHECK(waitpid(-1, &status, WNOHANG) == -1);
    CHECK_U64(errno, ECHILD);
    return 0;
}
