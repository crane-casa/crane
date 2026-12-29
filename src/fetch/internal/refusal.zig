//! Why Fetch itself refused a request that the network did not fail, for the one who watches the Browser's requests (network/observer.zig;
//! GitHub #1344): which rule it was, and what broke it. A page's script sees a network error whatever the reason, and none of this.

pub const Refusal = struct {
    rule: Rule,
    /// What broke the rule, for a rule that says so. OWNED by the request that was refused.
    value: []const u8 = "",
    /// Whether the CORS check that failed was of the answer to the CORS preflight.
    at_preflight: bool = false,

    /// The rules, by what broke each.
    pub const Rule = enum {
        /// Main fetch step 7: its client's Content Security Policy blocks it.
        csp,
        /// Main fetch step 7: it is mixed content.
        mixed_content,
        /// Main fetch step 12: its mode is "same-origin", and its URL is of another origin.
        same_origin_mode,
        /// Main fetch step 12: its mode is "no-cors", and its redirect mode is not "follow".
        no_cors_redirect_mode,
        /// Main fetch step 12: it is of another origin, and its URL's scheme is none that CORS is for.
        cors_scheme,

        // The CORS check (4.9), of an answer or of a preflight's:

        /// There is no `Access-Control-Allow-Origin`.
        cors_origin_missing,
        /// `Access-Control-Allow-Origin` has more than one value: the value is they.
        cors_origin_several,
        /// `Access-Control-Allow-Origin` is no origin: the value is it.
        cors_origin_invalid,
        /// `Access-Control-Allow-Origin` is another origin: the value is it.
        cors_origin_other,
        /// `Access-Control-Allow-Origin` is `*`, and the request has credentials.
        cors_origin_wildcard,
        /// `Access-Control-Allow-Credentials` is not "true": the value is what it is, "" for none.
        cors_credentials,

        // The CORS preflight (4.8 step 7):

        /// Its answer's status is no ok status.
        cors_preflight_status,
        /// Its answer is a redirect.
        cors_preflight_redirect,
        /// `Access-Control-Allow-Methods` is no list of methods.
        cors_methods_invalid,
        /// `Access-Control-Allow-Headers` is no list of header names.
        cors_headers_invalid,
        /// The request's method is not allowed: the value is it.
        cors_method,
        /// A header of the request's is not allowed: the value is its name, lowercased.
        cors_header,

        // HTTP fetch step 5, the cross-origin resource policy check (4.10), of an answer that a request without CORS got:

        /// The answer's `Cross-Origin-Resource-Policy` is "same-origin", and the request came from another one.
        corp_same_origin,
        /// It is "same-site", and the request came from another site.
        corp_same_site,
        /// It is none, and the embedder policy of the request's client asks for one.
        corp_for_embedder,

        /// HTTP-redirect fetch steps 9 and 10: the redirect goes to a URL with a user's name or password. The value is that URL without them.
        cors_redirect_credentials,
    };
};
