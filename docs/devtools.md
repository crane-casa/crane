# Crane over the DevTools protocol

`crane` serves the [Chrome DevTools Protocol](https://chromedevtools.github.io/devtools-protocol/) as Chrome does: on a port of this machine (`--remote-debugging-port=<port>`, 9222 by itself), and over two descriptors of a program that starts it (`--remote-debugging-pipe`: 3 is read, 4 is written, a NUL behind each message). How Playwright and Puppeteer connect stands in [the command line](cli.md#playwright-and-puppeteer). `/json/protocol` gives Chrome's definitions, and a method that Crane has not is answered `'<method>' wasn't found` (-32601).

**Whoever reaches the port or has the pipe commands the browser**: runs scripts in every page, reads every cookie, has a file input take any file that the browser may read. That is so in Chrome too. The port is of this machine alone, and a page's own request to it is refused by its `Origin`; do not hand it on to a network that you do not trust.

## Crane's own domain

`Crane` is a domain that Chrome has not. It is there for a WebDriver server, and for any other client that wants the same: a command of [W3C WebDriver](https://w3c.github.io/webdriver/) done by the browser itself, where the page cannot be in its way. A session of a page's target has it, over a port as over a pipe.

| Method | Parameters | Result |
|---|---|---|
| `Crane.enable`, `Crane.disable` | none | `{}`. The events below come while it is enabled. |
| `Crane.webDriverCommand` | `command`: its name, below. `id`, `id2`: the variables of its URL, such as an element's reference and an attribute's name. `parameters`: the body of its request. `script`, `implicit`: the session's timeouts in ms; without `script` a script has none. `top`: the current browsing context is the tab's top-level one from this command on. `strict`: strict file interactability | `{"value": <WebDriver's data>}`, or `{"error": "<its error code, with _ for each space>", "message": "<text>"}` |
| `Crane.bidiCommand` | `method`, `params`: a command of [WebDriver BiDi](https://w3c.github.io/webdriver-bidi/), one of `session.subscribe` and `session.unsubscribe` (the event `log.entryAdded`), `permissions.setPermission`, `emulation.setGeolocationOverride` | as of `Crane.webDriverCommand` |

| Event | Parameters | When |
|---|---|---|
| `Crane.navigationFailed` | `errorText`, such as `net::ERR_CONNECTION_REFUSED` | No page comes of a navigation of the tab, whoever began it, a reload and a step of the history too. Before the empty page that is shown in its place. |
| `Crane.heldByDialog` | `targetId`, or nothing | The page answers nothing, for the thread that it shares with another page stands in the `alert()`, `confirm()` or `prompt()` of that one, `targetId`. Without `targetId`: no more. It comes at once to who enables the domain meanwhile. |
| `Crane.bidiEvent` | `method`, `params`: an event of WebDriver BiDi | A page does what the client subscribed to by `session.subscribe`. |

The commands are those that WebDriver does in a page: `get_title`, `switch_to_frame`, `switch_to_parent_frame`, `find_element`, `find_elements`, `find_element_from_element`, `find_elements_from_element`, `find_element_from_shadow_root`, `find_elements_from_shadow_root`, `get_active_element`, `get_element_shadow_root`, `execute_script`, `execute_async_script`, `get_window_rect`, `set_window_rect`, `maximize_window`, `minimize_window`, `fullscreen_window`, `is_element_selected`, `is_element_enabled`, `get_element_attribute`, `get_element_property`, `get_element_css_value`, `get_element_text`, `get_element_tag_name`, `get_element_rect`, `get_computed_role`, `get_computed_label`, `take_screenshot`, `take_element_screenshot`, `print_page`, `element_click`, `element_clear`, `element_send_keys`, `get_page_source`, `get_all_cookies`, `get_named_cookie`, `add_cookie`, `delete_cookie`, `delete_all_cookies`, `set_storage_access`, `perform_actions`, `release_actions`, `set_permission`, `generate_test_report`, and WebAuthn's eight (`add_virtual_authenticator` and the others). Navigations, windows and prompts are Chrome's own methods.

A reference to an element is known to the session that it was given to, and to no other one. `navigator.webdriver` is true in a page from a session's first command until the session ends, as the standard has it. Nothing else of the domain shows in a page.

```js
const session = await page.createCDPSession();            // Puppeteer; Playwright: context.newCDPSession(page)
const found = await session.send("Crane.webDriverCommand", {
  command: "find_element",
  parameters: { using: "css selector", value: "button" },
});
await session.send("Crane.webDriverCommand", { command: "element_click", id: Object.values(found.value)[0] });
```

`crane-webdriver` is such a client. Firefox and Safari do WebDriver's commands themselves as well, and take them by a protocol of their own: Marionette, which geckodriver speaks, and the one of safaridriver. chromedriver has Chrome's methods and scripts in the page.

## Which service workers are registered

A page's session hears it in the protocol's own words, without a script in the page: after `ServiceWorker.enable` comes `ServiceWorker.workerRegistrationUpdated` with every registration of the page's browser context (`registrationId`, `scopeURL`, `isDeleted`), an empty list where there is none, and then once more for each that comes or goes, until `ServiceWorker.disable`. The first list has what is registered; Chrome's has what was deleted before as well.

Nothing else of that domain is there: not `workerVersionUpdated`, with what each worker does, and none of the commands by which a client has a worker start, stop, update or take a message. A service worker is a target of its own, which `Target.setAutoAttach` and `Target.attachToTarget` give a session on, and `Storage.clearDataForOrigin` with `service_workers` ends a site's registrations.
