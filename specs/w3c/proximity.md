## 1. Introduction

The Proximity Sensor extends the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
to provide information about proximity level, as detected by the
device's primary proximity sensor. The proximity level is reported as
the distance (in centimeter) from the sensor to the closest visible
surface. [§ 9 Limitations of Proximity
Sensors](#limitations-proximity-sensors) describes more about the
potential limitations, why the precise distance value reported by
different devices can be different, due to differences in detection
method, sensor construction, etc. Moreover some proximity sensors might
be only able to provide just a boolean to indicate if there is a
physical object which is near, more like presence detection, than an
absolute value for the distance.

## 2. Examples

``` highlight
let sensor = new ProximitySensor();
sensor.start();

sensor.onreading = () => console.log(sensor.distance);

sensor.onerror = event => console.log(event.error.name, event.error.message);
```

## 3. Security and Privacy Considerations

Proximity sensor provides information about closeness of the sensor to
nearby objects, thus, may expose privacy sensitive information for [user
identifying](https://w3c.github.io/sensors#user-identifying) and/or
[fingerprinting](https://w3c.github.io/sensors#device-fingerprinting) attacks.

To mitigate these, user agents should use one or both of the following
[mitigation
strategies](https://w3c.github.io/sensors#mitigation-strategies):

- [reduce accuracy] of a [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

- [limit maximum sampling frequency]

These mitigation strategies complement the [generic
mitigations](https://w3c.github.io/sensors#mitigation-strategies) defined in the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API").

## 4. Permissions Policy integration

This specification defines a [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by the string
\"[`proximity-sensor`]\". Its [default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is \"`self`\".

## 5. Model

The [Proximity Sensor] [sensor
type](https://w3c.github.io/sensors#sensor-type) has the following associated data:

[Extension sensor interface](https://w3c.github.io/sensors/#extension-sensor-interface)

: [`ProximitySensor`](#proximitysensor)

[Sensor permission names](https://w3c.github.io/sensors/#sensor-permission-names)

: \"[`proximity`]\"

[Sensor feature names](https://w3c.github.io/sensors/#sensor-feature-names)

: \"[proximity-sensor](#proximity-sensor-feature)\"

[Permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: Invoke the [generic sensor permission revocation
 algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with
 \"[`proximity`](#permissiondef-proximity)\".

[Default sensor](https://w3c.github.io/sensors#default-sensor)

: The device's main proximity detector.

[Virtual sensor type](https://w3c.github.io/sensors/#virtual-sensor-type)

: \"[`proximity`]\"

A [latest
reading](https://w3c.github.io/sensors#latest-reading) for a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of [Proximity
Sensor](#proximity-sensor-sensor-type) [sensor
type](https://w3c.github.io/sensors#sensor-type) includes three
[entries](https://infra.spec.whatwg.org/#map-entry) whose
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) are \"distance\", \"max\", \"near\" and whose
[values](https://infra.spec.whatwg.org/#map-getting-the-values) contain [distance](#distance), [max](#max) and
[near](#near) values.

The [distance]
is a value that represents the distance between a device and the closest
visible surface of the physical object within the [sensing
range]. Its
unit is the centimeter (cm).

The [max] is a value
that represents the maximum [sensing
range](#sensing-range) of the
main proximity detector, in centimeters.

The [near] is a
value that represent the presence of a visible surface in the vicinity
of the main proximity detector.

## 6. API

### 6.1. The ProximitySensor Interface

```
[SecureContext, Exposed=Window]
interface ProximitySensor : Sensor {
 constructor(optional SensorOptions sensorOptions = );
 readonly attribute double? distance;
 readonly attribute double? max;
 readonly attribute boolean? near;
};
```

To construct a
[`ProximitySensor`](#proximitysensor) object the user agent must invoke the [construct a
proximity sensor
object](#construct-a-proximity-sensor-object) abstract operation.

#### 6.1.1. The distance attribute

The
[`distance`](#dom-proximitysensor-distance) attribute of the
[`ProximitySensor`](#proximitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"distance\" as arguments.

If the physical object is outside the [sensing
range](#sensing-range), the
attribute must return null.

#### 6.1.2. The max attribute

The
[`max`](#dom-proximitysensor-max) attribute of the
[`ProximitySensor`](#proximitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"max\" as arguments.

#### 6.1.3. The near attribute

The
[`near`](#dom-proximitysensor-near) attribute of the
[`ProximitySensor`](#proximitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"near\" as arguments.

If the physical object is outside the [sensing
range](#sensing-range), the
attribute must return null.

 If the implementation is unable to provide the
[near](#near) value, it could infer the
[near](#near) value from the value of
[distance](#distance). For example,
if [distance](#distance) is not
equal to [max](#max), it could imply
there is a physical object in the [sensing
range](#sensing-range).

## 7. Abstract Operations

### 7.1. Construct a proximity sensor object

: `options`, a
 [`SensorOptions`](https://w3c.github.io/sensors/#dictdef-sensoroptions) object.

output

: A
 [`ProximitySensor`](#proximitysensor) object.

1. Let `allowed` be the result of invoking [check sensor
 policy-controlled
 features](https://w3c.github.io/sensors#check-sensor-policy-controlled-features) with
 [`ProximitySensor`](#proximitysensor).

2. If `allowed` is false, then:

 1. [Throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

3. Let `proximity_sensor` be the new
 [`ProximitySensor`](#proximitysensor) object.

4. Invoke [initialize a sensor
 object](https://w3c.github.io/sensors#initialize-a-sensor-object) with `proximity_sensor` and
 `options`.

5. Return `proximity_sensor`.

## 8. Automation

This section extends [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation) by providing
[Proximity
Sensor](#proximity-sensor-sensor-type)-specific virtual sensor metadata.

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[key](https://infra.spec.whatwg.org/#map-key)

: \"[`proximity`](#proximity-virtual-sensor-type)\"

[value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is the [proximity reading parsing
 algorithm](#proximity-reading-parsing-algorithm).

### 8.1. Proximity reading parsing algorithm

: `parameters`, a JSON
 [`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects)

output

: A [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading) or **undefined**

1. Let `reading` be a new [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading).

2. Let `keys` be the
 [list](https://infra.spec.whatwg.org/#list) « \"`distance`\", \"`max`\" ».

3. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `key` of `keys`

 1. Let `value` be the result of invoking [parse
 single-value number
 reading](https://w3c.github.io/sensors/#parse-single-value-number-reading) with `parameters` and
 `key`.

 1. If `value` is **undefined**.

 1. Return **undefined**.

 2. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[`key`\] to
 `value`\[`key`\].

4. Let `near` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"`near`\".

 1. If `near`'s type is not Boolean

 1. Return **undefined**.

 2. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"`near`\"\] to
 `near`.

5. Return `reading`.

## 9. Limitations of Proximity Sensors

Since most proximity sensors detect electromagnetic radiation (e.g., an
infrared light or a magnetic field), certain material properties can
interfere with the sensor's ability to sense the presence of a physical
object. Things that can interfere with a sensor include, but are not
limited to, the material's translucency, reflectiveness, color,
temperature, chemical composition, and even the angle at which the
physical object is reflecting the radiation back at the sensor. As such,
proximity sensors should not be relied on as a means to measure
distance. The only thing that can be deduced from a proximity sensor is
that a physical object is somewhere in the distance between the minimum
sensing distance and the maximum sensing distance with some degree of
certainty.

## 10. Acknowledgements

Tobie Langel for the work on Generic Sensor API and inputs on this
specification. Doug Turner for the initial prototype and Marcos Caceres
for the test suite.

## 11. Conformance

Conformance requirements are expressed with a combination of descriptive
assertions and RFC 2119 terminology. The key words \"MUST\", \"MUST
NOT\", \"REQUIRED\", \"SHALL\", \"SHALL NOT\", \"SHOULD\", \"SHOULD
NOT\", \"RECOMMENDED\", \"MAY\", and \"OPTIONAL\" in the normative parts
of this document are to be interpreted as described in RFC 2119.
However, for readability, these words do not appear in all uppercase
letters in this specification.

All of the text of this specification is normative except sections
explicitly marked as non-normative, examples, and notes.
[\[RFC2119\]](#biblio-rfc2119 "Key words for use in RFCs to Indicate Requirement Levels")

A [conformant user agent] must implement all the requirements listed
in this specification that are applicable to user agents.

The IDL fragments in this specification must be interpreted as required
for conforming IDL fragments, as described in the Web IDL specification.
[\[WEBIDL\]](#biblio-webidl "Web IDL Standard")
