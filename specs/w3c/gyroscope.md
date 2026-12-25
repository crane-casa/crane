## 1. Introduction

The Gyroscope API extends the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
to provide information about the angular velocity around the device's
local X, Y and Z axis in terms of radian per seconds units.

## 2. Use Cases and Requirements

The use cases and requirements are addressed in the [Motion Sensors
Explainer](https://w3c.github.io/motion-sensors/#usecases-and-requirements)
document.

## 3. Examples

``` highlight
let sensor = new Gyroscope();
sensor.start();

sensor.onreading = () => {
 console.log("Angular velocity around the X-axis " + sensor.x);
 console.log("Angular velocity around the Y-axis " + sensor.y);
 console.log("Angular velocity around the Z-axis " + sensor.z);
};

sensor.onerror = event => console.log(event.error.name, event.error.message);
```

## 4. Security and Privacy Considerations

[Sensor
readings](https://w3c.github.io/sensors/#sensor-reading) provided by inertial sensors, such as gyroscope, could
be used by adversaries to exploit various security threats, for example,
[keylogging](https://w3c.github.io/sensors/#keystroke-monitoring), [location
tracking](https://w3c.github.io/sensors/#location-tracking),
[fingerprinting](https://w3c.github.io/sensors/#device-fingerprinting), [user
identifying](https://w3c.github.io/sensors/#user-identifying) and even
[eavesdropping](https://w3c.github.io/sensors/#eavesdropping).

Research papers published by security community, for instance,
[\[KEYSTROKEDEFENSE\]](#biblio-keystrokedefense "Two novel defenses against motion-based keystroke inference attacks"),
indicate that by throttling the frequency, risks of successful attacks
are not fully eliminated, while throttling may greatly affect usefulness
of a web application with legitimate reasons to use the sensors.

The
[\[TOUCHSIGNATURES\]](#biblio-touchsignatures "Touchsignatures: identification of user touch actions and pins based on mobile sensor data via javascript")
research paper proposes that implementations can provide visual
indication when inertial sensors are in use and/or require explicit user
consent to access [sensor
readings](https://w3c.github.io/sensors/#sensor-reading). These mitigation strategies complement the [generic
mitigations](https://w3c.github.io/sensors/#mitigation-strategies) defined in the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API").

## 5. Permissions Policy integration

This specification utilizes the [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by the string
\"[`gyroscope`](https://w3c.github.io/deviceorientation/#permissiondef-gyroscope)\" defined in
[\[DEVICE-ORIENTATION\]](#biblio-device-orientation "Device Orientation and Motion").

## 6. Model

The [Gyroscope] [sensor
type](https://w3c.github.io/sensors/#sensor-type) has the following associated data:

[Extension sensor interface](https://w3c.github.io/sensors/#extension-sensor-interface)

: [`Gyroscope`](#gyroscope)

[Sensor permission names](https://w3c.github.io/sensors/#sensor-permission-names)

: \"[`gyroscope`](https://w3c.github.io/deviceorientation/#permissiondef-gyroscope)\"

[Sensor feature names](https://w3c.github.io/sensors/#sensor-feature-names)

: [\"gyroscope\"](https://w3c.github.io/deviceorientation/#permissiondef-gyroscope)

[Permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: Invoke the [generic sensor permission revocation
 algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with
 \"[`gyroscope`](https://w3c.github.io/deviceorientation/#permissiondef-gyroscope)\".

[Default sensor](https://w3c.github.io/sensors/#default-sensor)

: The device's main gyroscope sensor.

[Virtual sensor type](https://w3c.github.io/sensors/#virtual-sensor-type)

: \"[`gyroscope`](https://w3c.github.io/deviceorientation/#gyroscope-virtual-sensor-type)\"

A [latest
reading](https://w3c.github.io/sensors/#latest-reading) of a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of
[Gyroscope](#gyroscope-sensor-type) [sensor
type](https://w3c.github.io/sensors/#sensor-type) includes three
[entries](https://infra.spec.whatwg.org/#map-entry) whose
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) are \"x\", \"y\", \"z\" and whose
[values](https://infra.spec.whatwg.org/#map-getting-the-values) contain current [angular
velocity](#angular-velocity)
about the corresponding axes.

The [angular velocity] is the rate at which the device rotates
about a specified axis in a [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) defined by the device. Its unit is the radian per
second (rad/s)
[\[SI\]](#biblio-si "SI Brochure: The International System of Units (SI), 8th edition").

The sign of the current [angular
velocity](#angular-velocity)
depends on the rotation direction and it must be according to the
right-hand convention in a [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) defined by the device, such that positive rotation
around an axis is clockwise when viewed along the positive direction of
the axis (see figure below).

![Device\'s local coordinate system and
rotation.](images/gyroscope_sensor_coordinate_system.png){srcset="images/gyroscope_sensor_coordinate_system.svg"}

### 6.1. Reference Frame

The [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) represents the reference frame for the
[`Gyroscope`](#gyroscope)
[readings](https://w3c.github.io/sensors/#sensor-reading). It can be either the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system) or the [screen coordinate
system](https://w3c.github.io/accelerometer/#screen-coordinate-system).

## 7. API

### 7.1. The Gyroscope Interface

```
[SecureContext, Exposed=Window]
interface Gyroscope : Sensor {
 constructor(optional GyroscopeSensorOptions sensorOptions = );
 readonly attribute double? x;
 readonly attribute double? y;
 readonly attribute double? z;
};

enum GyroscopeLocalCoordinateSystem { "device", "screen" };

dictionary GyroscopeSensorOptions : SensorOptions {
 GyroscopeLocalCoordinateSystem referenceFrame = "device";
};
```

[`new Gyroscope(``sensorOptions``)`]
constructor steps are to invoke the [construct a gyroscope
object](#construct-a-gyroscope-object) abstract operation with
[this](https://webidl.spec.whatwg.org/#this) and `sensorOptions`.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for [`Gyroscope`](#gyroscope) are \"frequency\" and \"referenceFrame\".

#### 7.1.1. Gyroscope.x

The [`x`](#dom-gyroscope-x) attribute of the
[`Gyroscope`](#gyroscope)
interface represents the current [angular
velocity](#angular-velocity)
around X-axis. In other words, this attribute returns the result of
invoking [get value from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"x\" as arguments.

#### 7.1.2. Gyroscope.y

The [`y`](#dom-gyroscope-y) attribute of the
[`Gyroscope`](#gyroscope)
interface represents the current [angular
velocity](#angular-velocity)
around Y-axis. In other words, this attribute returns the result of
invoking [get value from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"y\" as arguments.

#### 7.1.3. Gyroscope.z

The [`z`](#dom-gyroscope-z) attribute of the
[`Gyroscope`](#gyroscope)
interface represents the current [angular
velocity](#angular-velocity)
around Z-axis. In other words, this attribute returns the result of
invoking [get value from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"z\" as arguments.

## 8. Abstract Operations

### 8.1. Construct a Gyroscope object

: `object`, a
 [`Gyroscope`](#gyroscope)
 object.

: `options`, a
 [`GyroscopeSensorOptions`](#dictdef-gyroscopesensoroptions) object.

1. Let `allowed` be the result of invoking [check sensor
 policy-controlled
 features](https://w3c.github.io/sensors/#check-sensor-policy-controlled-features) with `object`'s [sensor
 type](https://w3c.github.io/sensors/#sensor-type).

2. If `allowed` is false, then:

 1. [Throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

3. Invoke [initialize a sensor
 object](https://w3c.github.io/sensors/#initialize-a-sensor-object) with `object` and `options`.

4. If
 `options`.[`referenceFrame`](#dom-gyroscopesensoroptions-referenceframe) is \"screen\", then:

 1. Set `object`'s [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) to the [screen coordinate
 system](https://w3c.github.io/accelerometer/#screen-coordinate-system).

5. Otherwise, define `object`'s [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) to the [device coordinate
 system](https://w3c.github.io/accelerometer/#device-coordinate-system).

## 9. Automation

This section extends [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation) by providing
[Gyroscope](#gyroscope-sensor-type)-specific virtual sensor metadata.

The [gyroscope virtual sensor
type](https://w3c.github.io/deviceorientation/#gyroscope-virtual-sensor-type) and its corresponding entry in the [per-type virtual
sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) are defined in [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation).

## 10. Acknowledgements

Tobie Langel for the work on Generic Sensor API.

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
