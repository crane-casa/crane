
## 1. Introduction

*This section is non-normative.*

[Bluetooth Low Energy
(BLE)](https://www.bluetooth.com/what-is-bluetooth-technology/bluetooth-technology-basics/low-energy)
allows devices to broadcast advertisements to nearby
[observers](#observer). These
advertisements can contain small amounts of data of a variety of types
defined in
[\[BLUETOOTH-SUPPLEMENT6\]](#biblio-bluetooth-supplement6 "Supplement to the Bluetooth Core Specification Version 6").

For example, a beacon might announce that it's next to a particular
museum exhibit and is advertising with 1mW of power, which would let
nearby observers know their approximate distance to that exhibit.

This specification extends
[\[web-bluetooth\]](#biblio-web-bluetooth "Web Bluetooth")
to allow websites to receive these advertisements from nearby BLE
devices, with the user's permission.

### 1.1. Examples

To discover what iBeacons are nearby and measure their distance, a
website could use code like the following:

``` highlight
function recordNearbyBeacon(major, minor, pathLossVs1m) { ... }
navigator.bluetooth.requestLEScan({
 filters: [{manufacturerData: {0x004C: {dataPrefix: new Uint8Array([
 0x02, 0x15, // iBeacon identifier.
 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 // My beacon UUID.
 ])}}}],
 keepRepeatedDevices: true
}).then(() => {
 navigator.bluetooth.addEventListener('advertisementreceived', event => {
 let appleData = event.manufacturerData.get(0x004C);
 if (appleData.byteLength != 23) {
 // Isn't an iBeacon.
 return;
 }
 let major = appleData.getUint16(18, false);
 let minor = appleData.getUint16(20, false);
 let txPowerAt1m = -appleData.getInt8(22);
 let pathLossVs1m = txPowerAt1m - event.rssi;

 recordNearbyBeacon(major, minor, pathLossVs1m);
 });
})
```

## 2. Privacy considerations

*This section is non-normative.*

[Actively scanning](#active-scanning) for advertisements broadcasts a [device
address](#device-address) of
the scanning device. If the UA's Bluetooth system supports the [privacy
feature](#privacy-feature),
this address rotates periodically, which prevents remote radios from
tracking the user's device. However, if the UA's Bluetooth system does
not support the [privacy
feature](#privacy-feature),
this address is a stable unique identifier that's difficult to change.
To mitigate this, UAs should either use [passive
scanning](#passive-scanning),
use the [privacy feature in an
observer](#privacy-feature-in-an-observer), or warn the user that nearby devices will learn the
identity of their device.

The ambient advertisements in a user's area are unlikely to directly
include GPS coordinates, but are likely to contain unique identifiers
that could be manually correlated with particular physical locations or
with particular other people. Given that, the user needs to give
permission before a website gets access to nearby advertisements.

If a user has already given a site permission to know their location, it
might be ok to implicitly grant access to BLE advertisements. However,
BLE advertisements give away strictly less location information than
full
[\[geolocation\]](#biblio-geolocation "Geolocation")
access, so UAs should allow users to grant that intermediate level of
access.

BLE advertisements are usually fully public, since they're broadcast
unencrypted on 2.4GHz radio waves. However, it's possible that a user
would have a device broadcast private information in a radio-shielded
room. This is probably an inappropriate use for BLE advertisements, but
might argue for requiring explicit permission to scan, rather than
inferring it from having permission to get a geolocation.

## 3. Security considerations

*This section is non-normative.*

Because this API doesn't write anything, there are few if any security
implications. A device in a shielded room might broadcast
security-sensitive information, but we don't have any actual attack
scenarios for that.

## 4. Scanning for BLE advertisements

```
dictionary BluetoothLEScanOptions {
 sequence<BluetoothLEScanFilterInit> filters;
 boolean keepRepeatedDevices = false;
 boolean acceptAllAdvertisements = false;
};

partial interface Bluetooth {
 [SecureContext]
 Promise<BluetoothLEScan> requestLEScan(optional BluetoothLEScanOptions options = );
};
```

NOTE:
[`requestLEScan()`](#dom-bluetooth-requestlescan) summary

`navigator.bluetooth.`[`requestLEScan(options)`](#dom-bluetooth-requestlescan) starts scanning for BLE advertisements, asking the user
for permission if they haven't yet granted it.

Because this could show a prompt, it requires a [secure
context](https://html.spec.whatwg.org/multipage/webappapis.html#secure-context). Additionally, UAs are likely to require a [transient
user activation](https://html.spec.whatwg.org/#tracking-user-activation)
on its [relevant global
object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) when
[`requestLEScan`](#dom-bluetooth-requestlescan) is called.

Advertising events that
[match](#bluetoothlescanfilter-match) a
[`BluetoothLEScanFilter`](#bluetoothlescanfilter) in an active
[`BluetoothLEScan`](#bluetoothlescan) cause
[`advertisementreceived`](https://webbluetoothcg.github.io/web-bluetooth/#eventdef-bluetoothdeviceeventhandlers-advertisementreceived) events to be dispatched to the sending
[`BluetoothDevice`](index.html#bluetoothdevice). A filter matches if the advertisement includes data
equal to each present member. Usually, you'll only include one member in
each filter.

Normally scans will discard the second and subsequent advertisements
from a single device to save power. If you need to receive them, set
[`keepRepeatedDevices`] to `true`. Note that setting
[`keepRepeatedDevices`](#dom-bluetoothlescanoptions-keeprepeateddevices) to `false` doesn't guarantee you won't get redundant
events; it just allows the UA to save power by omitting them.

In the rare case that you want to receive every advertisement without
filtering them, use the
[`acceptAllAdvertisements`] field.

[`requestLEScan(``options``)`] method, when
invoked, MUST run the following steps:

1. Let `global` be
 [this](https://webidl.spec.whatwg.org/#this)'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global).

2. Let `document` be `global`'s [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

3. If `document` is not [allowed to
 use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use) the [policy-controlled
 feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) named `"bluetooth"`, return [a promise rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) a
 \"[`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

4. If
 `options`.[`acceptAllAdvertisements`](#dom-bluetoothlescanoptions-acceptalladvertisements) is `true`, and
 `options`.[`filters`](#dom-bluetoothlescanoptions-filters) is present, return [a promise rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) a
 \"[`TypeError`](https://tc39.github.io/ecma262/#sec-native-error-types-used-in-this-standard-typeerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 There's no need to include filters if all
 advertisements are being accepted.

5. If
 `options`.[`acceptAllAdvertisements`](#dom-bluetoothlescanoptions-acceptalladvertisements) is `false`, and
 `options`.[`filters`](#dom-bluetoothlescanoptions-filters) is either absent or empty, return [a promise
 rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) a
 [`TypeError`](https://tc39.github.io/ecma262/#sec-native-error-types-used-in-this-standard-typeerror).

 An empty set of filters wouldn't return any
 advertisements.

6. Let `filters` be
 [`Array.prototype.map`](https://tc39.github.io/ecma262/#sec-array.prototype.map)`.call(``options``.filters, filter=>new `[`BluetoothLEScanFilter`](#dom-bluetoothlescanfilter-bluetoothlescanfilter)`(filter))` if
 `options`.[`filters`](#dom-bluetoothlescanoptions-filters) is present, or an empty
 [`FrozenArray`](https://webidl.spec.whatwg.org/#idl-frozen-array) otherwise. If this throws an exception, return [a
 promise rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) that exception.

7. Let `scan` be a
 [new](https://webidl.spec.whatwg.org/#new)
 [`BluetoothLEScan`](#bluetoothlescan) instance whose fields are initialized as in the
 following table:
 Field
 Initial value
 [`filters`](#dom-bluetoothlescan-filters)
 `filters`
 [`keepRepeatedDevices`](#dom-bluetoothlescan-keeprepeateddevices)
 `options`.[`keepRepeatedDevices`](#dom-bluetoothlescanoptions-keeprepeateddevices)
 [`acceptAllAdvertisements`](#dom-bluetoothlescan-acceptalladvertisements)
 `options`.[`acceptAllAdvertisements`](#dom-bluetoothlescanoptions-acceptalladvertisements)
 [`active`](#dom-bluetoothlescan-active)
 `true`

8. Let `promise` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

9. Run the following steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).
 1. [(#scanning-permission) [Request permission to
 use](https://w3c.github.io/permissions/#dfn-request-permission-to-use)]

 ``` highlight
 {
 name: "bluetooth-le-scan",
 filters: options.filters,
 keepRepeatedDevices: options.keepRepeatedDevices,
 acceptAllAdvertisements: options.acceptAllAdvertisements,
 }
 ```

 This may require that this algorithm has a
 [transient
 activation](https://html.spec.whatwg.org/#tracking-user-activation)
 on its [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) when triggered.

 2. If the result is
 \"[`denied`](https://w3c.github.io/permissions/#dom-permissionstate-denied)\", [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [Bluetooth task
 source](https://webbluetoothcg.github.io/web-bluetooth/#bluetooth-task-source) given `global` to
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

 3. Ensure the UA is scanning for BLE advertisements in a mode that
 will receive at least all advertisements
 [matching](#bluetoothlescan-match) `scan` (in addition to any
 [`[[activeScans]]`](#dom-bluetooth-activescans-slot) set in the whole UA).

 (#issue-limit-scan-periods) Find wording that
 allows the UA to limit its scan to only certain periods of time,
 to save power.

 4. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [Bluetooth task
 source](https://webbluetoothcg.github.io/web-bluetooth/#bluetooth-task-source) given `global` to run the following
 steps.
 1. If the UA failed to start scanning,
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with one of the
 following errors, and abort these steps:

 The UA doesn't support scanning for advertisements
 : \"[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException)

 Bluetooth is turned off
 : \"[`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException)

 Other reasons
 : \"[`UnknownError`](https://webidl.spec.whatwg.org/#unknownerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException)
 2. Let `bluetooth` be `document`'s
 [associated
 Bluetooth](https://webbluetoothcg.github.io/web-bluetooth/#associated-bluetooth).
 3. Add `scan` to
 `bluetooth`.[`[[activeScans]]`](#dom-bluetooth-activescans-slot).
 4. [Resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with
 `scan`.

10. Return `promise`.

### 4.1. Controlling a BLE scan

```
[Exposed=Window, SecureContext]
interface BluetoothDataFilter {
 constructor(optional BluetoothDataFilterInit init = );
 readonly attribute ArrayBuffer dataPrefix;
 readonly attribute ArrayBuffer mask;
};

[Exposed=Window, SecureContext]
interface BluetoothManufacturerDataFilter {
 constructor(optional object init);
 readonly maplike<unsigned short, BluetoothDataFilter>;
};

[Exposed=Window, SecureContext]
interface BluetoothServiceDataFilter {
 constructor(optional object init);
 readonly maplike<UUID, BluetoothDataFilter>;
};

[Exposed=Window, SecureContext]
interface BluetoothLEScanFilter {
 constructor(optional BluetoothLEScanFilterInit init = );
 readonly attribute DOMString? name;
 readonly attribute DOMString? namePrefix;
 readonly attribute FrozenArray<UUID> services;
 readonly attribute BluetoothManufacturerDataFilter manufacturerData;
 readonly attribute BluetoothServiceDataFilter serviceData;
};

[Exposed=Window, SecureContext]
interface BluetoothLEScan {
 readonly attribute FrozenArray<BluetoothLEScanFilter> filters;
 readonly attribute boolean keepRepeatedDevices;
 readonly attribute boolean acceptAllAdvertisements;

 readonly attribute boolean active;

 undefined stop();
};
```

NOTE:
[`BluetoothLEScan`](#bluetoothlescan) members

[`BluetoothLEScan.stop()`](#dom-bluetoothlescan-stop) stops a previously-requested scan. Sites should do this
as soon as possible to avoid wasting power.

[`BluetoothLEScanFilter(``init``)`]
constructor, when invoked MUST perform the following steps:

1. Initialize all nullable fields to `null`.

2. If no member of `init` is present, throw a
 [`TypeError`](https://tc39.github.io/ecma262/#sec-native-error-types-used-in-this-standard-typeerror).

 A filter can't implicitly allow all advertisements.
 Use
 [`acceptAllAdvertisements`](#dom-bluetoothlescanoptions-acceptalladvertisements) to explicitly do it.

3. Initialize
 `this.`[`manufacturerData`](#dom-bluetoothlescanfilter-manufacturerdata) as
 `new BluetoothManufacturerDataFilter(``init``.`[`manufacturerData`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothlescanfilterinit-manufacturerdata)`)`.

4. Initialize
 `this.`[`serviceData`](#dom-bluetoothlescanfilter-servicedata) as
 `new BluetoothServiceDataFilter(``init``.`[`serviceData`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothlescanfilterinit-servicedata)`)`.

5. Initialize
 `this.`[`services`](#dom-bluetoothlescanfilter-services) as
 [`Array.prototype.map`](https://tc39.github.io/ecma262/#sec-array.prototype.map)`.call(``init``.`[`services`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothlescanfilterinit-services)`, service=>`[`BluetoothUUID.getService`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothuuid-getservice)`(service))` if
 `init``.`[`services`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothlescanfilterinit-services) is present, or an empty
 [`FrozenArray`](https://webidl.spec.whatwg.org/#idl-frozen-array) otherwise.

6. For each other present member in `init`, set `this`'s
 attribute with a matching identifier to the value of the member.

7. If any of the above calls threw an exception, propagate that
 exception from this constructor.

The [`stop()`] method, when
invoked, MUST perform the following steps:

1. Set
 `this.`[`active`](#dom-bluetoothlescan-active) to `false`.
2. Remove `this` from
 `navigator.bluetooth.`[`[[activeScans]]`](#dom-bluetooth-activescans-slot).
3. The UA SHOULD reconfigure or stop its BLE scan to save power while
 still receiving any advertisements that
 [match](#bluetoothlescan-match) any scan in any
 [`[[activeScans]]`](#dom-bluetooth-activescans-slot) set in the whole UA.

[`BluetoothManufacturerDataFilter(``init``)`]
constructor, when invoked, MUST perform the following steps:

1. If `init` is not present or
 `init``.`[`[[OwnPropertyKeys]]`](https://tc39.github.io/ecma262/#sec-ordinary-object-internal-methods-and-internal-slots-ownpropertykeys)`()` is empty, then `this` has no [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries). Abort these steps.
2. Let `canonicalInit` be the `manufacturerData` field of
 the result of
 [canonicalizing](https://webbluetoothcg.github.io/web-bluetooth/#bluetoothlescanfilterinit-canonicalizing) `{manufacturerData: ``init``}`. If this
 throws an exception, propagate that exception from this constructor
 and abort these steps.
3. `this`'s [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries) map from each `key` in
 `canonicalInit``.`[`[[OwnPropertyKeys]]`](https://tc39.github.io/ecma262/#sec-ordinary-object-internal-methods-and-internal-slots-ownpropertykeys)`()`, parsed as a base-10 integer, to its value of
 `new `[`BluetoothDataFilter`](#bluetoothdatafilter)`(``canonicalInit``[``key``])`.

[`BluetoothServiceDataFilter(``init``)`]
constructor, when invoked, MUST perform the following steps:

1. If `init` is not present or
 `init``.`[`[[OwnPropertyKeys]]`](https://tc39.github.io/ecma262/#sec-ordinary-object-internal-methods-and-internal-slots-ownpropertykeys)`()` is empty, then `this` has no [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries). Abort these steps.
2. Let `canonicalInit` be the `serviceData` field of the
 result of
 [canonicalizing](https://webbluetoothcg.github.io/web-bluetooth/#bluetoothlescanfilterinit-canonicalizing) `{serviceData: ``init``}`. If this
 throws an exception, propagate that exception from this constructor
 and abort these steps.
3. `this`'s [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries) map from each `key` in
 `canonicalInit``.`[`[[OwnPropertyKeys]]`](https://tc39.github.io/ecma262/#sec-ordinary-object-internal-methods-and-internal-slots-ownpropertykeys)`()`, to its value of
 `new `[`BluetoothDataFilter`](#bluetoothdatafilter)`(``canonicalInit``[``key``])`.

[`BluetoothDataFilter(``init``)`]
constructor, when invoked, MUST perform the following steps:

1. Let `canonicalInit` be the result of
 [canonicalizing](https://webbluetoothcg.github.io/web-bluetooth/#bluetoothdatafilterinit-canonicalizing) `init`. If this throws an exception,
 propagate that exception from this constructor and abort these
 steps.
2. Initialize
 `this.`[`dataPrefix`](#dom-bluetoothdatafilter-dataprefix) as a [read only
 ArrayBuffer](https://webbluetoothcg.github.io/web-bluetooth/#read-only-arraybuffer) whose contents are [a copy of the bytes
 held](https://heycam.github.io/webidl/#dfn-get-buffer-source-copy) by
 `canonicalInit``.`[`dataPrefix`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothdatafilterinit-dataprefix).
3. Initialize
 `this.`[`mask`](#dom-bluetoothdatafilter-mask) as a [read only
 ArrayBuffer](https://webbluetoothcg.github.io/web-bluetooth/#read-only-arraybuffer) whose contents are [a copy of the bytes
 held](https://heycam.github.io/webidl/#dfn-get-buffer-source-copy) by
 `canonicalInit``.`[`mask`](https://webbluetoothcg.github.io/web-bluetooth/#dom-bluetoothdatafilterinit-mask).

### 4.2. Handling Document Loss of Full Activity

Operations that initiate a scan for Bluetooth devices may only run in a
[fully
active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active)
[document](https://dom.spec.whatwg.org/#concept-document). When [full
activity](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active) is lost, scanning operations for that
[document](https://dom.spec.whatwg.org/#concept-document) need to be aborted.

When the user agent determines that a [associated
`Document`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window) of the [current settings
object](https://html.spec.whatwg.org/multipage/webappapis.html#current-settings-object)'s [relevant global
object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) is no longer [fully
active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active), it must run these steps:

1. [For
 each](https://infra.spec.whatwg.org/#map-iterate) `activeScan` in
 ` navigator.bluetooth.`[`[[activeScans]]`](#dom-bluetooth-activescans-slot), perform the following steps:

 1. Call
 `activeScan``.`[`stop()`](#dom-bluetoothlescan-stop).

### 4.3. Permission to scan

The [`"bluetooth-le-scan"`] [powerful
feature](https://w3c.github.io/permissions/#dfn-powerful-feature)'s permission-related algorithms and types are defined
as follows:

[permission descriptor type](https://w3c.github.io/permissions/#dfn-permission-descriptor-type)

: ```
 dictionary BluetoothLEScanPermissionDescriptor : PermissionDescriptor {
 // These match BluetoothLEScanOptions.
 sequence<BluetoothLEScanFilterInit> filters;
 boolean keepRepeatedDevices = false;
 boolean acceptAllAdvertisements = false;
 };
 ```

[permission result type](https://w3c.github.io/permissions/#dfn-permission-result-type)

: ```
 [Exposed=Window, SecureContext]
 interface BluetoothLEScanPermissionResult : PermissionStatus {
 attribute FrozenArray<BluetoothLEScan> scans;
 };
 ```

[permission query algorithm](https://w3c.github.io/permissions/#dfn-permission-query-algorithm)

: Given a
 [`BluetoothLEScanPermissionDescriptor`](#dictdef-bluetoothlescanpermissiondescriptor) `descriptor` and a
 [`BluetoothLEScanPermissionResult`](#bluetoothlescanpermissionresult) `result`:

 1. Update
 `result``.`[`state`](https://w3c.github.io/permissions/#dom-permissionstatus-state) to `descriptor`'s [permission
 state](https://w3c.github.io/permissions/#dfn-permission-state).

 2. If
 `result``.`[`state`](https://w3c.github.io/permissions/#dom-permissionstatus-state) is
 \"[`denied`](https://w3c.github.io/permissions/#dom-permissionstate-denied)\", set `result``.scans` to an empty
 [`FrozenArray`](https://webidl.spec.whatwg.org/#idl-frozen-array) and abort these steps.

 3. Update
 `result``.`[`scans`](#dom-bluetoothlescanpermissionresult-scans) to a new
 [`FrozenArray`](https://webidl.spec.whatwg.org/#idl-frozen-array) containing the elements of
 `navigator.bluetooth.`[`[[activeScans]]`](#dom-bluetooth-activescans-slot).

 (#issue-should-query-filter) Consider filtering
 the result to active scans that match the fields of the
 descriptor.

[permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: 1. For each `activeScan` in
 `navigator.bluetooth.`[`[[activeScans]]`](#dom-bluetooth-activescans-slot):
 1. If the [permission
 state](https://w3c.github.io/permissions/#dfn-permission-state) of

 ``` highlight
 {
 name: "bluetooth-le-scan",
 filters: activeScan.filters,
 keepRepeatedDevices: activeScan.keepRepeatedDevices
 }
 ```

 is not
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\", call
 `activeScan``.`[`stop()`](#dom-bluetoothlescan-stop).

## 5. Event handling

### 5.1. Responding to advertising events

When the UA receives an [advertising
event](#advertising-event)
`event` (consisting of an advertising packet and an optional
scan response), it MUST run the following steps:

1. Let `device` be the [Bluetooth
 device](https://webbluetoothcg.github.io/web-bluetooth/#bluetooth-device) that sent the advertising event.
2. For each
 [`Bluetooth`](https://webbluetoothcg.github.io/web-bluetooth/#bluetooth) instance `bluetooth` in the UA, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) on `bluetooth`'s [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object)'s [responsible event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#responsible-event-loop) to do the following sub-steps:
 1. Let `scans` be the set of
 [`BluetoothLEScan`](#bluetoothlescan)s in
 `bluetooth``.`[`[[activeScans]]`](#dom-bluetooth-activescans-slot) that
 [match](#bluetoothlescan-match) `event`.
 2. If `scans` is empty, abort these sub-steps.
 3. Note: the user's [permission to scan](#scanning-permission)
 likely indicates that they intend newly-discovered devices to
 appear in
 [\"bluetooth\"](https://webbluetoothcg.github.io/web-bluetooth/#permissiondef-bluetooth)'s [extra permission
 data](https://w3c.github.io/permissions/#dfn-extra-permission-data), but possibly with
 [`mayUseGATT`](https://webbluetoothcg.github.io/web-bluetooth/#dom-allowedbluetoothdevice-mayusegatt) set to `false`.
 4. [Get the `BluetoothDevice`
 representing](https://webbluetoothcg.github.io/web-bluetooth/#get-the-bluetoothdevice-representing) `device` inside
 `bluetooth`, and let `deviceObj` be the
 result.
 5. Add each
 [`BluetoothLEScan`](#bluetoothlescan) in `scans` to
 `deviceObj``.`[`[[returnedFromScans]]`](#dom-bluetoothdevice-returnedfromscans-slot).
 6. [Fire an `advertisementreceived`
 event](https://webbluetoothcg.github.io/web-bluetooth/#fire-an-advertisementreceived-event) for `event` at
 `deviceObj`.

An advertising event `event` [matches] a
[`BluetoothLEScan`](#bluetoothlescan) `scan` if the following steps return
`match`:

1. `scan``.acceptAllAdvertisements` is `false` and
 `event` doesn't
 [match](#bluetoothlescanfilter-match) any filter in
 `scan``.`[`filters`](#dom-bluetoothlescan-filters), return `no match`.
2. If
 `scan``.`[`keepRepeatedDevices`](#dom-bluetoothlescan-keeprepeateddevices) is `false`, there is a
 [`BluetoothDevice`](index.html#bluetoothdevice) `device` that represents the [same
 Bluetooth
 device](https://webbluetoothcg.github.io/web-bluetooth/#same-bluetooth-device) as the one that sent `event`, and
 `device``.`[`[[returnedFromScans]]`](#dom-bluetoothdevice-returnedfromscans-slot) includes `scan`, the UA MAY return
 `no match`.
3. Return `match`.

An advertising event `event`
[matches] a
[`BluetoothLEScanFilter`](#bluetoothlescanfilter) `filter` if all of the following conditions
hold:

- If `filter``.name` is non-`null`, `event` has a
 [Local Name](#local-name) equal
 to `filter``.name`.

 A [Shortened Local
 Name](#shortened-local-name) can match a
 [`name`](#dom-bluetoothlescanfilter-name) filter.

- If `filter``.namePrefix` is non-`null`, `event`
 has a [Local Name](#local-name),
 and `filter``.namePrefix` is a prefix of it.

- For each `uuid` in `filter``.services`, some
 [Service UUID](#service-uuid)
 in `event` is equal to `uuid`.

- For each (`id`, `filter`) in
 `filter``.manufacturerData`'s [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries), some [Manufacturer Specific
 Data](#manufacturer-specific-data) in `event` has a Company Identifier Code
 of `id`, and whose array of bytes
 [matches](https://webbluetoothcg.github.io/web-bluetooth/#bluetoothdatafilterinit-matches) `filter`.

- For each (`uuid`, `filter`) in
 `filter``.serviceData`'s [map
 entries](https://webidl.spec.whatwg.org/#dfn-map-entries), some [Service
 Data](#service-data) in
 `event` has a UUID whose 128-bit representation is
 `uuid`, and whose array of bytes
 [matches](https://webbluetoothcg.github.io/web-bluetooth/#bluetoothdatafilterinit-matches) `filter`.

## 6. Changes to existing interfaces

Instances of
[`Bluetooth`](https://webbluetoothcg.github.io/web-bluetooth/#bluetooth) additionally have the following internal slots:

Internal Slot

Initial Value

Description (non-normative)

[`[[activeScans]]`]

An empty set of
[`BluetoothLEScan`](#bluetoothlescan) instances.

The contents of this set will have
[`active`](#dom-bluetoothlescan-active) equal to `true`.

Instances of
[`BluetoothDevice`](index.html#bluetoothdevice) additionally have the following internal slots:

Internal Slot

Initial Value

Description (non-normative)

[`[[returnedFromScans]]`]

An empty set of
[`BluetoothLEScan`](#bluetoothlescan) objects.

Used to implement
[`keepRepeatedDevices`](#dom-bluetoothlescanoptions-keeprepeateddevices).

## 7. Terminology and conventions

This specification uses a few conventions and several terms from other
specifications. This section lists those and links to their primary
definitions.

When an algorithm in this specification uses a name defined in this or
another specification, the name MUST resolve to its initial value,
ignoring any changes that have been made to the name in the current
execution environment. For example, when the
[`requestLEScan()`](#dom-bluetooth-requestlescan) algorithm says to call
[`Array.prototype.map`](https://tc39.github.io/ecma262/#sec-array.prototype.map)`.call(``options``.filters, filter=>new `[`BluetoothLEScanFilter`](#dom-bluetoothlescanfilter-bluetoothlescanfilter)`(filter))`, this MUST apply the
[`Array.prototype.map`](https://tc39.github.io/ecma262/#sec-array.prototype.map) algorithm defined in
[\[ECMAScript\]](#biblio-ecmascript "ECMAScript Language Specification")
with `options``.filters` as its `this` parameter and
`filter=>new `[`BluetoothLEScanFilter`](#dom-bluetoothlescanfilter-bluetoothlescanfilter)`(filter)` as its `callbackfn` parameter, regardless of
any modifications that have been made to `window`, `Array`,
`Array.prototype`, `Array.prototype.map`, `Function`,
`Function.prototype`, `BluetoothLEScanFilter`, or other objects.

[\[BLUETOOTH42\]](#biblio-bluetooth42 "BLUETOOTH SPECIFICATION Version 4.2")

: 1. Architecture & Terminology Overview
 A. General Description
 1. Overview of Bluetooth Low Energy Operation (defines
 [advertising events])
 2. Core System Package \[Host volume\]
 A. Generic Access Profile
 1. Profile Overview
 1. Profile Roles
 1. Roles when Operating over an LE Physical
 Transport
 1. [Observer] Role
 2. Security Aspects --- LE Physical Transport
 1. [Privacy Feature]
 1. [Privacy Feature in an
 Observer]
 3. Core System Package \[Low Energy Controller volume\]
 A. Link Layer Specification
 1. General Description
 1. [Device Address]
 2. Air Interface Packets
 1. Advertising Channel PDU
 1. Advertising PDUs
 1. ADV_IND
 2. ADV_DIRECT_IND
 3. ADV_NONCONN_IND
 4. ADV_SCAN_IND
 3. Air Interface Protocol
 1. Non-Connected States
 1. Scanning State
 1. [Passive Scanning]
 2. [Active Scanning]

[\[BLUETOOTH-SUPPLEMENT6\]](#biblio-bluetooth-supplement6 "Supplement to the Bluetooth Core Specification Version 6")

: A. Data Types Specification
 1. Data Types Definitions and Formats
 1. [Service UUID]
 2. [Local Name] also defines [Shortened
 Local Name] and Complete Local Name
 3. [Manufacturer Specific Data]
 4. [Service Data]
