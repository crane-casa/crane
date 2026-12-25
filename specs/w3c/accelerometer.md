## 1. Introduction

The [`Accelerometer`](#accelerometer),
[`LinearAccelerationSensor`](#linearaccelerationsensor) and
[`GravitySensor`](#gravitysensor) APIs extends the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
interface to provide information about
[acceleration](#acceleration)
applied to device's X, Y and Z axis in [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) defined by device.

## 2. Examples

``` highlight
let sensor = new Accelerometer();
sensor.start();

sensor.onreading = () => {
 console.log("Acceleration along X-axis: " + sensor.x);
 console.log("Acceleration along Y-axis: " + sensor.y);
 console.log("Acceleration along Z-axis: " + sensor.z);
}

sensor.onerror = event => console.log(event.error.name, event.error.message);
```

The following example shows how to use
gravity sensor that provides readings in the [screen coordinate
system](#screen-coordinate-system). The snippet will print message to the console when the
[dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen) is perpendicular to the ground and bottom of the
rendered web page is pointing downwards.

``` highlight
let sensor = new GravitySensor({frequency: 5, referenceFrame: "screen"});

sensor.onreading = () => {
 if (sensor.y >= 9.8) {
 console.log("Web page is perpendicular to the ground.");
 }
}

sensor.start();
```

The following example detects shake
gesture along x axis of the device, regardless of the orientation of the
[dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen).

``` highlight
const shakeThreshold = 25;

let sensor = new LinearAccelerationSensor({frequency: 60});

sensor.addEventListener('reading', () => {
 if (sensor.x > shakeThreshold) {
 console.log("Shake detected.");
 }
});

sensor.start();
```

## 3. Use Cases and Requirements

The use cases and requirements are listed in the [Motion Sensors
Explainer](https://w3c.github.io/motion-sensors/#usecases-and-requirements)
and [Sensor use cases](https://w3c.github.io/sensors/usecases.html)
documents.

## 4. Security and Privacy Considerations

[Sensor
readings](https://w3c.github.io/sensors/#sensor-reading) provided by inertial sensors, such as accelerometer,
could be used by adversaries to exploit various security threats, for
example,
[keylogging](https://w3c.github.io/sensors/#keystroke-monitoring), [location
tracking](https://w3c.github.io/sensors/#location-tracking),
[fingerprinting](https://w3c.github.io/sensors/#device-fingerprinting) and [user
identifying](https://w3c.github.io/sensors/#user-identifying).

Research papers published by security community, for instance,
[\[KEYSTROKEDEFENSE\]](#biblio-keystrokedefense "Two novel defenses against motion-based keystroke inference attacks"),
indicate that by throttling the frequency, risks of successful attacks
are not fully eliminated, while throttling may greatly affect usefulness
of a web application with legitimate reasons to use the sensors.

The
[\[TOUCHSIGNATURES\]](#biblio-touchsignatures "Touchsignatures: identification of user touch actions and pins based on mobile sensor data via javascript")
and
[\[ACCESSORY\]](#biblio-accessory "ACCessory: password inference using accelerometers on smartphones")
research papers propose that implementations can provide visual
indication when inertial sensors are in use and/or require explicit user
consent to access [sensor
readings](https://w3c.github.io/sensors/#sensor-reading). These mitigation strategies complement the [generic
mitigations](https://w3c.github.io/sensors/#mitigation-strategies) defined in the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API").

This specification defines an [accelerometer reading quantization
algorithm](#accelerometer-reading-quantization-algorithm) (called from the [get value from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) operation) to mitigate sensor calibration
fingerprinting
[\[SENSORID\]](#biblio-sensorid "SensorID: Sensor Calibration Fingerprinting for Smartphones")
and attacks that rely on high precision sensor readings. The details of
the quantization algorithm follow W3C Privacy Interest Group's
[recommendation](https://github.com/w3c/accelerometer/issues/54).

## 5. Permissions Policy integration

This specification utilizes the [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by the string
\"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\" defined in
[\[DEVICE-ORIENTATION\]](#biblio-device-orientation "Device Orientation and Motion").

## 6. Model

### 6.1. Accelerometer

The [Accelerometer] [sensor
type](https://w3c.github.io/sensors/#sensor-type) has the following associated data:

[Extension sensor interface](https://w3c.github.io/sensors/#extension-sensor-interface)

: [`Accelerometer`](#accelerometer)

[Sensor permission names](https://w3c.github.io/sensors/#sensor-permission-names)

: \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\"

[Sensor feature names](https://w3c.github.io/sensors/#sensor-feature-names)

: [\"accelerometer\"](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)

[Permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: Invoke the [generic sensor permission revocation
 algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with
 \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\".

[Default sensor](https://w3c.github.io/sensors/#default-sensor)

: The device's main accelerometer sensor.

[Virtual sensor type](https://w3c.github.io/sensors/#virtual-sensor-type)

: \"[`accelerometer`](https://w3c.github.io/deviceorientation/#accelerometer-virtual-sensor-type)\"

A [latest
reading](https://w3c.github.io/sensors/#latest-reading) for a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of
[Accelerometer](#accelerometer-sensor-type) [sensor
type](https://w3c.github.io/sensors/#sensor-type) includes three
[entries](https://infra.spec.whatwg.org/#map-entry) whose
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) are \"x\", \"y\", \"z\" and whose
[values](https://infra.spec.whatwg.org/#map-getting-the-values) contain device's
[acceleration](#acceleration)
about the corresponding axes.

The [acceleration] is the rate of change of velocity of a device with respect
to time. Its unit is the metre per second squared (m/s^2^)
[\[SI\]](#biblio-si "SI Brochure: The International System of Units (SI), 8th edition").

The frame of reference for the
[acceleration](#acceleration)
measurement must be inertial, such as, the device in free fall would
provide 0 (m/s^2^) [acceleration](#acceleration) value for each axis.

The sign of the [acceleration](#acceleration) values must be according to the right-hand convention
in a [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) (see figure below).

![Accelerometer coordinate
system.](images/accelerometer_coordinate_system.svg){onerror="if (/\\.svg$/.test(this.src)) this.src='images/accelerometer_coordinate_system.png'"
style="display: block;margin: auto;"}

### 6.2. Linear Acceleration Sensor

The [Linear Acceleration Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type) has the following associated data:

[Extension sensor interface](https://w3c.github.io/sensors/#extension-sensor-interface)

: [`LinearAccelerationSensor`](#linearaccelerationsensor)

[Sensor permission names](https://w3c.github.io/sensors/#sensor-permission-names)

: \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\"

[Sensor feature names](https://w3c.github.io/sensors/#sensor-feature-names)

: [\"accelerometer\"](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)

[Permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: Invoke the [generic sensor permission revocation
 algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with
 \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\".

[Virtual sensor type](https://w3c.github.io/sensors/#virtual-sensor-type)

: \"[`linear-acceleration`](https://w3c.github.io/deviceorientation/#linear-acceleration-virtual-sensor-type)\"

A [latest
reading](https://w3c.github.io/sensors/#latest-reading) for a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of [Linear Acceleration
Sensor](#linear-acceleration-sensor-sensor-type) [sensor
type](https://w3c.github.io/sensors/#sensor-type) includes three
[entries](https://infra.spec.whatwg.org/#map-entry) whose
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) are \"x\", \"y\", \"z\" and whose
[values](https://infra.spec.whatwg.org/#map-getting-the-values) contain device's [linear
acceleration](#linear-acceleration) about the corresponding axes.

The [linear acceleration] is an
[acceleration](#acceleration)
that is applied to the device that hosts the sensor, without the
contribution of a [gravity](#gravity)
force.

 The relationship between
[gravity](#gravity) and [linear
acceleration](#linear-acceleration) is discussed in [Motion Sensors Explainer
§ gravity-and-linear-acceleration](https://w3c.github.io/motion-sensors/#gravity-and-linear-acceleration).

### 6.3. Gravity Sensor

The [Gravity Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type) has the following associated data:

[Extension sensor interface](https://w3c.github.io/sensors/#extension-sensor-interface)

: [`GravitySensor`](#gravitysensor)

[Sensor permission names](https://w3c.github.io/sensors/#sensor-permission-names)

: \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\"

[Sensor feature names](https://w3c.github.io/sensors/#sensor-feature-names)

: [\"accelerometer\"](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)

[Permission revocation algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm)

: Invoke the [generic sensor permission revocation
 algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with
 \"[`accelerometer`](https://w3c.github.io/deviceorientation/#permissiondef-accelerometer)\".

[Virtual sensor type](https://w3c.github.io/sensors/#virtual-sensor-type)

: \"[`gravity`]\"

A [latest
reading](https://w3c.github.io/sensors/#latest-reading) for a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of [Gravity
Sensor](#gravity-sensor-sensor-type) [sensor
type](https://w3c.github.io/sensors/#sensor-type) includes three
[entries](https://infra.spec.whatwg.org/#map-entry) whose
[keys](https://infra.spec.whatwg.org/#map-getting-the-keys) are \"x\", \"y\", \"z\" and whose
[values](https://infra.spec.whatwg.org/#map-getting-the-values) contain the acceleration due to
[gravity](#gravity) about the
corresponding axes.

The [gravity] is
the component of the device's acceleration that prevents its velocity
from increasing toward nearby masses. Devices in free fall for more than
a short period of time may compute incorrect values for the gravity.

 The relationship between
[gravity](#gravity) and [linear
acceleration](#linear-acceleration) is discussed in [Motion Sensors Explainer
§ gravity-and-linear-acceleration](https://w3c.github.io/motion-sensors/#gravity-and-linear-acceleration).

### 6.4. Reference Frame

The [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) represents the reference frame for the
[`Accelerometer`](#accelerometer),
[`LinearAccelerationSensor`](#linearaccelerationsensor), and the
[`GravitySensor`](#gravitysensor)
[readings](https://w3c.github.io/sensors/#sensor-reading). It can be either the [device coordinate
system](#device-coordinate-system) or the [screen coordinate
system](#screen-coordinate-system).

The [device coordinate system] is defined as a three dimensional
Cartesian coordinate system (x, y, z), which is bound to the physical
device. For devices with a display, the origin of the [device coordinate
system](#device-coordinate-system) is the center of the device display. If the device is
held in its default position, the Y-axis points towards the top of the
display, the X-axis points towards the right of the display and Z-axis
is the vector product of X and Y axes and it points outwards from the
display, and towards the viewer. The [device coordinate
system](#device-coordinate-system) remains stationary regardless of the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen) orientation (see figure below).

![Device coordinate
system.](images/device_coordinate_system.svg){onerror="if (/\\.svg$/.test(this.src)) this.src='images/device_coordinate_system.png'"
style="display: block;margin: auto;"}

The [screen coordinate system] is defined as a three dimensional
Cartesian coordinate system (x, y, z), which is bound to the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen). The origin of the [screen coordinate
system](#screen-coordinate-system) in the center of the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen). The Y-axis always points towards the top of the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen), the X-axis points towards the right of the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen) and Z-axis is the vector product of X and Y axes and it
and it points outwards from the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen), and towards the viewer (see figure below).

![Screen coordinate
system.](images/screen_coordinate_system.svg){onerror="if (/\\.svg$/.test(this.src)) this.src='images/screen_coordinate_system.png'"
style="display: block;margin: auto;"}

The main difference between the [device coordinate
system](#device-coordinate-system) and the [screen coordinate
system](#screen-coordinate-system), is that the [screen coordinate
system](#screen-coordinate-system) always follows the [dom
screen](https://www.w3.org/TR/screen-orientation/#dom-screen) orientation, i.e. it will swap X and Y axes in relation
to the device if the [current orientation
type](https://www.w3.org/TR/screen-orientation/#dfn-current-orientation-type) changes. In contrast, the [device coordinate
system](#device-coordinate-system) will always remain stationary relative to the device.

## 7. API

### 7.1. The Accelerometer Interface

```
[SecureContext, Exposed=Window]
interface Accelerometer : Sensor {
 constructor(optional AccelerometerSensorOptions options = );
 readonly attribute double? x;
 readonly attribute double? y;
 readonly attribute double? z;
};

enum AccelerometerLocalCoordinateSystem { "device", "screen" };

dictionary AccelerometerSensorOptions : SensorOptions {
 AccelerometerLocalCoordinateSystem referenceFrame = "device";
};
```

[`new Accelerometer(``options``)`]
constructor steps are to invoke the [construct an accelerometer
object](#construct-an-accelerometer-object) abstract operation with
[this](https://webidl.spec.whatwg.org/#this) and `options`.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for
[`Accelerometer`](#accelerometer) are \"frequency\" and \"referenceFrame\".

#### 7.1.1. Accelerometer.x

The [`x`](#dom-accelerometer-x) attribute of the
[`Accelerometer`](#accelerometer) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"x\" as arguments. It represents the
[acceleration](#acceleration)
along x-axis.

#### 7.1.2. Accelerometer.y

The [`y`](#dom-accelerometer-y) attribute of the
[`Accelerometer`](#accelerometer) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"y\" as arguments. It represents the
[acceleration](#acceleration)
along y-axis.

#### 7.1.3. Accelerometer.z

The [`z`](#dom-accelerometer-z) attribute of the
[`Accelerometer`](#accelerometer) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"z\" as arguments. It represents the
[acceleration](#acceleration)
along z-axis.

### 7.2. The LinearAccelerationSensor Interface

```
[SecureContext, Exposed=Window]
interface LinearAccelerationSensor : Accelerometer {
 constructor(optional AccelerometerSensorOptions options = );
};
```

[`new LinearAccelerationSensor(``options``)`]
constructor steps are to invoke the [construct an accelerometer
object](#construct-an-accelerometer-object) abstract operation with
[this](https://webidl.spec.whatwg.org/#this) and `options`.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for
[`LinearAccelerationSensor`](#linearaccelerationsensor) are \"frequency\" and \"referenceFrame\".

#### 7.2.1. LinearAccelerationSensor.x

The [`x`](#dom-accelerometer-x) attribute of the
[`LinearAccelerationSensor`](#linearaccelerationsensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"x\" as arguments. It represents the
[linear
acceleration](#linear-acceleration) along x-axis.

#### 7.2.2. LinearAccelerationSensor.y

The [`y`](#dom-accelerometer-y) attribute of the
[`LinearAccelerationSensor`](#linearaccelerationsensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"y\" as arguments. It represents the
[linear
acceleration](#linear-acceleration) along y-axis.

#### 7.2.3. LinearAccelerationSensor.z

The [`z`](#dom-accelerometer-z) attribute of the
[`LinearAccelerationSensor`](#linearaccelerationsensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"z\" as arguments. It represents the
[linear
acceleration](#linear-acceleration) along z-axis.

### 7.3. The GravitySensor Interface

```
[SecureContext, Exposed=Window]
interface GravitySensor : Accelerometer {
 constructor(optional AccelerometerSensorOptions options = );
};
```

[`new GravitySensor(``options``)`]
constructor steps are to invoke the [construct an accelerometer
object](#construct-an-accelerometer-object) abstract operation with
[this](https://webidl.spec.whatwg.org/#this) and `options`.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for
[`GravitySensor`](#gravitysensor) are \"frequency\" and \"referenceFrame\".

#### 7.3.1. GravitySensor.x

The [`x`](#dom-accelerometer-x) attribute of the
[`GravitySensor`](#gravitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"x\" as arguments. It represents the
effect of [acceleration](#acceleration) along x-axis due to
[gravity](#gravity).

#### 7.3.2. GravitySensor.y

The [`y`](#dom-accelerometer-y) attribute of the
[`GravitySensor`](#gravitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"y\" as arguments. It represents the
effect of [acceleration](#acceleration) along y-axis due to
[gravity](#gravity).

#### 7.3.3. GravitySensor.z

The [`z`](#dom-accelerometer-z) attribute of the
[`GravitySensor`](#gravitysensor) interface returns the result of invoking [get value
from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with `this` and \"z\" as arguments. It represents the
effect of [acceleration](#acceleration) along z-axis due to
[gravity](#gravity).

## 8. Abstract Operations

### 8.1. Construct an accelerometer object

: `object`, an
 [`Accelerometer`](#accelerometer),
 [`LinearAccelerationSensor`](#linearaccelerationsensor) or
 [`GravitySensor`](#gravitysensor) object.

: `options`, a
 [`AccelerometerSensorOptions`](#dictdef-accelerometersensoroptions) object.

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
 `options`.[`referenceFrame`](#dom-accelerometersensoroptions-referenceframe) is \"screen\", then:

 1. Set `object`'s [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) to the [screen coordinate
 system](#screen-coordinate-system).

5. Otherwise, define `object`'s [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) to the [device coordinate
 system](#device-coordinate-system).

### 8.2. Accelerometer reading quantization algorithm

The
[Accelerometer](#accelerometer-sensor-type) [sensor
type](https://w3c.github.io/sensors/#sensor-type) defines the following [reading quantization
algorithm](https://w3c.github.io/sensors/#reading-quantization-algorithm):

: `reading`, a [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

output

: A [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

1. Let `quantizedReading` be `reading`.

2. If `quantizedReading`\[\"x\"\] is not null, set
 `quantizedReading`\[\"x\"\] to the nearest 0.1 m/s^2^.

3. If `quantizedReading`\[\"y\"\] is not null, set
 `quantizedReading`\[\"y\"\] to the nearest 0.1 m/s^2^.

4. If `quantizedReading`\[\"z\"\] is not null, set
 `quantizedReading`\[\"z\"\] to the nearest 0.1 m/s^2^.

5. Return `quantizedReading`.

## 9. Automation

This section extends [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation) by providing
[Accelerometer](#accelerometer-sensor-type)-specific virtual sensor metadata. Some of the [virtual
sensor
types](https://w3c.github.io/sensors/#virtual-sensor-type) used by this specification are defined in
[\[DEVICE-ORIENTATION\]](#biblio-device-orientation "Device Orientation and Motion").

### 9.1. Accelerometer automation

The [accelerometer virtual sensor
type](https://w3c.github.io/deviceorientation/#accelerometer-virtual-sensor-type) and its corresponding entry in the [per-type virtual
sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) are defined in [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation).

### 9.2. Linear Accelerometer automation

The [linear-acceleration virtual sensor
type](https://w3c.github.io/deviceorientation/#linear-acceleration-virtual-sensor-type) and its corresponding entry in the [per-type virtual
sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) are defined in [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation).

### 9.3. Gravity automation

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[key](https://infra.spec.whatwg.org/#map-key)

: \"[`gravity`](#gravity-virtual-sensor-type)\"

[value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse xyz
 reading](https://w3c.github.io/sensors/#parse-xyz-reading).

## 10. Acknowledgements

Tobie Langel for the work on Generic Sensor API.

W3C Privacy Interest Group and Paul Jensen for the sensor calibration
fingerprinting mitigation proposal and discussion.
