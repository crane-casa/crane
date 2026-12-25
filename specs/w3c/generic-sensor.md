## 1. Introduction

Increasingly, sensor data is used in application development to enable
new use cases such as geolocation, counting steps or head-tracking. This
is especially true on mobile devices where new sensors are added
regularly.

Exposing sensor data to the Web has so far been both slow-paced and
ad-hoc. Few sensors are already exposed to the Web. When they are, it is
often in ways that limit their possible use cases (for example by
exposing abstractions that are too
[high-level](#high-level) and which
don't perform well enough). APIs also vary greatly from one sensor to
the next which increases the cognitive burden of Web application
developers and slows development.

The goal of the Generic Sensor API is to promote consistency across
sensor APIs, enable advanced use cases thanks to performant
[low-level](#low-level) APIs, and
increase the pace at which new sensors can be exposed to the Web by
simplifying the specification and implementation processes.

A comprehensive list of concrete sensors that are based on Generic
Sensor API, applicable use cases, and code examples can be found in
[\[GENERIC-SENSOR-USECASES\]](#biblio-generic-sensor-usecases "Sensor Use Cases")
and
[\[MOTION-SENSORS\]](#biblio-motion-sensors "Motion Sensors Explainer")
explainer documents.

## 2. Scope

*This section is non-normative*.

The scope of this specification is currently limited to specifying
primitives which enable exposing data from [device
sensors](#concept-device-sensor).

Exposing remote sensors or sensors found on personal area networks (e.g.
Bluetooth) is out of scope. As work in these areas mature, it is
possible that common, lower-level primitives be found, in which case
this specification will be updated accordingly. This should have little
to no effects on implementations, however.

This specification also does not currently expose a sensor discovery
API. This is because the limited number of sensors currently available
to user agents does not warrant such an API. Using feature detection,
such as described in [§ 3 A note on Feature Detection of Hardware
Features](#feature-detection), is good enough for now. A subsequent
version of this specification might specify such an API, and the current
API has been designed with this in mind.

## 3. A note on Feature Detection of Hardware Features

*This section is non-normative.*

Feature detection is an established Web development best practice.
Resources on the topic are plentiful on and offline and the purpose of
this section is not to discuss it further, but rather to put it in the
context of detecting hardware-dependent features.

Consider the below feature detection examples:

This simple example illustrates how to
check whether the User Agent exposes an interface for a particular
sensor type. To handle errors in a robust manner, please refer to [this
example](#robust-example).

``` highlight
if (typeof Gyroscope === "function") {
 // run in circles...
}

if ("ProximitySensor" in window) {
 // watch out!
}

if (window.AmbientLightSensor) {
 // go dark...
}

// etc.
```

All of these tell you something about the presence and possible
characteristics of an API. They do not tell you anything, however, about
whether that API is actually connected to a real hardware sensor,
whether that sensor works, if its still connected, or even whether the
user is going to allow you to access it. Note you can check the latter
using the Permissions API
[\[PERMISSIONS\]](#biblio-permissions "Permissions").

In an ideal world, information about the underlying status would be
available upfront. The problem with this is twofold. First, getting this
information out of the hardware is costly, in both performance and
battery time, and would sit in the critical path. Secondly, the status
of the underlying hardware can evolve over time. The user can revoke
permission, the connection to the sensor be severed, the operating
system may decide to limit sensor usage below a certain battery
threshold, etc.

Therefore, an effective strategy is to combine feature detection, which
checks whether an API for the sought-after sensor actually exists, and
defensive programming which includes:

1. checking for error thrown when instantiating a
 [`Sensor`](#sensor) object,

2. listening to errors emitted by it,

3. handling all of the above graciously so that the user's experience
 is enhanced by the possible usage of a sensor, not degraded by its
 absence.

The following snippet illustrates how an
Accelerometer sensor can be created in a robust manner. Web application
may choose different options for error handling, for example, show
notification, choose different sensor type or fallback to other API.

``` highlight
let accelerometer = null;
try {
 accelerometer = new Accelerometer({ frequency: 10 });
 accelerometer.addEventListener('error', event => {
 // Handle runtime errors.
 if (event.error.name === 'NotAllowedError') {
 console.log('Permission to access sensor was denied.');
 } else if (event.error.name === 'NotReadableError' ) {
 console.log('Cannot connect to the sensor.');
 }
 });
 accelerometer.addEventListener('reading', () => reloadOnShake(accelerometer));
 accelerometer.start();
} catch (error) {
 // Handle construction errors.
 if (error.name === 'SecurityError') {
 console.log('Sensor construction was blocked by the Permissions Policy.');
 } else if (error.name === 'ReferenceError') {
 console.log('Sensor is not supported by the User Agent.');
 } else {
 throw error;
 }
}
```

## 4. Security and privacy considerations

The judgement on how to communicate to the user the known
[threats](#main-privacy-security-threats) is up to the implementer. The
implementation of the [mitigations](#mitigation-strategies) is
mandatory, however.

[Sensor readings](#sensor-reading) are sensitive data and could become a subject of
various attacks from malicious Web pages. Before discussing the
mitigation strategies we briefly enumerate the main types of the
[sensor](#concept-device-sensor)'s privacy and security threats. The
[\[MOBILESENSORS\]](#biblio-mobilesensors "Mobile Sensors and Context-Aware Computing")
categorizes main threats into [location tracking](#location-tracking),
[eavesdropping](#eavesdropping), [keystroke
monitoring](#keystroke-monitoring), [device
fingerprinting](#device-fingerprinting), and [user
identification](#user-identifying). This categorization is a good fit
for this specification.

The risk of successful attack can increase when
[sensors](#concept-device-sensor) are used with each other, in combination with other
functionality, or when used over time, specifically with the risk of
correlation of data and user identification through fingerprinting. Web
application developers using these JavaScript APIs should consider how
this information might be correlated with other information and the
privacy risks that might be created. The potential risks of collection
of such data over a longer period of time should also be considered.

Variations in [sensor
readings](#sensor-reading) as
well as event firing rates offer the possibility of fingerprinting to
identify users. User agents may reduce the risk by limiting event rates
available to web application developers.

Minimizing the accuracy of a sensor's readout generally decreases the
risk of fingerprinting. User agents should not provide unnecessarily
verbose readouts of sensors data. Each [sensor
type](#sensor-type) should be
assessed individually.

If the same JavaScript code using the API can be used simultaneously in
different window contexts on the same device it may be possible for that
code to correlate the user across those two contexts, creating
unanticipated tracking mechanisms.

User agents should consider providing the user an indication of when the
[sensor](#concept-device-sensor) is used and allowing the user to disable it.
Additionally, user agents may consider allowing the user to verify past
and current sensor use patterns.

Web application developers that use
[sensors](#concept-device-sensor) should perform a privacy impact assessment of their
application taking all aspects of their application into consideration.

Ability to detect a full working set of sensors on a device can form an
identifier and could be used for fingerprinting.

A combination of selected sensors can potentially be used to form an out
of band communication channel between devices.

Sensors can potentially be used in cross-device linking and tracking of
a user.

### 4.1. Types of privacy and security threats

*This section is non-normative.*

#### 4.1.1. Location Tracking

Under this type of threat, the attacks use [sensor
readings](#sensor-reading) to
locate the device without using GPS or any other location sensors. For
example, accelerometer data can be used to infer the location of
smartphones by using statistical models to obtain estimated trajectory,
then map matching algorithms can be used to obtain predicted location
points (within a 200-m
radius)[\[MOBILESENSORS\]](#biblio-mobilesensors "Mobile Sensors and Context-Aware Computing").

#### 4.1.2. Eavesdropping

Recovering speech from gyroscope
[readings](#sensor-reading) is
an example of eavesdropping attack. See
[\[GYROSPEECHRECOGNITION\]](#biblio-gyrospeechrecognition "Gyrophone: Recognizing Speech from Gyroscope Signals").

#### 4.1.3. Keystroke Monitoring

Many user inputs can be inferred from [sensor
readings](#sensor-reading),
this includes a wide range of attacks on user PINs, passwords, and lock
patterns (and even touch actions such as click, scroll, and zoom) using
motion sensors. These attacks normally train a machine learning
algorithm to discover such information about the users. See
[\[STEALINGPINSVIASENSORS\]](#biblio-stealingpinsviasensors "Stealing PINs via mobile sensors: actual risk versus user perception").

#### 4.1.4. Device Fingerprinting

Sensors can provide information that can uniquely identify the device
using those sensors. Every concrete sensor model has minor manufacturing
imperfections and differences that will be unique for this model. These
manufacturing variations and imperfections can be used to fingerprint
the device
[\[ACCELPRINT\]](#biblio-accelprint "AccelPrint: Imperfections of Accelerometers Make Smartphones Trackable")
[\[MOBILESENSORS\]](#biblio-mobilesensors "Mobile Sensors and Context-Aware Computing").

#### 4.1.5. User Identifying

[Sensor readings](#sensor-reading) can be used to identify the user, for example via
inferring individual walking patterns from smartphone or wearable device
motion sensors\' data.

### 4.2. Mitigation Strategies

*This section is non-normative.*

This section gives a high-level presentation of some of the mitigation
strategies specified in the normative sections of this specification.

#### 4.2.1. Secure Context

[Sensor readings](#sensor-reading) are explicitly flagged by the Secure Contexts
specification
[\[POWERFUL-FEATURES\]](#biblio-powerful-features "Secure Contexts")
as a high-value target for network attackers. Thus all interfaces
defined by this specification or [extension
specifications](#extension-specification) are only available within a [secure
context](https://html.spec.whatwg.org/multipage/webappapis.html#secure-context).

#### 4.2.2. Permissions Policy

To avoid the privacy risk of sharing [sensor
readings](#sensor-reading)
with contexts unfamiliar to the user, [sensor
readings](#sensor-reading) are
only available for the
[documents](https://dom.spec.whatwg.org/#clone-a-node-document) which are [allowed to
use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use) the [policy-controlled
features](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) for the given [sensor
type](#sensor-type). See
[\[PERMISSIONS-POLICY\]](#biblio-permissions-policy "Permissions Policy")
for more details.

#### 4.2.3. Focused Area

[Sensor readings](#sensor-reading) are only available for an [active
document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document) if the [focus and origin
check](#focus-and-origin-check) on it returns true.

This is done in order to mitigate the risk of a skimming attack against
the
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable) containing an element which has [gained
focus](https://html.spec.whatwg.org/multipage/interaction.html#gains-focus), for example when the user carries out an in-game
purchase using a third party payment service from within an iframe.

#### 4.2.4. Visibility State

[Sensor readings](#sensor-reading) are only available for the [active
documents](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document) whose [visibility
state](https://html.spec.whatwg.org/multipage/interaction.html#visibility-state) is \"visible\".

#### 4.2.5. Permissions API

Access to [sensor readings](#sensor-reading) are controlled by the Permissions API
[\[PERMISSIONS\]](#biblio-permissions "Permissions").

### 4.3. Mitigation strategies applied on a case by case basis

Each [sensor type](#sensor-type)
will need to be assessed individually, taking into account the use cases
it enables and its particular threat profile. While some of the below
mitigation strategies are effective for certain sensors, they might also
hinder or altogether prevent certain use cases.

 These mitigation strategies can be applied constantly
or temporarily, for example when the user is carrying out specific
actions, when other APIs which are known to amplify the level of the
threat are in use, etc.

#### 4.3.1. Limit maximum sampling frequency

User agents and [extension
specifications](#extension-specification) may mitigate certain threats by defining a [sensor
type](#sensor-type)'s [maximum
sampling
frequency](#sensor-type-maximum-sampling-frequency).

What upper limit to choose depends on the [sensor
type](#sensor-type), the kind of
threats the user agent is trying to protect against, the expected
resources of the attacker, etc.

Limiting the [maximum sampling
frequency](#sensor-type-maximum-sampling-frequency) prevents use cases which rely on low latency or high
data density.

#### 4.3.2. Stop the sensor altogether

This is obviously a last-resort solution, but it can be extremely
effective if it's temporal, for example to prevent password skimming
attempts when the user is entering credentials on a different origin
([\[rfc6454\]](#biblio-rfc6454 "The Web Origin Concept"))
or in a different application.

#### 4.3.3. Limit number of delivered readings

An alternative to [limiting the maximum sampling
frequency](#limit-max-frequency) is to limit the number of [sensor
readings](#sensor-reading)
delivered to Web application developer, regardless of the [sampling
frequency](#sampling-frequency). This allows use cases which have low latency
requirement to increase the [sampling
frequency](#sampling-frequency) without increasing the amount of data provided.

Discarding intermediary readings prevents certain use cases, such as
those relying on certain kinds of filters.

#### 4.3.4. Reduce accuracy

Reducing the accuracy of [sensor
readings](#sensor-reading) or
sensor [reading
timestamps](#reading-timestamp) might also help mitigate certain threats, thus user
agents should not provide unnecessarily verbose readouts of sensors
data.

Implementations of concrete sensors may define a [threshold check
algorithm](#threshold-check-algorithm) so that new readings that do not differ enough from the
[latest readings](#latest-reading) are discarded.

Implementations of concrete sensors may define a [reading quantization
algorithm](#reading-quantization-algorithm) to reduce the accuracy of the [sensor
readings](#sensor-reading)
received from a [device
sensor](#concept-device-sensor).

 These two mitigation measures often complement each
other. An implementation that only executes the [threshold check
algorithm](#threshold-check-algorithm) might expose readings that are too precise, while an
implementation that only rounds readings up may provide attackers with
information about more precise readings when raw readings are rounded to
different values.

 Inaccuracies will further increase for operations
carried out on the [sensor
readings](#sensor-reading),
or time deltas calculated from the
[timestamps](#reading-timestamp). So, this mitigation strategy can affect certain use
cases.

 While adding random bias to [sensor
readings](#sensor-reading)
has similar effects, it shouldn't be used in practice as it is easy to
filter out the added noise.

#### 4.3.5. Keep the user informed about API use

User agents may choose to keep the user informed about current and past
use of the API.

 This does not imply keeping a log of the actual [sensor
readings](#sensor-reading)
which would have issues of its own.

## 5. Concepts

### 5.1. Sensors

The term [device sensor] refers to a device's underlying physical
sensor instance.

A [device
sensor](#concept-device-sensor) measures a physical quantities and provides a
corresponding [sensor reading] which is a source of information about the
environment.

Each [sensor reading](#sensor-reading) is composed of the values of the physical quantity
measured by the [device
sensor](#concept-device-sensor) at time `t`~`n`~ which is called
the [reading timestamp].

If the [device
sensor](#concept-device-sensor) performs a spatial measurement (e.g. acceleration,
angular velocity), it must be resolved in a [local coordinate
system] that represents a reference frame for the [device
sensor](#concept-device-sensor)'s [sensor
readings](#sensor-reading). A
[device sensor](#concept-device-sensor) that provides such [sensor
readings](#sensor-reading) is
referred to as [spatial sensor].

A [spatial sensor](#spatial-sensor) can be uniaxial, biaxial, or triaxial, depending on the
number of orthogonal axes in which it can perform simultaneous
measurements.

Scalar physical quantities (e.g. temperature) do not require a [local
coordinate
system](#local-coordinate-system) for resolution.

The [local coordinate
system](#local-coordinate-system) normally used in a mobile device is a Cartesian
coordinate system, which is defined relative to the device's screen, so
that X and Y axes are parallel to the screen dimentions and Z axis is
perpendicular to the screen surface.

The term [platform sensor] refers to platform interfaces, with which
the user agent interacts to obtain [sensor
readings](#sensor-reading)
for a single [sensor type](#sensor-type) originated from one or more [device
sensors](#concept-device-sensor).

[Platform
sensor](#concept-platform-sensor) can be defined by the underlying platform (e.g. in a
native sensors framework) or by the user agent, if it has a direct
access to [device
sensor](#concept-device-sensor).

From the implementation perspective [platform
sensor](#concept-platform-sensor) can be treated as a software proxy for the
corresponding [device
sensor](#concept-device-sensor). It is possible to have multiple [platform
sensors](#concept-platform-sensor) simultaneously interacting with the same [device
sensor](#concept-device-sensor) if the underlying platform suppports it.

In simple cases, a [platform
sensor](#concept-platform-sensor) corresponds to a single [device
sensor](#concept-device-sensor), but if the provided [sensor
readings](#sensor-reading)
are a product of [sensor fusion](#sensor-fusion) performed in software, the [platform
sensor](#concept-platform-sensor) corresponds to a set of [device
sensors](#concept-device-sensor) involved in the [sensor
fusion](#sensor-fusion)
process.

Discrepancies between a [sensor
reading](#sensor-reading) and
the corresponding physical quantity being measured are corrected through
[calibration]
that can happen at manufacturing time. Some sensors can require dynamic
calibration to compensate unknown discrepancies.

 [Platform
sensors](#concept-platform-sensor) created through [sensor
fusion](#sensor-fusion) are
sometimes called virtual or synthetic sensors. However, the
specification doesn't make any practical distinction between them.

### 5.2. Sensor Types

Different [sensor types](#sensor-type) measure different physical quantities such as
temperature, air pressure, heart-rate, or luminosity.

For the purpose of this specification we distinguish between
[high-level](#high-level) and
[low-level](#low-level) [sensor
types](#sensor-type).

[Sensor types](#sensor-type)
which are characterized by their implementation are referred to as
[low-level]
sensors. For example a Gyroscope is a
[low-level](#low-level) [sensor
type](#sensor-type).

Sensors named after their
[readings](#sensor-reading),
regardless of the implementation, are said to be
[high-level]
sensors. For instance, geolocation sensors provide information about the
user's location, but the precise means by which this data is obtained is
purposefully left opaque (it could come from a GPS chip, network cell
triangulation, wifi networks, etc. or any combination of the above) and
depends on various, implementation-specific heuristics.
[High-level](#high-level) sensors
are generally the fruits of applying algorithms to
[low-level](#low-level)
sensors---​for example, a pedometer can be built using only the output of
a gyroscope---​or of [sensor
fusion](#sensor-fusion).

That said, the distinction between
[high-level](#high-level) and
[low-level](#low-level) [sensor
types](#sensor-type) is somewhat
arbitrary and the line between the two is often blurred. For instance, a
barometer, which measures air pressure, would be considered
[low-level](#low-level) for most
common purposes, even though it is the product of the [sensor
fusion](#sensor-fusion) of
resistive piezo-electric pressure and temperature sensors. Exposing the
sensors that compose it would serve no practical purpose; who cares
about the temperature of a piezo-electric sensor? A pressure-altimeter
would probably fall in the same category, while a nondescript
altimeter---​which could get its data from either a barometer or a GPS
signal---​would clearly be categorized as a
[high-level](#high-level) [sensor
type](#sensor-type).

Because the distinction is somewhat blurry, extensions to this
specification (see [§ 10 Extensibility](#extensibility)) are encouraged
to provide domain-specific definitions of
[high-level](#high-level) and
[low-level](#low-level) sensors for
the given [sensor types](#sensor-type) they are targeting.

[Sensor readings](#sensor-reading) from different [sensor
types](#sensor-type) can be
combined together through a process called [sensor
fusion].
This process provides [higher-level](#high-level) or more accurate data (often at the cost of increased
latency). For example, the
[readings](#sensor-reading)
of a triaxial magnetometer needs to be combined with the
[readings](#sensor-reading)
of an accelerometer to provide a correct bearing.

Smart sensors and sensor hubs have built-in compute resources which
allow them to carry out [calibration](#calibration) and [sensor
fusion](#sensor-fusion) at the
hardware level, freeing up CPU resources and lowering battery
consumption in the process.

[Sensor fusion](#sensor-fusion)
can also be carried out in software if it cannot be performed at the
hardware level or if an application-specific
[fusion](#sensor-fusion)
algorithm is required.

### 5.3. Default sensor

The Generic Sensor API is designed to make the most common use cases
straightforward while still enabling more complex use cases.

Most of devices deployed today do not carry more than one [device
sensor](#concept-device-sensor) providing [sensor
readings](#sensor-reading) of
the same [type](#sensor-type).
The use cases which require a set of similar [device
sensors](#concept-device-sensor) are rare and generally limited to specific [sensor
types](#sensor-type), such as
multiple accelerometers in 2-in-1 laptops.

The API therefore makes it easy to interact with the device's default
(and often unique)
[sensor](#concept-device-sensor) for each [type](#sensor-type) simply by instantiating the corresponding
[`Sensor`](#sensor) subclass.

Indeed, without specific information identifying a particular
[sensor](#concept-device-sensor) of a given [type](#sensor-type), the [default sensor] is chosen by the user agent.

If the underlying platform provides an interface to find the [default
sensor](#default-sensor), the
user agent must choose the sensor offered by the platform, otherwise the
user agent itself defines which of the
[sensors](#concept-device-sensor) present on the device is the [default
sensor](#default-sensor).

Listening to the default accelerometer
changes:

``` highlight
let sensor = new Accelerometer({ frequency: 30 });

sensor.onreading = () => { ... }
sensor.start();
```

 Extensions to this specification may choose not to
define a [default sensor](#default-sensor) when doing so wouldn't make sense. For example, it does
not make sense to explicitly define a default
[sensor](#concept-device-sensor) for geolocation [sensor
type](#sensor-type) as the
implementation of its interface can use multiple backends.

In cases where multiple [device
sensors](#concept-device-sensor) corresponding to the same
[type](#sensor-type) may coexist
on the same device, specification extension will have to define ways to
uniquely identify each one.

For example checking the pressure of
the left rear tire:

``` highlight
var sensor = new DirectTirePressureSensor({ position: "rear", side: "left" });
sensor.onreading = _ => console.log(sensor.pressure);
sensor.start();
```

### 5.4. Sampling Frequency and Reporting Frequency

For the purpose of this specification, a [platform
sensor](#concept-platform-sensor)'s [sampling frequency] is defined as a frequency at
which a [platform
sensor](#concept-platform-sensor) obtains [sensor
readings](#sensor-reading)
from the underlying [device
sensor](#concept-device-sensor). The way such [sensor
readings](#sensor-reading)
are obtained is
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined).

The [platform
sensor](#concept-platform-sensor)'s [sampling
frequency](#sampling-frequency) may not correspond to the [device
sensor](#concept-device-sensor)'s actual sampling rate, which, for the purpose of this
specification, is opaque.

 System-level APIs for [sensor
readings](#sensor-reading)
and the underlying hardware interface to the sensors themselves may be
built for polling or events. For a polling-based [device
sensor](#concept-device-sensor), the [platform
sensor](#concept-platform-sensor)'s [sampling
frequency](#sampling-frequency) would be the rate at which a new reading is requested
from the system or hardware. For an event-based [device
sensor](#concept-device-sensor), a [platform
sensor](#concept-platform-sensor) provides a requested sampling frequency to the system
or hardware, and events are generated at that frequency or below. Events
may not be generated if the sensor reading has not changed.

A [device
sensor](#concept-device-sensor) may provide bounds for the sampling frequency value it
can accept from a [platform
sensor](#concept-platform-sensor) in the form of a [minimum sampling
frequency] and a [maximum
sampling frequency]. A
[platform
sensor](#concept-platform-sensor)'s [sampling
frequency](#sampling-frequency) must not be less than the [device
sensor](#concept-device-sensor)'s [minimum sampling
frequency](#device-sensor-minimum-sampling-frequency) or greater than its [maximum sampling
frequency](#device-sensor-maximum-sampling-frequency).

A [platform
sensor](#concept-platform-sensor)'s [sampling
frequency](#sampling-frequency) is determined based on the provided
[`[[frequency]]`](#dom-sensor-frequency-slot) of the
[items](https://infra.spec.whatwg.org/#list-item) in its
[set](https://infra.spec.whatwg.org/#ordered-set) of [activated sensor
objects](#activated-sensor-objects). The calculation is
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined), but the outcome value must lie within the bounds set
by the [platform
sensor](#concept-platform-sensor)'s [sensor type](#sensor-type)'s
[minimum](#sensor-type-minimum-sampling-frequency) and
[maximum](#sensor-type-maximum-sampling-frequency) sampling frequencies and its [device
sensor](#concept-device-sensor)'s
[minimum](#device-sensor-minimum-sampling-frequency) and
[maximum](#device-sensor-maximum-sampling-frequency) sampling frequencies.

 For example, the user agent may estimate the [sampling
frequency](#sampling-frequency) as a Least Common Denominator (LCD) for a set of
provided
[`[[frequency]]`](#dom-sensor-frequency-slot) capped by [sampling
frequency](#sampling-frequency) bounds defined by the underlying platform.

The [reporting frequency] for a concrete
[`Sensor`](#sensor) object is
defined as a frequency at which the \"reading\" event is
[fired](https://dom.spec.whatwg.org/#concept-event-fire) at this object.

A [`Sensor`](#sensor) object
cannot access new [readings](#sensor-reading) at a higher rate than the user agent obtains them from
the underlying platform, therefore the [reporting
frequency](#reporting-frequency) can never exceed a [platform
sensor](#concept-platform-sensor)'s [sampling
frequency](#sampling-frequency), which in turn can never exceed a [device
sensor](#concept-device-sensor)'s [maximum sampling
frequency](#device-sensor-maximum-sampling-frequency) (when specified).

The [reporting
frequency](#reporting-frequency) differs from the
[`Sensor`](#sensor)'s
[`[[frequency]]`](#dom-sensor-frequency-slot) in cases such as:

- the requested
 [`[[frequency]]`](#dom-sensor-frequency-slot) lies outside the bounds returned by invoking [get a
 platform sensor's sampling
 bounds](#get-a-platform-sensors-sampling-bounds) with [`Sensor`](#sensor)'s associated [platform
 sensor](#concept-platform-sensor).

- the operating system and/or the [device
 sensor](#concept-device-sensor) automatically discard readings that do not differ
 enough (in absolute or relative terms) from the previously reported
 ones via a hardware or operating system filter.

- the [`Sensor`](#sensor)
 instance's associated [sensor
 type](#sensor-type)'s
 [threshold check
 algorithm](#threshold-check-algorithm) fails and the [platform
 sensor](#concept-platform-sensor)'s [latest
 readings](#latest-reading)
 are not updated.

### 5.5. Conditions to expose sensor readings

The user agent [can expose sensor readings] to a
[`Document`](https://dom.spec.whatwg.org/#document) `document` if and only if all of the
following are true:

- `document`'s [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object) is a [secure
 context](https://html.spec.whatwg.org/multipage/webappapis.html#secure-context).

- `document`'s [visibility
 state](https://html.spec.whatwg.org/multipage/interaction.html#visibility-state) is \"visible\".

- The [focus and origin
 check](#focus-and-origin-check) on `document` returns true.

- [Specific conditions]: [Extension
 specifications](#extension-specification) may add new conditions to this list to have stricter
 requirements for their sensor types.

 In addition to the conditions above, it is important to
note that [`Sensor`](#sensor)
subclasses invoke the [check sensor policy-controlled
features](#check-sensor-policy-controlled-features) operation in their constructors, and [§ 7.1.7
Sensor.start()](#sensor-start) invokes [request sensor
access](#request-sensor-access). Together, these checks correspond to the mitigation
strategies described in [§ 4.2 Mitigation
Strategies](#mitigation-strategies).

 In order to release hardware resources, the user agent
can request underlying [platform
sensor](#concept-platform-sensor) to suspend notifications about newly available readings
until it [can expose sensor
readings](#can-expose-sensor-readings).

## 6. Model

### 6.1. Sensor Type

A [sensor type] must have the following associated data:

- One or more [extension sensor
 interfaces](#extension-sensor-interface).

- A
 [non-empty](https://infra.spec.whatwg.org/#list-is-empty) [ordered
 set](https://infra.spec.whatwg.org/#ordered-set) of associated [powerful feature
 names](https://w3c.github.io/permissions/#dfn-name) referred to as [sensor permission
 names].

 Multiple [sensor
 types](#sensor-type) may share
 the same
 [name](https://w3c.github.io/permissions/#dfn-name).

- A
 [non-empty](https://infra.spec.whatwg.org/#list-is-empty) [ordered
 set](https://infra.spec.whatwg.org/#ordered-set) of associated [policy-controlled
 feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) tokens referred to as [sensor feature
 names].

- A [permission revocation
 algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm).

- A [minimum sampling frequency], a
 positive number. It is either
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) or defined by an [extension
 specification](#extension-specification). If both are set, the largest value is used.

- A [maximum sampling frequency], a
 positive number. It is either
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) or defined by an [extension
 specification](#extension-specification). If both are set, the smallest value is used.

The [minimum sampling
frequency](#sensor-type-minimum-sampling-frequency) must not be greater than the [maximum sampling
frequency](#sensor-type-maximum-sampling-frequency).

A [sensor type](#sensor-type)
may have the following associated data:

- A [default sensor](#default-sensor).

- A [threshold check algorithm], which takes as arguments two
 separate [sensor readings](#sensor-reading) and determines if they differ enough to cause a
 [platform
 sensor](#concept-platform-sensor)'s [latest
 reading](#latest-reading)
 map to be updated.

- A [reading quantization algorithm], which takes a [sensor
 reading](#sensor-reading)
 and returns a less accurate [sensor
 reading](#sensor-reading).

- A [virtual sensor
 type](#virtual-sensor-type).

### 6.2. Sensor

The current [browsing
context](https://html.spec.whatwg.org/multipage/document-sequences.html#browsing-context)'s [platform
sensor](#concept-platform-sensor) must have:

- An associated
 [set](https://infra.spec.whatwg.org/#ordered-set) of [activated sensor
 objects], which is initially
 [empty](https://infra.spec.whatwg.org/#list-is-empty);

- An associated [latest reading]
 [map](https://infra.spec.whatwg.org/#ordered-map), which holds the latest available [sensor
 readings](#sensor-reading).

- An associated [sensor type](#sensor-type).

Any time a new [sensor
reading](#sensor-reading) for
a [platform
sensor](#concept-platform-sensor) is obtained and if the user agent [can expose sensor
readings](#can-expose-sensor-readings) to the current
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document), the user agent invokes [update latest
reading](#update-latest-reading) with the [platform
sensor](#concept-platform-sensor) and the [sensor
reading](#sensor-reading) as
arguments.

The [latest reading](#latest-reading)
[map](https://infra.spec.whatwg.org/#ordered-map) contains an
[entry](https://infra.spec.whatwg.org/#map-entry) whose
[key](https://infra.spec.whatwg.org/#map-key) is \"timestamp\" and whose
[value](https://infra.spec.whatwg.org/#map-value) is a high resolution timestamp that estimates the
[reading timestamp](#reading-timestamp) expressed in milliseconds as an [unsafe current
time](https://w3c.github.io/hr-time/#monotonic-clock-unsafe-current-time).

[Latest reading](#latest-reading)\[\"timestamp\"\] is initially set to null, unless the
[latest reading](#latest-reading)
[map](https://infra.spec.whatwg.org/#ordered-map) caches a previous
[reading](#sensor-reading).

The other
[entries](https://infra.spec.whatwg.org/#map-entry) of the [latest
reading](#latest-reading)
[map](https://infra.spec.whatwg.org/#ordered-map) hold the values of the different quantities measured by
the [platform
sensor](#concept-platform-sensor). The
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) of these
[entries](https://infra.spec.whatwg.org/#map-entry) must match the
[attribute](https://webidl.spec.whatwg.org/#dfn-attribute)
[identifier](https://webidl.spec.whatwg.org/#dfn-identifier) defined by the [sensor
type](#sensor-type)'s associated
[extension sensor
interface](#extension-sensor-interface). The return value of the
[attribute](https://webidl.spec.whatwg.org/#dfn-attribute) getter is easily obtained by invoking [get value from
latest
reading](#get-value-from-latest-reading) with the object implementing the [extension sensor
interface](#extension-sensor-interface) and the
[attribute](https://webidl.spec.whatwg.org/#dfn-attribute)
[identifier](https://webidl.spec.whatwg.org/#dfn-identifier) as arguments.

The
[value](https://infra.spec.whatwg.org/#map-value) of all [latest
reading](#latest-reading)
[entries](https://infra.spec.whatwg.org/#map-entry) is initially set to null.

To [get a platform sensor's sampling
bounds] given a [platform
sensor](#concept-platform-sensor) `platformSensor`:

1. Let `minimumFrequency` be `platformSensor`'s
 [sensor type](#sensor-type)'s [minimum sampling
 frequency](#sensor-type-minimum-sampling-frequency).

2. If `platformSensor`'s connected [device
 sensor](#concept-device-sensor) has a [minimum sampling
 frequency](#device-sensor-minimum-sampling-frequency), set `minimumFrequency` to the maximum
 of `minimumFrequency` and this value.

3. Let `maximumFrequency` be `platformSensor`'s
 [sensor type](#sensor-type)'s [maximum sampling
 frequency](#sensor-type-maximum-sampling-frequency).

4. If `platformSensor`'s connected [device
 sensor](#concept-device-sensor) has a [maximum sampling
 frequency](#device-sensor-maximum-sampling-frequency), set `maximumFrequency` to the minimum
 of `maximumFrequency` and this value.

5. Return a
 [tuple](https://infra.spec.whatwg.org/#tuple) (`minimumFrequency`,
 `maximumFrequency`).

This example illustrates a possible implementation of the described
[Model](#model).

In the diagram below several
[activated](#activated-sensor-objects) [`Sensor`](#sensor) objects from two different [browsing
contexts](https://html.spec.whatwg.org/multipage/document-sequences.html#browsing-context) interact with a single [device
sensor](#concept-device-sensor).

![Generic Sensor
Model](images/generic_sensor_model.png){srcset="images/generic_sensor_model.svg"}

The [`Sensor`](#sensor) object
in \"idle\" [state](#sensor-lifecycle) is not among the [platform
sensor](#concept-platform-sensor)'s [activated sensor
objects](#activated-sensor-objects) and thus it does not interact with the [device
sensor](#concept-device-sensor).

In this example there is a [platform
sensor](#concept-platform-sensor) instance per [browsing
context](https://html.spec.whatwg.org/multipage/document-sequences.html#browsing-context).

The [latest reading](#latest-reading)
[map](https://infra.spec.whatwg.org/#ordered-map) is shared between
[`Sensor`](#sensor) objects
from the same
[context](https://html.spec.whatwg.org/multipage/document-sequences.html#browsing-context) and is updated at a rate equal to the requested
[sampling frequency](#sampling-frequency) of the corresponding [platform
sensor](#concept-platform-sensor).

## 7. API

### 7.1. The Sensor Interface

```
[SecureContext, Exposed=(DedicatedWorker, Window)]
interface Sensor : EventTarget {
 readonly attribute boolean activated;
 readonly attribute boolean hasReading;
 readonly attribute DOMHighResTimeStamp? timestamp;
 undefined start();
 undefined stop();
 attribute EventHandler onreading;
 attribute EventHandler onactivate;
 attribute EventHandler onerror;
};

dictionary SensorOptions {
 double frequency;
};
```

A [`Sensor`](#sensor) object
has an associated [platform
sensor](#concept-platform-sensor).

Concrete [`Sensor`](#sensor)
objects also have an associated [sensor
type](#sensor-type), which is
the [sensor type](#sensor-type)
that has their
[interface](https://webidl.spec.whatwg.org/#dfn-interface) among its [extension sensor
interfaces](#extension-sensor-interface).

The [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) for the
[tasks](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) mentioned in this specification is the [sensor task
source].

In the following example, firstly, we
check whether the user agent has permission to access [sensor
readings](#sensor-reading),
then we construct accelerometer sensor and add [event
listeners](https://dom.spec.whatwg.org/#concept-event-listener) to get
[events](https://dom.spec.whatwg.org/#concept-event) for [platform
sensor](#concept-platform-sensor) activation, error conditions and notifications about
newly available [sensor
readings](#sensor-reading).
The example measures and logs maximum total acceleration of a device
hosting the [platform
sensor](#concept-platform-sensor).

The [event handler event
types](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type) for the corresponding [Sensor
Interface](#the-sensor-interface)'s [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers) attributes are defined in [Event
handlers](#event-handlers) section.

``` highlight
navigator.permissions.query({ name: 'accelerometer' }).then(result => {
 if (result.state === 'denied') {
 console.log('Permission to use accelerometer sensor is denied.');
 return;
 }

 let acl = new Accelerometer({frequency: 30});
 let max_magnitude = 0;
 acl.addEventListener('activate', () => console.log('Ready to measure.'));
 acl.addEventListener('error', error => console.log(`Error: ${error.name}`));
 acl.addEventListener('reading', () => {
 let magnitude = Math.hypot(acl.x, acl.y, acl.z);
 if (magnitude > max_magnitude) {
 max_magnitude = magnitude;
 console.log(`Max magnitude: ${max_magnitude} m/s2`);
 }
 });
 acl.start();
});
```

#### 7.1.1. Sensor lifecycle

!(data:image/svg+xml;base64,PHN2ZyBoZWlnaHQ9Ijc5cHQiIHZpZXdib3g9IjAuMDAgMC4wMCAzNTEuMDAgNzguNTEiIHdpZHRoPSIzNTFwdCIgeG1sbnM9Imh0dHA6Ly93d3cudzMub3JnLzIwMDAvc3ZnIj4KICAgIDxnIGNsYXNzPSJncmFwaCIgdHJhbnNmb3JtPSJzY2FsZSgxIDEpIHJvdGF0ZSgwKSB0cmFuc2xhdGUoNCA3NC41MTIyKSI+CiAgICAgPHRpdGxlPlNlbnNvciBsaWZlY3ljbGU8L3RpdGxlPgogICAgIDxnIGNsYXNzPSJub2RlIj4KICAgICAgPHRpdGxlPmlkbGU8L3RpdGxlPgogICAgICA8cGF0aCBkPSJNOTYuOTk3LC02NEM5Ni45OTcsLTY0IDY2Ljk5NywtNjQgNjYuOTk3LC02NCA2MC45OTcsLTY0IDU0Ljk5NywtNTggNTQuOTk3LC01MiA1NC45OTcsLTUyIDU0Ljk5NywtMzYgNTQuOTk3LC0zNiA1NC45OTcsLTMwIDYwLjk5NywtMjQgNjYuOTk3LC0yNCA2Ni45OTcsLTI0IDk2Ljk5NywtMjQgOTYuOTk3LC0yNCAxMDIuOTk3LC0yNCAxMDguOTk3LC0zMCAxMDguOTk3LC0zNiAxMDguOTk3LC0zNiAxMDguOTk3LC01MiAxMDguOTk3LC01MiAxMDguOTk3LC01OCAxMDIuOTk3LC02NCA5Ni45OTcsLTY0IiBmaWxsPSJ3aGl0ZSIgc3Ryb2tlPSJibGFjayIgLz4KICAgICAgPHRleHQgdGV4dC1hbmNob3I9Im1pZGRsZSIgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoMCwtMikiIHg9IjgxLjk5NyIgeT0iLTQxLjIiPmlkbGU8L3RleHQ+CiAgICAgPC9nPgogICAgIDxnIGNsYXNzPSJub2RlIj4KICAgICAgPHRpdGxlPmFjdGl2YXRpbmc8L3RpdGxlPgogICAgICA8cGF0aCBkPSJNMjE0Ljk5NywtNjRDMjE0Ljk5NywtNjQgMTU2Ljk5NywtNjQgMTU2Ljk5NywtNjQgMTUwLjk5NywtNjQgMTQ0Ljk5NywtNTggMTQ0Ljk5NywtNTIgMTQ0Ljk5NywtNTIgMTQ0Ljk5NywtMzYgMTQ0Ljk5NywtMzYgMTQ0Ljk5NywtMzAgMTUwLjk5NywtMjQgMTU2Ljk5NywtMjQgMTU2Ljk5NywtMjQgMjE0Ljk5NywtMjQgMjE0Ljk5NywtMjQgMjIwLjk5NywtMjQgMjI2Ljk5NywtMzAgMjI2Ljk5NywtMzYgMjI2Ljk5NywtMzYgMjI2Ljk5NywtNTIgMjI2Ljk5NywtNTIgMjI2Ljk5NywtNTggMjIwLjk5NywtNjQgMjE0Ljk5NywtNjQiIGZpbGw9IndoaXRlIiBzdHJva2U9ImJsYWNrIiAvPgogICAgICA8dGV4dCB0ZXh0LWFuY2hvcj0ibWlkZGxlIiB0cmFuc2Zvcm09InRyYW5zbGF0ZSgwLC0yKSIgeD0iMTg1Ljk5NyIgeT0iLTQxLjIiPmFjdGl2YXRpbmc8L3RleHQ+CiAgICAgPC9nPgogICAgIDxnIGNsYXNzPSJlZGdlIj4KICAgICAgPHRpdGxlPmlkbGUtJmd0O2FjdGl2YXRpbmc8L3RpdGxlPgogICAgICA8cGF0aCBkPSJNMTA5LC0zOC4wMjk2QzExNi44OTEsLTM3LjQ5NDYgMTI1Ljg0MiwtMzcuMjM0OSAxMzQuNzYyLC0zNy4yNTA3IiBmaWxsPSJub25lIiBzdHJva2U9ImJsYWNrIiAvPgogICAgICA8cG9seWdvbiBmaWxsPSJibGFjayIgcG9pbnRzPSIxNDQuNzYyLC0zNy4zODU1IDEzNC43MDIsLTQxLjc1MDIgMTM5Ljc2MiwtMzcuMzE4IDEzNC43NjMsLTM3LjI1MDYgMTM0Ljc2MywtMzcuMjUwNiAxMzQuNzYzLC0zNy4yNTA2IDEzOS43NjIsLTM3LjMxOCAxMzQuODIzLC0zMi43NTEgMTQ0Ljc2MiwtMzcuMzg1NSAxNDQuNzYyLC0zNy4zODU1IiBzdHJva2U9ImJsYWNrIj48L3BvbHlnb24+CiAgICAgIDx0ZXh0IHRleHQtYW5jaG9yPSJtaWRkbGUiIHRyYW5zZm9ybT0idHJhbnNsYXRlKDAsLTQpIiB4PSIxMzMuNTc2IiB5PSItMjAuOTEyMSI+c3RhcnQoKTwvdGV4dD4KICAgICAgPHRleHQgdGV4dC1hbmNob3I9Im1pZGRsZSIgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoMCwtNCkiIHg9IjEzMy41NzYiIHk9Ii0yMC45MTIxIj5zdGFydCgpPC90ZXh0PgogICAgIDwvZz4KICAgICA8ZyBjbGFzcz0iZWRnZSI+CiAgICAgIDx0aXRsZT5hY3RpdmF0aW5nLSZndDtpZGxlPC90aXRsZT4KICAgICAgPHBhdGggZD0iTTE0NC43NjIsLTUwLjYxNDVDMTM2LjMwMiwtNTAuODMwNCAxMjcuNDI4LC01MC43ODgzIDExOS4xMjksLTUwLjQ4ODMiIGZpbGw9Im5vbmUiIHN0cm9rZT0iYmxhY2siIC8+CiAgICAgIDxwb2x5Z29uIGZpbGw9ImJsYWNrIiBwb2ludHM9IjEwOSwtNDkuOTcwNCAxMTkuMjE3LC00NS45ODcgMTEzLjk5MywtNTAuMjI1OCAxMTguOTg3LC01MC40ODExIDExOC45ODcsLTUwLjQ4MTEgMTE4Ljk4NywtNTAuNDgxMSAxMTMuOTkzLC01MC4yMjU4IDExOC43NTcsLTU0Ljk3NTMgMTA5LC00OS45NzA0IDEwOSwtNDkuOTcwNCIgc3Ryb2tlPSJibGFjayI+PC9wb2x5Z29uPgogICAgICA8dGV4dCB0ZXh0LWFuY2hvcj0ibWlkZGxlIiB0cmFuc2Zvcm09InRyYW5zbGF0ZSgwLC00KSIgeD0iMTE5LjY1NiIgeT0iLTU5LjMxMjIiPgogICAgICAgICAgICAgICAgb25lcnJvcgogICAgICAgICAgICA8L3RleHQ+CiAgICAgPC9nPgogICAgIDxnIGNsYXNzPSJub2RlIj4KICAgICAgPHRpdGxlPmFjdGl2YXRlZDwvdGl0bGU+CiAgICAgIDxwYXRoIGQ9Ik0zMzAuOTk3LC00MEMzMzAuOTk3LC00MCAyNzQuOTk3LC00MCAyNzQuOTk3LC00MCAyNjguOTk3LC00MCAyNjIuOTk3LC0zNCAyNjIuOTk3LC0yOCAyNjIuOTk3LC0yOCAyNjIuOTk3LC0xMiAyNjIuOTk3LC0xMiAyNjIuOTk3LC02IDI2OC45OTcsLTAgMjc0Ljk5NywtMCAyNzQuOTk3LC0wIDMzMC45OTcsLTAgMzMwLjk5NywtMCAzMzYuOTk3LC0wIDM0Mi45OTcsLTYgMzQyLjk5NywtMTIgMzQyLjk5NywtMTIgMzQyLjk5NywtMjggMzQyLjk5NywtMjggMzQyLjk5NywtMzQgMzM2Ljk5NywtNDAgMzMwLjk5NywtNDAiIGZpbGw9IndoaXRlIiBzdHJva2U9ImJsYWNrIiAvPgogICAgICA8dGV4dCB0ZXh0LWFuY2hvcj0ibWlkZGxlIiB0cmFuc2Zvcm09InRyYW5zbGF0ZSgwLC0yKSIgeD0iMzAyLjk5NyIgeT0iLTE3LjIiPmFjdGl2YXRlZDwvdGV4dD4KICAgICA8L2c+CiAgICAgPGcgY2xhc3M9ImVkZ2UiPgogICAgICA8dGl0bGU+YWN0aXZhdGluZy0mZ3Q7YWN0aXZhdGVkPC90aXRsZT4KICAgICAgPHBhdGggZD0iTTIyNy4yMTgsLTM1LjYwNkMyMzUuNTA1LC0zMy44NzY2IDI0NC4zMTksLTMyLjAzNyAyNTIuODgxLC0zMC4yNTA0IiBmaWxsPSJub25lIiBzdHJva2U9ImJsYWNrIiAvPgogICAgICA8cG9seWdvbiBmaWxsPSJibGFjayIgcG9pbnRzPSIyNjIuNzY3LC0yOC4xODcxIDI1My44OTgsLTM0LjYzNTIgMjU3Ljg3MywtMjkuMjA4NiAyNTIuOTc4LC0zMC4yMzAxIDI1Mi45NzgsLTMwLjIzMDEgMjUyLjk3OCwtMzAuMjMwMSAyNTcuODczLC0yOS4yMDg2IDI1Mi4wNTksLTI1LjgyNSAyNjIuNzY3LC0yOC4xODcxIDI2Mi43NjcsLTI4LjE4NzEiIHN0cm9rZT0iYmxhY2siPjwvcG9seWdvbj4KICAgICA8L2c+CiAgICAgPGcgY2xhc3M9ImVkZ2UiPgogICAgICA8dGl0bGU+YWN0aXZhdGVkLSZndDtpZGxlPC90aXRsZT4KICAgICAgPHBhdGggZD0iTTI2Mi43NCwtMTcuMzgyOUMyNDQuNTkzLC0xNi4xNzMxIDIyNi45OTcsLTE1IDIyNi45OTcsLTE1IDIyNi45OTcsLTE1IDE0NC45OTcsLTE1IDE0NC45OTcsLTE1IDE0NC45OTcsLTE1IDEzMi4zNDEsLTIwLjkxOTkgMTE4LjQ2NSwtMjcuNDEwMyIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJibGFjayIgLz4KICAgICAgPHBvbHlnb24gZmlsbD0iYmxhY2siIHBvaW50cz0iMTA5LjI5MSwtMzEuNzAxNCAxMTYuNDQyLC0yMy4zODgzIDExMy44MiwtMjkuNTgyOSAxMTguMzQ5LC0yNy40NjQ1IDExOC4zNDksLTI3LjQ2NDUgMTE4LjM0OSwtMjcuNDY0NSAxMTMuODIsLTI5LjU4MjkgMTIwLjI1NSwtMzEuNTQwNiAxMDkuMjkxLC0zMS43MDE0IDEwOS4yOTEsLTMxLjcwMTQiIHN0cm9rZT0iYmxhY2siPjwvcG9seWdvbj4KICAgICAgPHRleHQgdGV4dC1hbmNob3I9Im1pZGRsZSIgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoMCwtNCkiIHg9IjIwMCIgeT0iNSI+PGEgaHJlZj0iI3NlbnNvci1zdG9wIj5zdG9wKCk8L2E+IC8gPGEgaHJlZj0iI3NlbnNvci1vbmVycm9yIj5vbmVycm9yPC9hPjwvdGV4dD4KICAgICA8L2c+CiAgICAgPGcgY2xhc3M9Im5vZGUiPgogICAgICA8dGl0bGU+c3RhcnQ8L3RpdGxlPgogICAgICA8ZWxsaXBzZSBjeD0iMTEuOTk3IiBjeT0iLTQ0IiBmaWxsPSJibGFjayIgcng9IjciIHJ5PSI3IiBzdHJva2U9ImJsYWNrIj48L2VsbGlwc2U+CiAgICAgPC9nPgogICAgIDxnIGNsYXNzPSJlZGdlIj4KICAgICAgPHRpdGxlPnN0YXJ0LSZndDtpZGxlPC90aXRsZT4KICAgICAgPHBhdGggZD0iTTE5LjI3MjQsLTQ0QzI1LjI3NTQsLTQ0IDM0Ljg0NjEsLTQ0IDQ0LjY3NjcsLTQ0IiBmaWxsPSJub25lIiBzdHJva2U9ImJsYWNrIiAvPgogICAgICA8cG9seWdvbiBmaWxsPSJibGFjayIgcG9pbnRzPSI1NC44NzY2LC00NCA0NC44NzY3LC00OC41MDAxIDQ5Ljg3NjYsLTQ0IDQ0Ljg3NjYsLTQ0LjAwMDEgNDQuODc2NiwtNDQuMDAwMSA0NC44NzY2LC00NC4wMDAxIDQ5Ljg3NjYsLTQ0IDQ0Ljg3NjYsLTM5LjUwMDEgNTQuODc2NiwtNDQgNTQuODc2NiwtNDQiIHN0cm9rZT0iYmxhY2siPjwvcG9seWdvbj4KICAgICAgPHRleHQgdGV4dC1hbmNob3I9Im1pZGRsZSIgdHJhbnNmb3JtPSJ0cmFuc2xhdGUoMCwtNCkiIHg9IjI5LjUiIHk9Ii01Mi4xMzMzIj5jb25zdHJ1Y3Q8L3RleHQ+CiAgICAgPC9nPgogICAgPC9nPgogICA8L3N2Zz4=)

 The nodes in the diagram above represent the states of
a [`Sensor`](#sensor) object
and they should not be confused with the possible states of the
underlying [platform
sensor](#concept-platform-sensor) or [device
sensor](#concept-device-sensor).

#### 7.1.2. Sensor garbage collection

A [`Sensor`](#sensor) object
whose
[`[[state]]`](#dom-sensor-state-slot) is \"activating\" must not be garbage collected if
there are any event listeners registered for \"activated\" events,
\"reading\" events, or \"error\" events.

A [`Sensor`](#sensor) object
whose
[`[[state]]`](#dom-sensor-state-slot) is \"activated\" must not be garbage collected if there
are any event listeners registered for \"reading\" events, or \"error\"
events.

When a [`Sensor`](#sensor)
object whose
[`[[state]]`](#dom-sensor-state-slot) is \"activated\" or \"activating\" is garbage
collected, the user agent must invoke [deactivate a sensor
object](#deactivate-a-sensor-object) with this object as argument.

#### 7.1.3. Sensor internal slots

Instances of [`Sensor`](#sensor) are created with the internal slots described in the
following table:

Internal Slot

Description (non-normative)

[`[[state]]`]

The current state of the [`Sensor`](#sensor) object which is one of \"idle\", \"activating\", or
\"activated\". It is initially \"idle\".

[`[[frequency]]`]

A double representing frequency in Hz that is used to calculate the
[sampling frequency](#sampling-frequency) for the associated [platform
sensor](#concept-platform-sensor) and to define the upper bound of the [reporting
frequency](#reporting-frequency) for this [`Sensor`](#sensor) object. It is initially null.

[`[[lastEventFiredAt]]`]

The high resolution timestamp of the latest [sensor
reading](#sensor-reading)
that was sent to observers of the
[`Sensor`](#sensor) object,
expressed in milliseconds that passed since the [time
origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-time-origin). It is initially null.

[`[[pendingReadingNotification]]`]

A boolean which indicates whether the observers need to be notified
after a new [sensor reading](#sensor-reading) was reported. It is initially false.

#### 7.1.4. Sensor.activated

[`activated`](#dom-sensor-activated) getter steps are:

1. If [this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) is \"activated\", return true.

2. Otherwise, return false.

#### 7.1.5. Sensor.hasReading

[`hasReading`](#dom-sensor-hasreading) getter steps are:

1. Let `timestamp` be the result of invoking [get value from
 latest
 reading](#get-value-from-latest-reading) with
 [this](https://webidl.spec.whatwg.org/#this) and \"timestamp\" as arguments.

2. If `timestamp` is not null, return true.

3. Otherwise, return false.

#### 7.1.6. Sensor.timestamp

[`timestamp`](#dom-sensor-timestamp) getter steps are:

1. Let `global` be
 [this](https://webidl.spec.whatwg.org/#this)'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global).

2. Let `unsafeTimestamp` be the result of invoking [get
 value from latest
 reading](#get-value-from-latest-reading) with
 [this](https://webidl.spec.whatwg.org/#this) and \"timestamp\" as arguments.

3. If `unsafeTimestamp` is null, return null.

4. Otherwise, return [relative high resolution
 time](https://w3c.github.io/hr-time/#dfn-relative-high-resolution-time) with `unsafeTimestamp` and
 `global`.

#### 7.1.7. Sensor.start()

The [`start()`](#dom-sensor-start) method steps are:

1. If [this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) is either \"activating\" or \"activated\", then
 return.

2. Set [this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) to \"activating\".

3. Run these sub-steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. Let `permissionState` be the result of invoking
 [request sensor
 access](#request-sensor-access) with
 [this](https://webidl.spec.whatwg.org/#this) as argument.

 2. If `permissionState` is \"denied\", then:

 1. Let `e` be the result of
 [creating](https://webidl.spec.whatwg.org/#dfn-create-exception) a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Queue a task to run [notify
 error](#notify-error)
 with
 [this](https://webidl.spec.whatwg.org/#this) and `e` as arguments.

 3. Return.

 3. Let `connected` be the result of invoking [connect to
 sensor](#connect-to-sensor) with
 [this](https://webidl.spec.whatwg.org/#this) and
 [this](https://webidl.spec.whatwg.org/#this)'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) as argument.

 4. If `connected` is false, then

 1. Let `e` be the result of
 [creating](https://webidl.spec.whatwg.org/#dfn-create-exception) a
 \"[`NotReadableError`](https://webidl.spec.whatwg.org/#notreadableerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Queue a task to run [notify
 error](#notify-error) with
 [this](https://webidl.spec.whatwg.org/#this) and `e` as arguments.

 3. Return.

 5. Invoke [activate a sensor
 object](#activate-a-sensor-object) with
 [this](https://webidl.spec.whatwg.org/#this) as argument.

#### 7.1.8. Sensor.stop()

The [`stop()`](#dom-sensor-stop) method steps are:

1. If [this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) is \"idle\", then return.

2. Set [this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) to \"idle\".

3. Run these sub-steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. Invoke [deactivate a sensor
 object](#deactivate-a-sensor-object) with
 [this](https://webidl.spec.whatwg.org/#this) as argument.

#### 7.1.9. Sensor.onreading

[`onreading`](#dom-sensor-onreading) is an
[`EventHandler`](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler) which is called to notify that new
[reading](#sensor-reading) is
available.

#### 7.1.10. Sensor.onactivate

[`onactivate`](#dom-sensor-onactivate) is an
[`EventHandler`](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler) which is called when
[this](https://webidl.spec.whatwg.org/#this).[`[[state]]`](#dom-sensor-state-slot) transitions from \"activating\" to \"activated\".

#### 7.1.11. Sensor.onerror

[`onerror`](#dom-sensor-onerror) is an
[`EventHandler`](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler) which is called whenever an error in an abstract or IDL
operation cannot be handled synchronously.

#### 7.1.12. Event handlers

The following are the [event
handlers](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers) (and their corresponding [event handler event
types](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type)) that must be supported as attributes by the objects
implementing the [`Sensor`](#sensor) interface:

event handler

event handler event type

**`onreading`**

`reading`

**`onactivate`**

`activate`

**`onerror`**

`error`

### 7.2. The SensorErrorEvent Interface

```
[SecureContext, Exposed=(DedicatedWorker, Window)]
interface SensorErrorEvent : Event {
 constructor(DOMString type, SensorErrorEventInit errorEventInitDict);
 readonly attribute DOMException error;
};

dictionary SensorErrorEventInit : EventInit {
 required DOMException error;
};
```

[`SensorErrorEvent`](#sensorerrorevent) instances are constructed by following the steps
described in
[`Event`](https://dom.spec.whatwg.org/#event)'s
[constructor](https://dom.spec.whatwg.org/#concept-event-constructor).

The [`error`] attribute
must return the value it was initialized to. It represents the
[`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) object passed to
[`SensorErrorEventInit`](#dictdef-sensorerroreventinit).

## 8. Abstract Operations

### 8.1. Initialize a sensor object

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

: `options`, a
 [`SensorOptions`](#dictdef-sensoroptions) dictionary instance.

output

: None

1. [For
 each](https://infra.spec.whatwg.org/#map-iterate) `key` → `value` of
 `options`

 1. If the associated [supported sensor
 options](#supported-sensor-options) [does not
 contain](https://infra.spec.whatwg.org/#list-contain) `key`

 1. [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 \"[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

2. If
 `options`\[\"[`frequency`](#dom-sensoroptions-frequency)\"\]
 [exists](https://infra.spec.whatwg.org/#map-exists), then

 1. Set
 `sensor_instance`.[`[[frequency]]`](#dom-sensor-frequency-slot) to
 `options`\[\"[`frequency`](#dom-sensoroptions-frequency)\"\].

 There is no guarantee that the requested
 `options`\[\"[`frequency`](#dom-sensoroptions-frequency)\"\] can be respected. See [§ 5.4
 Sampling Frequency and Reporting
 Frequency](#concepts-sampling-and-reporting-frequencies) for
 constraints that may be applied.

### 8.2. Check sensor policy-controlled features

: `sensor_type`, a [sensor
 type](#sensor-type).

output

: True if all of the associated [sensor feature
 names](#sensor-feature-names) are [allowed to
 use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use), false otherwise.

1. Let `feature_names` be the `sensor_type`'s
 associated [sensor feature
 names](#sensor-feature-names).

2. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `feature_name` of
 `feature_names`,

 1. If [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document) is not [allowed to
 use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use) the [policy-controlled
 feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) named `feature_name`, then:

 1. Return false.

3. Return true.

### 8.3. Connect to sensor

: `sensor`, a [`Sensor`](#sensor) object.

: `global`, a [global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#global-object).

output

: True if `sensor` was associated with a [platform
 sensor](#concept-platform-sensor), false otherwise.

1. Let `platformSensor` be null.

2. Let `type` be `sensor`'s associated [sensor
 type](#sensor-type).

3. Let `virtualSensorType` be `sensor`'s
 associated [virtual sensor
 type](#virtual-sensor-type), or null if it is not set.

4. Let `topLevelTraversable` be `global`'s
 [navigable](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-navigable)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-top).

5. If `virtualSensorType` is not null and
 `topLevelTraversable`'s [virtual sensor
 mapping](#virtual-sensor-mapping)
 [contains](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`:

 1. Let `virtualSensor` be
 `topLevelTraversable`'s [virtual sensor
 mapping](#virtual-sensor-mapping)\[`virtualSensorType`\].

 2. If `virtualSensor`'s [can provide readings
 flag](#virtual-sensor-can-provide-readings-flag) is true, set `platformSensor` to a
 [platform
 sensor](#concept-platform-sensor) corresponding to `virtualSensor`.

 If the [can provide readings
 flag](#virtual-sensor-can-provide-readings-flag) is false, `platformSensor` will
 remain null and this algorithm will return false.

6. Otherwise:

 1. If the device has a single [device
 sensor](#concept-device-sensor) which can provide
 [readings](#sensor-reading) for `type`, then

 1. Set `platformSensor` to a [platform
 sensor](#concept-platform-sensor) corresponding to this [device
 sensor](#concept-device-sensor).

 2. If the device has multiple [device
 sensors](#concept-device-sensor) which can provide
 [readings](#sensor-reading) for `type`, then

 1. If `type` has an associated [default
 sensor](#default-sensor), then

 1. Set `platformSensor` to a [platform
 sensor](#concept-platform-sensor) corresponding to this [default device
 sensor](#default-sensor).

7. If `platformSensor` is null, return false.

8. Let `bounds` be the result of invoking [get a platform
 sensor's sampling
 bounds](#get-a-platform-sensors-sampling-bounds) with `platformSensor`.

9. If
 `sensor`.[`[[frequency]]`](#dom-sensor-frequency-slot) is null, set it to an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value dependent on `type`.

10. If
 `sensor`.[`[[frequency]]`](#dom-sensor-frequency-slot) is less than `bounds`\[0\], set it to
 `bounds`\[0\].

11. If
 `sensor`.[`[[frequency]]`](#dom-sensor-frequency-slot) is greater than `bounds`\[1\], set it to
 `bounds`\[1\].

12. Return true.

### 8.4. Activate a sensor object

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: None

1. Let `sensor` be the [platform
 sensor](#concept-platform-sensor) associated with `sensor_instance`.

2. [Append](https://infra.spec.whatwg.org/#set-append) `sensor_instance` to
 `sensor`'s set of [activated sensor
 objects](#activated-sensor-objects).

3. Invoke [set sensor
 settings](#set-sensor-settings) with `sensor` as argument.

4. Queue a task to run [notify activated
 state](#notify-activated-state) with `sensor_instance` as an argument.

### 8.5. Deactivate a sensor object

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: None

1. Remove all
 [tasks](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) associated with `sensor_instance` from
 the [task
 queue](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue) associated with [sensor task
 source](#sensor-task-source).

2. Let `sensor` be the [platform
 sensor](#concept-platform-sensor) associated with `sensor_instance`.

3. If `sensor`'s set of [activated sensor
 objects](#activated-sensor-objects)
 [contains](https://infra.spec.whatwg.org/#list-contain) `sensor_instance`,

 1. [Remove](https://infra.spec.whatwg.org/#list-remove) `sensor_instance` from
 `sensor`'s set of [activated sensor
 objects](#activated-sensor-objects).

 2. Invoke [set sensor
 settings](#set-sensor-settings) with `sensor` as argument.

 3. Set
 `sensor_instance`.[`[[pendingReadingNotification]]`](#dom-sensor-pendingreadingnotification-slot) to false.

 4. Set
 `sensor_instance`.[`[[lastEventFiredAt]]`](#dom-sensor-lasteventfiredat-slot) to null.

### 8.6. Generic Sensor permission revocation algorithm

: `permissionName`, a [powerful feature
 name](https://w3c.github.io/permissions/#dfn-name)

output

: None

1. For each [`Sensor`](#sensor) instance `sensor` in the [current
 realm](https://tc39.github.io/ecma262/#current-realm):

 1. If
 `sensor`.[`[[state]]`](#dom-sensor-state-slot) is \"idle\", then
 [continue](https://infra.spec.whatwg.org/#iteration-continue).

 2. If `sensor`'s [sensor
 type](#sensor-type)'s
 [sensor permission
 names](#sensor-permission-names)
 [contains](https://infra.spec.whatwg.org/#list-contain) `permissionName`:

 1. Invoke [deactivate a sensor
 object](#deactivate-a-sensor-object) with `sensor`.

 2. Let `exception` be the result of
 [creating](https://webidl.spec.whatwg.org/#dfn-create-exception) a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 3. Queue a task to run [notify
 error](#notify-error) with `sensor` and
 `exception`.

### 8.7. Set sensor settings

: `platformSensor`, a [platform
 sensor](#concept-platform-sensor).

output

: None

1. If `platformSensor`'s set of [activated sensor
 objects](#activated-sensor-objects) [is
 empty](https://infra.spec.whatwg.org/#list-is-empty),

 1. Set `platformSensor`'s [sampling
 frequency](#sampling-frequency) to null.

 2. [For
 each](https://infra.spec.whatwg.org/#map-iterate) `key` → `value` of
 `platformSensor`'s [latest
 reading](#latest-reading).

 1. [Set](https://infra.spec.whatwg.org/#map-set) `platformSensor`'s [latest
 reading](#latest-reading)\[`key`\] to null.

 3. Update the
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) way in which [sensor
 readings](#sensor-reading) are obtained from `platformSensor`
 to no longer provide
 [readings](#sensor-reading).

 4. Return.

2. Set `platformSensor`'s [sampling
 frequency](#sampling-frequency) to an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value based on the
 [`[[frequency]]`](#dom-sensor-frequency-slot) values of the items in its [activated sensor
 objects](#activated-sensor-objects)
 [set](https://infra.spec.whatwg.org/#ordered-set).

3. Let `bounds` be the result of invoking [get a platform
 sensor's sampling
 bounds](#get-a-platform-sensors-sampling-bounds) with `platformSensor`.

4. [Assert](https://infra.spec.whatwg.org/#assert): `platformSensor`'s [sampling
 frequency](#sampling-frequency) is greater than or equal to
 `bounds`\[0\] and less than or equal to
 `bounds`\[1\].

### 8.8. Update latest reading

: `sensor`, a [platform
 sensor](#concept-platform-sensor).

: `reading`, a [sensor
 reading](#sensor-reading).

output

: None

1. Let `type` be `sensor`'s associated [sensor
 type](#sensor-type).

2. If `type`'s [threshold check
 algorithm](#threshold-check-algorithm) is defined, then:

 1. Let `result` be the result of invoking
 `type`'s [threshold check
 algorithm](#threshold-check-algorithm) with `reading` and
 `sensor`'s [latest
 reading](#latest-reading).

 2. If `result` is false, then abort these steps.

3. If `reading`\[\"timestamp\"\]
 [exists](https://infra.spec.whatwg.org/#map-exists):

 1. Set `reading`\[\"timestamp\"\] to the result of
 converting its current value in an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) way to an [unsafe current
 time](https://w3c.github.io/hr-time/#monotonic-clock-unsafe-current-time) using the same [monotonic
 clock](https://w3c.github.io/hr-time/#dfn-monotonic-clock) that is shared by [time
 origins](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-time-origin).

 The goal of this step is to ensure that a
 timestamp that may have been relative to a different time origin
 is converted to a value that can be used in computations with
 the same [monotonic
 clock](https://w3c.github.io/hr-time/#dfn-monotonic-clock) used by the operations described in
 [\[HR-TIME\]](#biblio-hr-time "High Resolution Time").

4. Otherwise,
 [set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"timestamp\"\] to the
 [unsafe shared current
 time](https://w3c.github.io/hr-time/#dfn-unsafe-shared-current-time).

 In neither case is an [unsafe current
 time](https://w3c.github.io/hr-time/#monotonic-clock-unsafe-current-time) ever exposed to script.
 [`Sensor.timestamp`](#dom-sensor-timestamp) always returns a [coarsened
 moment](https://w3c.github.io/hr-time/#dfn-moment) relative to a [time
 origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-time-origin).

5. [For
 each](https://infra.spec.whatwg.org/#map-iterate) `key` → `value` of [latest
 reading](#latest-reading).

 1. [Set](https://infra.spec.whatwg.org/#map-set) [latest
 reading](#latest-reading)\[`key`\] to the corresponding value
 of `reading`.

6. Let `activated_sensors` be `sensor`'s
 associated
 [set](https://infra.spec.whatwg.org/#ordered-set) of [activated sensor
 objects](#activated-sensor-objects).

7. Run these sub-steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `s` in
 `activated_sensors`,

 1. Invoke [report latest reading
 updated](#report-latest-reading-updated) with `s` as an argument.

### 8.9. Report latest reading updated

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: None

1. If
 `sensor_instance`.[`[[pendingReadingNotification]]`](#dom-sensor-pendingreadingnotification-slot) is true,

 1. Return.

2. Set
 `sensor_instance`.[`[[pendingReadingNotification]]`](#dom-sensor-pendingreadingnotification-slot) to true.

3. Let `lastReportedTimestamp` be the value of
 `sensor_instance`.[`[[lastEventFiredAt]]`](#dom-sensor-lasteventfiredat-slot).

4. If `lastReportedTimestamp` is not set

 1. Queue a task to run [notify new
 reading](#notify-new-reading) with `sensor_instance` as an
 argument.

 2. Return.

5. [Assert](https://infra.spec.whatwg.org/#assert):
 `sensor_instance`.[`[[frequency]]`](#dom-sensor-frequency-slot) is not null.

6. [Assert](https://infra.spec.whatwg.org/#assert):
 `sensor_instance`.[`[[frequency]]`](#dom-sensor-frequency-slot) is greater than 0.

7. Let `reportingInterval` be the result of 1 /
 `sensor_instance`.[`[[frequency]]`](#dom-sensor-frequency-slot).

8. Let `timestampDelta` be the result of [latest
 reading](#latest-reading)\[\"timestamp\"\] -
 `lastReportedTimestamp`.

9. If `timestampDelta` is greater than or equal to
 `reportingInterval`

 1. Queue a task to run [notify new
 reading](#notify-new-reading) with `sensor_instance` as an
 argument.

 2. Return.

10. Let `deferUpdateTime` be the result of
 `reportingInterval` - `timestampDelta`.

11. [Spin the event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#spin-the-event-loop) for a period of time equal to
 `deferUpdateTime`.

12. If
 `sensor_instance`.[`[[pendingReadingNotification]]`](#dom-sensor-pendingreadingnotification-slot) is true,

 1. Queue a task to run [notify new
 reading](#notify-new-reading) with `sensor_instance` as an
 argument.

### 8.10. Notify new reading

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: None

1. Set
 `sensor_instance`.[`[[pendingReadingNotification]]`](#dom-sensor-pendingreadingnotification-slot) to false.

2. Set
 `sensor_instance`.[`[[lastEventFiredAt]]`](#dom-sensor-lasteventfiredat-slot) to [latest
 reading](#latest-reading)\[\"timestamp\"\].

3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named \"reading\" at `sensor_instance`.

### 8.11. Notify activated state

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: None

1. Set
 `sensor_instance`.[`[[state]]`](#dom-sensor-state-slot) to \"activated\".

2. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named \"activate\" at `sensor_instance`.

3. Let `sensor` be the [platform
 sensor](#concept-platform-sensor) associated with `sensor_instance`.

4. If `sensor`'s [latest
 reading](#latest-reading)\[\"timestamp\"\] is not null,

 1. Queue a task to run [notify new
 reading](#notify-new-reading) with `sensor_instance` as an
 argument.

### 8.12. Notify error

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

: `error`, a
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

output

: None

1. Set
 `sensor_instance`.[`[[state]]`](#dom-sensor-state-slot) to \"idle\".

2. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named \"error\" at `sensor_instance`
 using
 [`SensorErrorEvent`](#sensorerrorevent) with its
 [`error`](#dom-sensorerrorevent-error) attribute initialized to
 `error`.

### 8.13. Get value from latest reading

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

: `key`, a string representing the name of the value.

output

: A [sensor reading](#sensor-reading) value or null.

1. If
 `sensor_instance`.[`[[state]]`](#dom-sensor-state-slot) is \"activated\",

 1. Let `readings` be the [latest
 reading](#latest-reading) of `sensor_instance`'s related
 [platform
 sensor](#concept-platform-sensor).

 2. Let `type` be `sensor_instance`'s
 associated [sensor type](#sensor-type).

 3. If `type`'s [reading quantization
 algorithm](#reading-quantization-algorithm) is defined, then:

 1. Set `readings` to the result of invoking
 `type`'s [reading quantization
 algorithm](#reading-quantization-algorithm) with `readings`.

 4. If the [extension
 specification](#extension-specification) defines a [local coordinate
 system](#local-coordinate-system) for `sensor_instance`,

 1. Remap (see
 [\[COORDINATES-TRANSFORMATION\]](#biblio-coordinates-transformation "The Foundations of Celestial Mechanics"))
 `readings` values to the [local coordinate
 system](#local-coordinate-system).

 5. Return `readings`\[`key`\].

2. Otherwise, return null.

### 8.14. Request sensor access

: `sensor_instance`, a
 [`Sensor`](#sensor) object.

output

: A [permission
 state](https://w3c.github.io/permissions/#dfn-permission-state).

1. Let `sensor_type` be `sensor_instance`'s
 associated [sensor type](#sensor-type).

2. Let `sensor_permissions` be `sensor_type`'s
 associated [sensor permission
 names](#sensor-permission-names).

3. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `permission_name` in
 `sensor_permissions`,

 1. Let `state` be the result of [requesting permission
 to
 use](https://w3c.github.io/permissions/#dfn-request-permission-to-use) `permission_name`.

 2. If `state` is \"denied\"

 1. Return \"denied\".

4. Return \"granted\".

### 8.15. Focus and origin check

: `document`, a
 [`Document`](https://dom.spec.whatwg.org/#document).

output

: A boolean.

1. Let `origin` be `document`'s [relevant
 settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object)'s
 [origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-origin).

2. Let `focusedDocument` be `document`'s [node
 navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#node-navigable)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-top)'s [currently focused
 area](https://html.spec.whatwg.org/multipage/interaction.html#currently-focused-area-of-a-top-level-traversable)'s [DOM
 anchor](https://html.spec.whatwg.org/multipage/interaction.html#dom-anchor)'s [node
 document](https://dom.spec.whatwg.org/#concept-node-document).

3. Let `focusedOrigin` be `focusedDocument`'s
 [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object)'s
 [origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-origin).

4. Return true if `origin` and `focusedOrigin`
 are [same
 origin-domain](https://html.spec.whatwg.org/multipage/browsers.html#same-origin-domain), and false otherwise.

## 9. Automation

The Generic Sensor API and its [extension
specifications](#extension-specification) pose a challenge to test authors, as fully exercising
those interfaces requires physical hardware devices that respond in
predictable ways. To address this challenge this document defines a
number of
[\[WEBDRIVER2\]](#biblio-webdriver2 "WebDriver")
[extension
commands](https://w3c.github.io/webdriver/#dfn-extension-commands) that allow defining and controlling [virtual
sensors](#virtual-sensor) that
behave like [device
sensors](#concept-device-sensor). These [virtual
sensors](#virtual-sensor)
represent devices with particular properties and whose readings can be
entirely defined by users.

### 9.1. Virtual Sensors

A [virtual sensor] simulates the behavior of a [device
sensor](#concept-device-sensor) in controlled ways. It reports [sensor
readings](#sensor-reading) to
zero or more [platform
sensors](#concept-platform-sensor) connected to it.

A [virtual sensor](#virtual-sensor) has the following associated data:

- A [can provide readings
 flag] (a
 [boolean](https://infra.spec.whatwg.org/#boolean)).

- A [requested sampling
 frequency] (a
 number). Just like a regular [device
 sensor](#concept-device-sensor)'s actual sampling frequency is opaque, a [virtual
 sensor](#virtual-sensor)'s
 [requested sampling
 frequency](#virtual-sensor-requested-sampling-frequency) is an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value that lies within the bounds set by the [minimum
 sampling
 frequency](#virtual-sensor-minimum-sampling-frequency) and the [maximum sampling
 frequency](#virtual-sensor-maximum-sampling-frequency). If a [virtual
 sensor](#virtual-sensor) is
 not providing readings to any [platform
 sensor](#concept-platform-sensor), its [requested sampling
 frequency](#virtual-sensor-requested-sampling-frequency) is 0.

 [Requested sampling
 frequency](#virtual-sensor-requested-sampling-frequency)'s value depends, among other things, on whether
 connected [platform
 sensors](#concept-platform-sensor) have requested a certain sampling frequency (which
 might differ per [platform
 sensor](#concept-platform-sensor)), or whether they are polling the [virtual
 sensor](#virtual-sensor), in
 which case no sampling frequency might have been requested at all.

- A [minimum sampling
 frequency] (a
 number). A [virtual sensor](#virtual-sensor) is a [device
 sensor](#concept-device-sensor), so this corresponds to the [device
 sensor](#concept-device-sensor)'s [minimum sampling
 frequency](#device-sensor-minimum-sampling-frequency).

- A [maximum sampling
 frequency] (a
 number). A [virtual sensor](#virtual-sensor) is a [device
 sensor](#concept-device-sensor), so this corresponds to the [device
 sensor](#concept-device-sensor)'s [maximum sampling
 frequency](#device-sensor-maximum-sampling-frequency).

A [virtual sensor type] is a string that represents a sensor of a
given type.

The [per-type virtual sensor metadata] is an [ordered
map](https://infra.spec.whatwg.org/#ordered-map) of [virtual sensor
types](#virtual-sensor-type) to [virtual sensor
metadata](#virtual-sensor-metadata). It is initially empty, and [extension
specifications](#extension-specification) should define one or more entries in the
[map](https://infra.spec.whatwg.org/#ordered-map) corresponding to the sensor types they define.

A [virtual sensor metadata] is a
[struct](https://infra.spec.whatwg.org/#struct) whose
[items](https://infra.spec.whatwg.org/#struct-item) are:

-

 [reading parsing algorithm]

 : An algorithm that takes a JSON
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects) and returns a [sensor
 reading](#sensor-reading) or **undefined**.

Each [top-level
traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-traversable) has a [virtual sensor mapping], which is an [ordered
map](https://infra.spec.whatwg.org/#ordered-map) of [virtual sensor
types](#virtual-sensor-type) to [virtual
sensor](#virtual-sensor).

 The [virtual sensor
mapping](#virtual-sensor-mapping)
[struct](https://infra.spec.whatwg.org/#struct) contains data that is common to all virtual sensors of
a given type. A [virtual
sensor](#virtual-sensor)
contains data that can vary on virtual sensor creation and utilization.

 [Virtual sensor
mappings](#virtual-sensor-mapping) are tied to [top-level
traversables](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-traversable) rather than any
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable) because [platform
sensors](#concept-platform-sensor) with a given [sensor
type](#sensor-type) in all
[navigables](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable) with the same [top-level
traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-top) are supposed to connect to the same [virtual
sensor](#virtual-sensor).
This better mimics real-world behavior, where the same hardware (or
fusion) sensor provides readings to different
[navigables](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable).

 This behavior additionally aids testing of this
specification through
[web-platform-tests](https://web-platform-tests.org), as [all WebDriver
communication via testdriver.js goes through the frame containing the
test
harness](https://web-platform-tests.org/writing-tests/testdriver.html#using-test-driver-in-other-browsing-contexts).

### 9.2. Extension Commands

#### 9.2.1. Create virtual sensor

HTTP Method

[URI
Template](https://w3c.github.io/webdriver/#dfn-extension-command-uri-template)

POST

/session/{session id}/sensor

This [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) creates a new [virtual
sensor](#virtual-sensor) of a
certain [sensor type](#sensor-type). Calls to [`Sensor`](#sensor).[`start()`](#dom-sensor-start) from [`Sensor`](#sensor) instances of the same [sensor
type](#sensor-type) will cause
this [virtual sensor](#virtual-sensor) to be used as their backing [device
sensor](#concept-device-sensor) until [§ 9.2.4 Delete virtual
sensor](#delete-virtual-sensor-command) is run.

 The way this [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) works allows
[`Sensor`](#sensor) instances
of the same type to coexist and have different [device
sensors](#concept-device-sensor). A [`Sensor`](#sensor) `sensor` may have been created and connected to a real,
hardware sensor before this [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) is invoked. It continues to work and receive readings
from it, and only receives readings from a [virtual
sensor](#virtual-sensor) if
[connect to sensor](#connect-to-sensor) is invoked again.

Properties of the `parameters` argument used by this algorithm

Parameter name

Value type

Required

\"`type`\"

[`String`](https://tc39.es/ecma262/multipage/text-processing.html#sec-string-objects)

Yes

\"`connected`\"

[`Boolean`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-boolean-objects)

No

\"`maxSamplingFrequency`\"

[`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects)

No

\"`minSamplingFrequency`\"

[`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects)

No

The [remote end
steps](https://w3c.github.io/webdriver/#dfn-remote-end-steps) are:

1. Let `virtualSensorType` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) \"`type`\" from `parameters`.

2. If `virtualSensorType` is not a
 [`String`](https://tc39.es/ecma262/multipage/text-processing.html#sec-string-objects), return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

3. If [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata) does not
 [contain](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

4. Let `topLevelVirtualSensorMapping` be the [current
 browsing
 context](https://w3c.github.io/webdriver/#dfn-current-browsing-context)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#bc-traversable)'s [virtual sensor
 mapping](#virtual-sensor-mapping).

5. If `topLevelVirtualSensorMapping`
 [contains](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

6. Let `connected` be the result of invoking [get a property
 with
 default](https://w3c.github.io/webdriver/#dfn-getting-the-property-with-default) with \"`connected`\" and true from
 `parameters`.

7. Let `maxSamplingFrequency` be the result of invoking [get
 a property with
 default](https://w3c.github.io/webdriver/#dfn-getting-the-property-with-default) with \"`maxSamplingFrequency`\" and an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value from `parameters`.

8. If `maxSamplingFrequency` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

9. Let `minSamplingFrequency` be the result of invoking [get
 a property with
 default](https://w3c.github.io/webdriver/#dfn-getting-the-property-with-default) with \"`minSamplingFrequency`\" and an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value from `parameters`.

10. If `minSamplingFrequency` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

11. If `minSamplingFrequency` is greater than
 `maxSamplingFrequency`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

12. Let `virtualSensor` be a new [virtual
 sensor](#virtual-sensor).

13. Set `virtualSensor`'s [can provide readings
 flag](#virtual-sensor-can-provide-readings-flag) to `connected`.

14. Set `virtualSensor`'s [minimum sampling
 frequency](#virtual-sensor-minimum-sampling-frequency) to `minSamplingFrequency`.

15. Set `virtualSensor`'s [maximum sampling
 frequency](#virtual-sensor-maximum-sampling-frequency) to `maxSamplingFrequency`.

16. Set
 `topLevelVirtualSensorMapping`\[`virtualSensorType`\]
 to `virtualSensor`.

17. Return
 [success](https://infra.spec.whatwg.org/#success) with data `null`.

To create an \"ambient-light\" virtual
sensor in the [current browsing
context](https://w3c.github.io/webdriver/#dfn-current-browsing-context) of the
[session](https://w3c.github.io/webdriver/#dfn-webdriver-session) with ID 23, the [local
end](https://w3c.github.io/webdriver/#dfn-local-ends) would POST to `/session/23/sensor` with the body:

```
{
 "type": "ambient-light",
 "maxSamplingFrequency": 60,
 "minSamplingFrequency": 5
}
```

Be aware that only one [virtual
sensor](#virtual-sensor) of a
given [sensor type](#sensor-type) can be created in a [top-level
traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-traversable), otherwise an [invalid
argument](https://w3c.github.io/webdriver/#dfn-invalid-argument) [WebDriver error
code](https://w3c.github.io/webdriver/#dfn-error-code) will be returned.

#### 9.2.2. Get virtual sensor information

HTTP Method

[URI
Template](https://w3c.github.io/webdriver/#dfn-extension-command-uri-template)

GET

/session/{session id}/sensor/{type}

This [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) retrieves information about a given [virtual
sensor](#virtual-sensor)
created by [§ 9.2.1 Create virtual
sensor](#create-virtual-sensor-command).

When it returns
[success](https://infra.spec.whatwg.org/#success),
[success](https://infra.spec.whatwg.org/#success)'s associated data is an
[`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects) with the following properties:

Property name

Value type

Description (non-normative)

\"`requestedSamplingFrequency`\"

[`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects)

The [virtual sensor](#virtual-sensor)'s [requested sampling
frequency](#virtual-sensor-requested-sampling-frequency)

 See [§ 5.4 Sampling Frequency and Reporting
Frequency](#concepts-sampling-and-reporting-frequencies) for some
constraints on [sampling
frequency](#sampling-frequency) as well as the explanation about why a [requested
sampling
frequency](#virtual-sensor-requested-sampling-frequency) is an
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) value in [§ 9.1 Virtual Sensors](#virtual-sensors). In
general, it is only safe to assume that the value lies within the bounds
set by the [virtual sensor](#virtual-sensor)'s [minimum sampling
frequency](#virtual-sensor-minimum-sampling-frequency) and [maximum sampling
frequency](#virtual-sensor-maximum-sampling-frequency).

The [remote end
steps](https://w3c.github.io/webdriver/#dfn-remote-end-steps) are:

1. Let `virtualSensorType` be the value of the `type` [url
 variable](https://w3c.github.io/webdriver/#dfn-url-variables).

2. Let `topLevelVirtualSensorMapping` be the [current
 browsing
 context](https://w3c.github.io/webdriver/#dfn-current-browsing-context)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#bc-traversable)'s [virtual sensor
 mapping](#virtual-sensor-mapping).

3. If `topLevelVirtualSensorMapping` does not
 [contain](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

4. Let `virtualSensor` be
 `topLevelVirtualSensorMapping`\[`virtualSensorType`\].

5. Let `info` be a new
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects).

6. Invoke [set a
 property](https://w3c.github.io/webdriver/#dfn-set-a-property) on `info` with
 \"`requestedSamplingFrequency`\" and `virtualSensor`'s
 [requested sampling
 frequency](#virtual-sensor-requested-sampling-frequency).

7. Return
 [success](https://infra.spec.whatwg.org/#success) with data `info`.

#### 9.2.3. Update virtual sensor reading

HTTP Method

[URI
Template](https://w3c.github.io/webdriver/#dfn-extension-command-uri-template)

POST

/session/{session id}/sensor/{type}

This [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) makes a new [sensor
reading](#sensor-reading)
available to [platform
sensors](#concept-platform-sensor).

 A [virtual
sensor](#virtual-sensor) acts
like a [device
sensor](#concept-device-sensor), so the [sensor
reading](#sensor-reading)
produced here still has to be processed by a [platform
sensor](#concept-platform-sensor), which might discard it due to, for example, a [sensor
type](#sensor-type)'s [threshold
check
algorithm](#threshold-check-algorithm) or [can expose sensor
readings](#can-expose-sensor-readings)'s result.

Properties of the `parameters` argument used by this algorithm

Parameter name

Value type

Required

\"`reading`\"

[`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects)

Yes

The [remote end
steps](https://w3c.github.io/webdriver/#dfn-remote-end-steps) are:

1. Let `reading` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) \"`reading`\" from `parameters`.

2. If `reading` is not an
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects), return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

3. Let `virtualSensorType` be the value of the `type` [url
 variable](https://w3c.github.io/webdriver/#dfn-url-variables).

4. If [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata) does not
 [contain](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

5. Let `metadata` be [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata)\[`virtualSensorType`\].

6. Let `topLevelVirtualSensorMapping` be the [current
 browsing
 context](https://w3c.github.io/webdriver/#dfn-current-browsing-context)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#bc-traversable)'s [virtual sensor
 mapping](#virtual-sensor-mapping).

7. If `topLevelVirtualSensorMapping` does not
 [contain](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

8. Let `virtualSensor` be
 `topLevelVirtualSensorMapping`\[`virtualSensorType`\].

9. Let `parsedReading` be the result of invoking
 `metadata`'s [reading parsing
 algorithm](#virtual-sensor-metadata-reading-parsing-algorithm) with `reading`.

10. If `parsedReading` is **undefined**, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

11. In an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) way, make `parsedReading` available so
 that it can be obtained by [platform
 sensors](#concept-platform-sensor) connected to `virtualSensor`.

12. Return
 [success](https://infra.spec.whatwg.org/#success) with data `null`.

##### 9.2.3.1. Algorithms for parsing readings

This specification defines some algorithms that [extension
specifications](#extension-specification) can use when defining a [virtual sensor
metadata](#virtual-sensor-metadata) for use in [per-type virtual sensor
metadata](#per-type-virtual-sensor-metadata).

###### 9.2.3.1.1. Parse single-value number reading

: `parameters`, a JSON
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects)

: `valueName`, a
 [string](https://infra.spec.whatwg.org/#string)

output

: A [sensor reading](#sensor-reading) or **undefined**

1. Let `value` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with
 `valueName`.

2. If `value` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 **undefined**.

3. Let `reading` be a new [sensor
 reading](#sensor-reading).

4. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[`valueName`\] to
 `value`.

5. Return `reading`.

###### 9.2.3.1.2. Parse XYZ reading

: `parameters`, a JSON
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects)

output

: A [sensor reading](#sensor-reading) or **undefined**

1. Let `x` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"`x`\".

2. If `x` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 **undefined**.

3. Let `y` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"`y`\".

4. If `y` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 **undefined**.

5. Let `z` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"`z`\".

6. If `z` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is **NaN**, +∞, or −∞, return
 **undefined**.

7. Let `reading` be a new [sensor
 reading](#sensor-reading).

8. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"`x`\"\] to `x`.

9. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"`y`\"\] to `y`.

10. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"`z`\"\] to `z`.

11. Return `reading`.

#### 9.2.4. Delete virtual sensor

HTTP Method

[URI
Template](https://w3c.github.io/webdriver/#dfn-extension-command-uri-template)

DELETE

/session/{session id}/sensor/{type}

This [extension
command](https://w3c.github.io/webdriver/#dfn-extension-commands) deletes a given type of [virtual
sensor](#virtual-sensor).

The [remote end
steps](https://w3c.github.io/webdriver/#dfn-remote-end-steps) are:

1. Let `virtualSensorType` be the value of the `type` [url
 variable](https://w3c.github.io/webdriver/#dfn-url-variables).

2. If [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata) does not
 [contain](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`, return
 [error](https://w3c.github.io/webdriver/#dfn-error) with [WebDriver error
 code](https://w3c.github.io/webdriver/#dfn-error-code) [invalid
 argument](https://w3c.github.io/webdriver/#dfn-invalid-argument).

3. Let `topLevelVirtualSensorMapping` be the [current
 browsing
 context](https://w3c.github.io/webdriver/#dfn-current-browsing-context)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#bc-traversable)'s [virtual sensor
 mapping](#virtual-sensor-mapping).

4. [Remove](https://infra.spec.whatwg.org/#map-remove)
 `topLevelVirtualSensorMapping`\[`virtualSensorType`\].

5. Return
 [success](https://infra.spec.whatwg.org/#success) with data `null`.

 The behavior of [platform
sensors](#concept-platform-sensor) and [`Sensor`](#sensor) instances when a [device
sensor](#concept-device-sensor) in use stops being available (e.g. it has been
physically disconnected, or stopped due to a factor unrelated to the
User Agent) is not specified. Implementations may, among other things,
keep existing [`Sensor`](#sensor) instances unchanged (they simply will not report new
readings), [deactivate a sensor
object](#deactivate-a-sensor-object) or cause the [platform
sensor](#concept-platform-sensor) to report an error that will ultimately result in
[notify error](#notify-error)
being invoked.

## 10. Extensibility

*This section is non-normative.*

 This section and its subsections provide guidance to
[extension
specification](#extension-specification) *authors* using normative language. From
*implementers\'* point of view, this section and its subsections are
considered non-normative.

This section describes how this specification can be extended to specify
APIs for different [sensor types](#sensor-type).

Such [extension specifications]
are encouraged to focus on a single [sensor
type](#sensor-type), exposing
both [high](#high-level) and
[low](#low-level) level as
appropriate.

[Extension
specifications](#extension-specification) are encouraged to define whether a
[calibration](#calibration)
process applies to [sensor
readings](#sensor-reading).

[Extension
specifications](#extension-specification) may explicitly define the [local coordinate
system](#local-coordinate-system) for the associated [sensor
type](#sensor-type) or make it
configurable per [`Sensor`](#sensor) object.

For an up-to-date list of [extension
specifications](#extension-specification), please refer to
[\[GENERIC-SENSOR-USECASES\]](#biblio-generic-sensor-usecases "Sensor Use Cases")
and
[\[MOTION-SENSORS\]](#biblio-motion-sensors "Motion Sensors Explainer")
documents.

### 10.1. Security and Privacy

[Extension
specifications](#extension-specification) are expected to:

- conform with the generic [mitigation
 strategies](#mitigation-strategies),

- consider [mitigation strategies applied on a case by case
 basis](#mitigation-strategies-case-by-case),

- be evaluated against the Self-Review Questionnaire on Security and
 Privacy
 [\[SECURITY-PRIVACY-QUESTIONNAIRE\]](#biblio-security-privacy-questionnaire "Self-Review Questionnaire: Security and Privacy"),

- and in particular, be evaluated against the [same-origin policy
 violations](https://w3ctag.github.io/security-questionnaire/#sop-violations) that can arise if sensors expose a new
 communication channel not governed by the same-origin policy.

### 10.2. Naming

[`Sensor`](#sensor) interfaces
for [low-level](#low-level) sensors
should be named after their associated [platform
sensor](#concept-platform-sensor). So for example, the interface associated with a
gyroscope should be simply named `Gyroscope`.
[`Sensor`](#sensor) interfaces
for [high-level](#high-level)
sensors should be named by combining the physical quantity the [platform
sensor](#concept-platform-sensor) measures with the \"Sensor\" suffix. For example, a
[platform
sensor](#concept-platform-sensor) measuring the distance at which an object is from it
may see its associated interface called `ProximitySensor`.

Attributes of the [`Sensor`](#sensor) subclass that hold [sensor
readings](#sensor-reading)
values should be named after the full name of these values. For example,
the `Thermometer` interface should hold the [sensor
reading](#sensor-reading)'s
value in a `temperature` attribute (and not a `value` or `temp`
attribute). A good starting point for naming are the Quantities, Units,
Dimensions and Data Types Ontologies
[\[QUDT\]](#biblio-qudt "Quantities, Units, Dimensions and Types (QUDT)").

### 10.3. Unit

[Extension
specifications](#extension-specification) must specify the unit of [sensor
readings](#sensor-reading).

As per the Technical Architecture Group's (TAG) API Design Principles
[\[API-DESIGN-PRINCIPLES\]](#biblio-api-design-principles "Web Platform Design Principles"),
all time measurement should be in milliseconds. All other units should
be specified using, in order of preference, and with the exception of
temperature (for which Celsius should be favored over Kelvin), the
International System of Units (SI), SI derived units, and Non-SI units
accepted for use with the SI, as described in the SI Brochure
[\[SI\]](#biblio-si "SI Brochure: The International System of Units (SI), 8th edition").

### 10.4. Exposing High-Level vs. Low-Level Sensors

So far, specifications exposing sensors to the Web platform have focused
on [high-level](#high-level)
sensors APIs.
[\[GEOLOCATION-API\]](#biblio-geolocation-api "Geolocation")
[\[ORIENTATION-EVENT\]](#biblio-orientation-event "Device Orientation and Motion")

This was a reasonable approach for a number of reasons. Indeed,
[high-level](#high-level)
sensors:

- convey developer intent clearly,

- do not require intimate knowledge of how the underlying hardware
 sensors functions,

- are easy to use,

- may enable the User Agent to make significant performance and battery
 life improvements,

- help avoid certain privacy and security issues by decreasing the
 amount and type of information exposed.

However, an increasing number of use cases such as virtual and augmented
reality require [low-level](#low-level) access to sensors, most notably for performance
reasons.

Providing [low-level](#low-level)
access enables Web application developers to leverage domain-specific
constraints and design more performant systems.

Following the precepts of the Extensible Web Manifesto
[\[EXTENNNNSIBLE\]](#biblio-extennnnsible "The Extensible Web Manifesto"),
[extension
specifications](#extension-specification) should focus primarily on exposing
[low-level](#low-level) sensor
APIs, but should also expose
[high-level](#high-level) APIs
when they are clear benefits in doing so.

### 10.5. When is Enabling Multiple Sensors of the Same Type Not the Right Choice?

It is not advisable to construct multiple
[`Sensor`](#sensor) instances
of the same [sensor type](#sensor-type) with equal construction parameters, as it can lead to
unnecessary hardware resources consumption.

In cases when multiple observers are interested in notifications of a
newly available [sensor
reading](#sensor-reading), an
[event
listener](https://dom.spec.whatwg.org/#concept-event-listener) can be added on a single
[`Sensor`](#sensor) instance
instead of creating multiple instances of the same [sensor
type](#sensor-type) and using
simple
[`onreading`](#dom-sensor-onreading) event handler.

Conversely, multiple [`Sensors`](#sensor) of the same [sensor
type](#sensor-type) can be
created when they are intended to be used with different settings, such
as:
[`frequency`](#dom-sensoroptions-frequency), accuracy or other settings defined in [extension
specifications](#extension-specification).

### 10.6. Definition Requirements

[Extension
specifications](#extension-specification) must define all the associated data listed in [§ 6.1
Sensor Type](#model-sensor-type).

This section provides more information about some of the associated data
that [extension
specifications](#extension-specification) must specify.

- An [extension sensor interface], which is an
 [interface](https://webidl.spec.whatwg.org/#dfn-interface) whose [inherited
 interfaces](https://webidl.spec.whatwg.org/#dfn-inherited-interfaces) contains [`Sensor`](#sensor). The [extension sensor
 interface](#extension-sensor-interface) must be constructible. Its
 \[[`Constructor`]\]
 must take, as an argument, an optional
 [dictionary](https://webidl.spec.whatwg.org/#dfn-dictionary) whose [inherited
 dictionaries](https://webidl.spec.whatwg.org/#dfn-inherited-dictionaries) contains
 [`SensorOptions`](#dictdef-sensoroptions).

 The [extension sensor
 interface](#extension-sensor-interface) has a
 [set](https://infra.spec.whatwg.org/#ordered-set) of supported options referred to as [supported sensor
 options]. Unless the [extension
 specification](#extension-specification) defines otherwise, [supported sensor
 options](#supported-sensor-options)
 [contain](https://infra.spec.whatwg.org/#list-contain) a single item which is \"frequency\".

 The user agent must remove items from [supported sensor
 options](#supported-sensor-options) for a given [extension sensor
 interface](#extension-sensor-interface) if it cannot support the corresponding sensor
 options.

 The [extension sensor
 interface](#extension-sensor-interface)
 [attributes](https://webidl.spec.whatwg.org/#dfn-attribute) which expose [sensor
 readings](#sensor-reading)
 are [read
 only](https://webidl.spec.whatwg.org/#dfn-read-only) and their getters must return the result of invoking
 [get value from latest
 reading](#get-value-from-latest-reading) with **this** and
 [attribute](https://webidl.spec.whatwg.org/#dfn-attribute)
 [identifier](https://webidl.spec.whatwg.org/#dfn-identifier) as arguments.

- If the [sensor type](#sensor-type) is representing [sensor
 fusion](#sensor-fusion), its
 [sensor permission
 names](#sensor-permission-names) must be those associated with the fusion source
 [sensor types](#sensor-type).

An [extension
specification](#extension-specification) may specify the following definitions for each [sensor
type](#sensor-type):

- A
 [dictionary](https://webidl.spec.whatwg.org/#dfn-dictionary) whose [inherited
 dictionaries](https://webidl.spec.whatwg.org/#dfn-inherited-dictionaries) contains
 [`SensorOptions`](#dictdef-sensoroptions).

- A [default sensor](#default-sensor). Generally, devices are equipped with a single
 [platform
 sensor](#concept-platform-sensor) of each [type](#sensor-type), in which case defining a [default
 sensor](#default-sensor) is
 straightforward. For [sensor
 types](#sensor-type) where
 multiple
 [sensors](#concept-device-sensor) are common, [extension
 specifications](#extension-specification) may choose not to define a [default
 sensor](#default-sensor),
 especially when doing so would not make sense.

### 10.7. Automation

In order to enable user-agent automation and application testing,
[extension
specifications](#extension-specification) are encouraged to:

- Add one or more
 [entries](https://infra.spec.whatwg.org/#map-entry) to [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata).

- Consequently, define one or more [virtual sensor
 metadata](#virtual-sensor-metadata) instances.

- Specify a [sensor type](#sensor-type)'s [virtual sensor
 type](#virtual-sensor-type), which should match the key used in the corresponding
 [per-type virtual sensor
 metadata](#per-type-virtual-sensor-metadata) entry.

The [extension
specification](#extension-specification) for proximity sensors described in [§ 10.10 Example
WebIDL](#example-webidl) could contain the following text:

> The **Proximity Sensor** is a [sensor
> type](#sensor-type) with one
> associated [extension sensor
> interface](#extension-sensor-interface), `ProximitySensor`. Its associated [virtual sensor
> type](#virtual-sensor-type) is \"`proximity`\".
>
> *\[\...\]*
>
> The **proximity reading parsing algorithm**, given a JSON
> [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects) *parameters*, must invoke [parse single-value number
> reading](#parse-single-value-number-reading) with *parameters* and \"`distance`\".
>
> The [per-type virtual sensor
> metadata](#per-type-virtual-sensor-metadata)
> [map](https://infra.spec.whatwg.org/#ordered-map) must have an entry whose key is \"`proximity`\" and
> whose value is a [virtual sensor
> metadata](#virtual-sensor-metadata) whose [reading parsing
> algorithm](#virtual-sensor-metadata-reading-parsing-algorithm) is *proximity reading parsing algorithm*.

### 10.8. Extending the Permission API

An implementation of the [`Sensor`](#sensor) interface for each [sensor
type](#sensor-type) must protect
its [reading](#sensor-reading) by associated
[name](https://w3c.github.io/permissions/#dfn-name) or
[`PermissionDescriptor`](https://w3c.github.io/permissions/#dom-permissiondescriptor). A [low-level](#low-level) [`sensor`](#sensor) may use its interface name as a
[name](https://w3c.github.io/permissions/#dfn-name), for instance, \"gyroscope\" or \"accelerometer\".
[Fusion sensors](#sensor-fusion) must [request permission to
access](https://w3c.github.io/permissions/#dfn-request-permission-to-use) each of the sensors that are used as a source of
fusion.

Even though it might be difficult to reconstruct
[low-level](#low-level) [sensor
readings](#sensor-reading)
from fused data, some of the original information might be inferred. For
example, it is easy to deduce user's orientation in space if absolute or
geomagnetic orientation sensors are used, therefore, these sensors must
[request permission to
use](https://w3c.github.io/permissions/#dfn-request-permission-to-use) magnetometer as it provides information about
orientation of device in relation to Earth's magnetic field. In
contrast, relative orientation sensor does not expose such information,
thus, it does not need to [request permission to
use](https://w3c.github.io/permissions/#dfn-request-permission-to-use) magnetometer.

[`Permission descriptors`](https://w3c.github.io/permissions/#dom-permissiondescriptor) can also be used to set maximum allowed limits for
accuracy or [sampling
frequency](#sampling-frequency). An example for a possible extension of the Permission
API for accelerometer sensor is given below.

```
dictionary AccelerometerPermissionDescriptor : PermissionDescriptor {
 boolean highAccuracy = false;
 boolean highFrequency = false;
};
```

### 10.9. Extending the Permissions Policy API

An implementation of the [`Sensor`](#sensor) interface for each [sensor
type](#sensor-type) has one (if
[sensor fusion](#sensor-fusion) is not performed) or several [policy-controlled
features](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) that control whether or not this implementation can be
used in a document.

The
[features](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature)\' [default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is `'self'`.

 The [default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) of `'self'` allows
[`Sensor`](#sensor) interface
implementation usage in same-origin nested frames but prevents
third-party content from [sensor
readings](#sensor-reading)
access.

The [sensor feature
names](#sensor-feature-names)
[set](https://infra.spec.whatwg.org/#ordered-set) must contain [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) tokens of every associated
[feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature).

A [low-level](#low-level)
[`sensor`](#sensor) may use its
interface name as a [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) token, for instance, \"gyroscope\" or
\"accelerometer\". Unless the [extension
specification](#extension-specification) defines otherwise, the [sensor feature
names](#sensor-feature-names) matches the same
[type](#sensor-type)-associated
[sensor permission
names](#sensor-permission-names).

The accelerometer feature is
selectively enabled for third-party origin by adding an
[`allow`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-iframe-allow) attribute to the frame container element:

``` highlight
<iframe src="https://third-party.com" allow="accelerometer"/></iframe>
```

A sensor usage is disabled completely
by specifying the permissions policy in an HTTP response header:

``` highlight
Permissions-Policy: accelerometer=()
```

[Fusion sensors](#sensor-fusion) must use [sensor feature
names](#sensor-feature-names) of the sensors that are used as a source of fusion.

Allow third-party origin to use
accelerometer, magnetometer and gyroscope features that are required by
the absolute orientation sensor.

``` highlight
<iframe src="https://third-party.com" allow="accelerometer; magnetometer; gyroscope"/>
```

### 10.10. Example WebIDL

Here's an example WebIDL for a possible extension of this specification
for proximity
[sensors](#concept-device-sensor).

```
[SecureContext, Exposed=Window]
interface ProximitySensor : Sensor {
 constructor(optional ProximitySensorOptions proximitySensorOptions = );
 readonly attribute double? distance;
};

dictionary ProximitySensorOptions : SensorOptions {
 double min;
 double max;
 ProximitySensorPosition position;
 ProximitySensorDirection direction;
};

enum ProximitySensorPosition {
 "top-left",
 "top",
 "top-right",
 "middle-left",
 "middle",
 "middle-right",
 "bottom-left",
 "bottom",
 "bottom-right"
};

enum ProximitySensorDirection {
 "front",
 "rear",
 "left",
 "right",
 "top",
 "bottom"
};
```

## 11. Acknowledgements

First and foremost, I would like to thank Anssi Kostiainen for his
continuous and dedicated support and input throughout the development of
this specification, as well as Mikhail Pozdnyakov, Alexander Shalamov,
Rijubrata Bhaumik, and Kenneth Rohde Christiansen for their invaluable
implementation feedback, suggestions, and research that have helped
inform the specification work.

Special thanks to Rick Waldron for driving the discussion around a
generic sensor API design for the Web, sketching the original API on
which this is based, providing implementation feedback from his work on
Johnny-Five, and continuous input during the development of this
specification.

Special thanks to Boris Smus, Tim Volodine, and Rich Tibbett for their
initial work on exposing sensors to the web with consistency.

Thanks to Anne van Kesteren for his tireless help both in person and
through IRC.

Thanks to Domenic Denicola and Jake Archibald for their help.

Thanks also to Frederick Hirsch and Dominique Hazaël-Massieux (via the
HTML5Apps project) for both their administrative help and technical
input.

Thanks to Tab Atkins for making Bikeshed and taking the time to explain
its subtleties.

Thanks to Lukasz Olejnik and Maryam Mehrnezhad for their contributions
around privacy and security.

The following people have greatly contributed to this specification
through extensive discussions on GitHub: Anssi Kostiainen, Boris Smus,
chaals, Claes Nilsson, Dave Raggett, David Mark Clements, Domenic
Denicola, Dominique Hazaël-Massieux (via the HTML5Apps project),
Francesco Iovine, Frederick Hirsch, gmandyam, Jafar Husain, Johannes
Hund, Kris Kowal, Lukasz Olejnik, Marcos Caceres, Marijn Kruisselbrink,
Mark Foltz, Mats Wichmann, Matthew Podwysocki, Olli Pettay, pablochacin,
Remy Sharp, Rich Tibbett, Rick Waldron, Rijubrata Bhaumik, robman, Sean
T. McBeth, Tab Atkins Jr., Virginie Galindo, zenparsing, and Zoltan Kis.

We'd also like to thank Anssi Kostiainen, Dominique Hazaël-Massieux,
Erik Wilde, and Michael\[tm\] Smith for their editorial input.
