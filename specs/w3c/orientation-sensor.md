## 1. Introduction

The Orientation Sensor API extends the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
to provide generic information describing the device's physical
orientation in relation to a three dimensional Cartesian coordinate
system.

The
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) class inherits from the
[`OrientationSensor`](#orientationsensor) interface and describes the device's physical
orientation in relation to the [Earth's reference coordinate
system](#earths-reference-coordinate-system).

Other subclasses describe the orientation in relation to other
stationary directions, such as true north, or non stationary directions,
like in relation to a devices own z-position, drifting towards its
latest most stable z-position.

The data provided by the
[`OrientationSensor`](#orientationsensor) subclasses are similar to data from
[`DeviceOrientationEvent`](https://www.w3.org/TR/2016/CR-orientation-event-20160818/#deviceorientation_event), but the Orientation Sensor API has the following
significant differences:

1. The Orientation Sensor API represents orientation data in
 WebGL-compatible formats (quaternion, rotation matrix).

2. The Orientation Sensor API satisfies stricter latency requirements.

3. Unlike
 [`DeviceOrientationEvent`](https://www.w3.org/TR/2016/CR-orientation-event-20160818/#deviceorientation_event), the
 [`OrientationSensor`](#orientationsensor) subclasses explicitly define which
 [low-level](https://w3c.github.io/sensors/#low-level) motion sensors are used to obtain the orientation
 data, thus obviating possible interoperability issues.

4. Instances of
 [`OrientationSensor`](#orientationsensor) subclasses are configurable via
 [`SensorOptions`](https://w3c.github.io/sensors/#dictdef-sensoroptions) constructor parameter.

## 2. Use Cases and Requirements

The use cases and requirements are discussed in the [Motion Sensors
Explainer](https://w3c.github.io/motion-sensors/#usecases-and-requirements)
document.

## 3. Examples

``` highlight
const sensor = new AbsoluteOrientationSensor();
const mat4 = new Float32Array(16);
sensor.start();
sensor.onerror = event => console.log(event.error.name, event.error.message);

sensor.onreading = () => {
 sensor.populateMatrix(mat4);
};
```

``` highlight
const sensor = new AbsoluteOrientationSensor({ frequency: 60 });
const mat4 = new Float32Array(16);
sensor.start();
sensor.onerror = event => console.log(event.error.name, event.error.message);

function draw(timestamp) {
 window.requestAnimationFrame(draw);
 try {
 sensor.populateMatrix(mat4);
 } catch(e) {
 // mat4 has not been updated.
 }
 // Drawing...
}

window.requestAnimationFrame(draw);
```

## 4. Security and Privacy Considerations

There are no specific security and privacy considerations beyond those
described in the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API").

## 5. Model

The
[`OrientationSensor`](#orientationsensor) class extends the
[`Sensor`](https://w3c.github.io/sensors/#sensor) class and provides generic interface representing
device orientation data.

To access the [Orientation Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type)'s [latest
reading](https://w3c.github.io/sensors/#latest-reading), the user agent must invoke [request sensor
access](https://w3c.github.io/sensors/#request-sensor-access) abstract operation for each of the
[low-level](https://w3c.github.io/sensors/#low-level) sensors used by the concrete orientation sensor. The
table below describes mapping between concrete orientation sensors and
permission tokens defined by
[low-level](https://w3c.github.io/sensors/#low-level) sensors.

OrientationSensor subclass

Permission tokens

[`AbsoluteOrientationSensor`](#absoluteorientationsensor)

\"`accelerometer`\", \"`gyroscope`\", \"`magnetometer`\"

[`RelativeOrientationSensor`](#relativeorientationsensor)

\"`accelerometer`\", \"`gyroscope`\"

The
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) is a [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by strings \"accelerometer\", \"gyroscope\"
and \"magnetometer\" . Its [default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is `'self'`.

The
[`RelativeOrientationSensor`](#relativeorientationsensor) is a [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by strings \"accelerometer\" and
\"gyroscope\". Its [default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is `'self'`.

A [latest
reading](https://w3c.github.io/sensors/#latest-reading) for a
[`Sensor`](https://w3c.github.io/sensors/#sensor) of [Orientation
Sensor](#orientation-sensor) [sensor
type](https://w3c.github.io/sensors/#sensor-type) includes an
[entry](https://infra.spec.whatwg.org/#map-entry) whose
[key](https://infra.spec.whatwg.org/#map-key) is \"quaternion\" and whose
[value](https://infra.spec.whatwg.org/#map-value) contains a four element
[list](https://infra.spec.whatwg.org/#list). The elements of the
[list](https://infra.spec.whatwg.org/#list) are equal to components of a unit quaternion
[\[QUATERNIONS\]](#biblio-quaternions "Quaternion")
\[V~x~ \* sin(θ/2), V~y~ \* sin(θ/2), V~z~ \* sin(θ/2), cos(θ/2)\] where
V is the unit vector (whose elements are V~x~, V~y~, and V~z~)
representing the axis of rotation, and θ is the rotation angle about the
axis defined by the unit vector V.

 The quaternion components are arranged in the
[list](https://infra.spec.whatwg.org/#list) as \[q~1~, q~2~, q~3~, q~0~\]
[\[QUATERNIONS\]](#biblio-quaternions "Quaternion"),
i.e. the components representing the vector part of the quaternion go
first and the scalar part component which is equal to cos(θ/2) goes
after. This order is used for better compatibility with the most of the
existing WebGL frameworks, however other libraries could use a different
order when exposing quaternion as an array, e.g. \[q~0~, q~1~, q~2~,
q~3~\].

The concrete
[`OrientationSensor`](#orientationsensor) subclasses that are created through
[sensor-fusion](https://w3c.github.io/sensors/#sensor-fusion) of the
[low-level](https://w3c.github.io/sensors/#low-level) motion sensors are presented in the table below:

OrientationSensor subclass

[Low-level](https://w3c.github.io/sensors/#low-level) motion sensors

[`AbsoluteOrientationSensor`](#absoluteorientationsensor)

[`Accelerometer`](https://w3c.github.io/accelerometer/#accelerometer),
[`Gyroscope`](https://w3c.github.io/gyroscope/#gyroscope),
[`Magnetometer`](https://w3c.github.io/magnetometer/#magnetometer)

[`RelativeOrientationSensor`](#relativeorientationsensor)

[`Accelerometer`](https://w3c.github.io/accelerometer/#accelerometer),
[`Gyroscope`](https://w3c.github.io/gyroscope/#gyroscope)

[`Accelerometer`](https://w3c.github.io/accelerometer/#accelerometer),
[`Gyroscope`](https://w3c.github.io/gyroscope/#gyroscope) and
[`Magnetometer`](https://w3c.github.io/magnetometer/#magnetometer)
[low-level](https://w3c.github.io/sensors/#low-level) sensors are defined in
[\[ACCELEROMETER\]](#biblio-accelerometer "Accelerometer"),
[\[GYROSCOPE\]](#biblio-gyroscope "Gyroscope"), and
[\[MAGNETOMETER\]](#biblio-magnetometer "Magnetometer")
specifications respectively. The [sensor
fusion](https://w3c.github.io/sensors/#sensor-fusion) is platform specific and can happen in software or
hardware, i.e. on a sensor hub.

This example code explicitly queries
permissions for
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) before calling
[`start()`](https://w3c.github.io/sensors/#dom-sensor-start).

``` highlight
const sensor = new AbsoluteOrientationSensor();
Promise.all([navigator.permissions.query({ name: "accelerometer" }),
 navigator.permissions.query({ name: "magnetometer" }),
 navigator.permissions.query({ name: "gyroscope" })])
 .then(results => {
 if (results.every(result => result.state === "granted")) {
 sensor.start();
 ...
 } else {
 console.log("No permissions to use AbsoluteOrientationSensor.");
 }
 });
```

Another approach is to simply call
[`start()`](https://w3c.github.io/sensors/#dom-sensor-start) and subscribe to
[`onerror`](https://w3c.github.io/sensors/#dom-sensor-onerror) [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers).

``` highlight
const sensor = new AbsoluteOrientationSensor();
sensor.onerror = event => {
 if (event.error.name === 'NotAllowedError')
 console.log("No permissions to use AbsoluteOrientationSensor.");
};
sensor.start();
```

### 5.1. The AbsoluteOrientationSensor Model

The [Absolute Orientation Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type) represents the sensor described in [Motion Sensors
Explainer
§ absolute-orientation](https://w3c.github.io/motion-sensors/#absolute-orientation).
Its associated [extension sensor
interface](https://w3c.github.io/sensors/#extension-sensor-interface) is
[`AbsoluteOrientationSensor`](#absoluteorientationsensor), a subclass of
[`OrientationSensor`](#orientationsensor). Its associated [virtual sensor
type](https://w3c.github.io/sensors/#virtual-sensor-type) is
\"[`absolute-orientation`](https://w3c.github.io/deviceorientation/#absolute-orientation-virtual-sensor-type)\".

For the absolute orientation sensor the value of [latest
reading](https://w3c.github.io/sensors/#latest-reading)\[\"quaternion\"\] represents the rotation of a device's
[local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) in relation to the [Earth's reference coordinate
system]
defined as a three dimensional Cartesian coordinate system (x, y, z),
where:

- x-axis is a vector product of y.z that is tangential to the ground and
 points east,

- y-axis is tangential to the ground and points towards magnetic north,
 and

- z-axis points towards the sky and is perpendicular to the plane made
 up of x and y axes.

The device's [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) is the same as defined for the
[low-level](https://w3c.github.io/sensors/#low-level) motion sensors. It can be either the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system) or the [screen coordinate
system](https://w3c.github.io/accelerometer/#screen-coordinate-system).

 Figure below represents the case where device's [local
coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) and the [Earth's reference coordinate
system](#earths-reference-coordinate-system) are aligned, therefore, orientation sensor's [latest
reading](https://w3c.github.io/sensors/#latest-reading) would represent 0 (rad)
[\[SI\]](#biblio-si "SI Brochure: The International System of Units (SI), 8th edition")
rotation about each axis.

![AbsoluteOrientationSensor coordinate
system.](images/absolute_orientation_sensor_coordinate_system.png){srcset="images/absolute_orientation_sensor_coordinate_system.svg"
style="display: block;margin: auto;"}

### 5.2. The RelativeOrientationSensor Model

The [Relative Orientation Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type) represents the sensor described in [Motion Sensors
Explainer
§ relative-orientation](https://w3c.github.io/motion-sensors/#relative-orientation).
Its associated [extension sensor
interface](https://w3c.github.io/sensors/#extension-sensor-interface) is
[`RelativeOrientationSensor`](#relativeorientationsensor), a subclass of
[`OrientationSensor`](#orientationsensor). Its associated [virtual sensor
type](https://w3c.github.io/sensors/#virtual-sensor-type) is
\"[`relative-orientation`](https://w3c.github.io/deviceorientation/#relative-orientation-virtual-sensor-type)\".

For the relative orientation sensor the value of [latest
reading](https://w3c.github.io/sensors/#latest-reading)\[\"quaternion\"\] represents the rotation of a device's
[local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) in relation to a [stationary reference coordinate
system](#stationary-reference-coordinate-system). The [stationary reference coordinate
system](#stationary-reference-coordinate-system) may drift due to the bias introduced by the gyroscope
sensor, thus, the rotation value provided by the sensor, may drift over
time.

The [stationary reference coordinate
system] is defined as an inertial three dimensional
Cartesian coordinate system that remains stationary as the device
hosting the sensor moves through the environment.

The device's [local coordinate
system](https://w3c.github.io/sensors/#local-coordinate-system) is the same as defined for the
[low-level](https://w3c.github.io/sensors/#low-level) motion sensors. It can be either the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system) or the [screen coordinate
system](https://w3c.github.io/accelerometer/#screen-coordinate-system).

 The relative orientation sensor data could be more
accurate than the one provided by absolute orientation sensor, as the
sensor is not affected by magnetic fields.

## 6. API

### 6.1. The OrientationSensor Interface

```
typedef (Float32Array or Float64Array or DOMMatrix) RotationMatrixType;

[SecureContext, Exposed=Window]
interface OrientationSensor : Sensor {
 readonly attribute FrozenArray<double>? quaternion;
 undefined populateMatrix(RotationMatrixType targetMatrix);
};

enum OrientationSensorLocalCoordinateSystem { "device", "screen" };

dictionary OrientationSensorOptions : SensorOptions {
 OrientationSensorLocalCoordinateSystem referenceFrame = "device";
};
```

#### 6.1.1. OrientationSensor.quaternion

Returns a four-element
[`FrozenArray`](https://webidl.spec.whatwg.org/#idl-frozen-array) whose elements contain the components of the unit
quaternion representing the device orientation. In other words, this
attribute returns the result of invoking [get value from latest
reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with this and \"quaternion\" as arguments.

#### 6.1.2. OrientationSensor.populateMatrix()

[`populateMatrix(targetMatrix)`](#dom-orientationsensor-populatematrix) method steps are:

1. If `targetMatrix` is of type
 [`Float32Array`](https://webidl.spec.whatwg.org/#idl-Float32Array) or
 [`Float64Array`](https://webidl.spec.whatwg.org/#idl-Float64Array) with a size less than sixteen,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 \"[`TypeError`](https://webidl.spec.whatwg.org/#exceptiondef-typeerror)\" exception and abort these steps.

2. Let `quaternion` be the result of invoking [get value
 from latest
 reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with
 [this](https://webidl.spec.whatwg.org/#this) and \"quaternion\" as arguments.

3. If `quaternion` is `null`,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 \"[`NotReadableError`](https://webidl.spec.whatwg.org/#notreadableerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

4. Let `rotationMatrix` be the result of [converting a
 quaternion to rotation
 matrix](#converting-a-quaternion-to-rotation-matrix) with `quaternion`\[0\],
 `quaternion`\[1\], `quaternion`\[2\], and
 `quaternion`\[3\].

5. If `targetMatrix` is of
 [`Float32Array`](https://webidl.spec.whatwg.org/#idl-Float32Array) or
 [`Float64Array`](https://webidl.spec.whatwg.org/#idl-Float64Array) type, run these sub-steps:

 1. Set `targetMatrix`\[0\] =
 `rotationMatrix`\[0\]

 2. Set `targetMatrix`\[1\] =
 `rotationMatrix`\[1\]

 3. Set `targetMatrix`\[2\] =
 `rotationMatrix`\[2\]

 4. Set `targetMatrix`\[3\] =
 `rotationMatrix`\[3\]

 5. Set `targetMatrix`\[4\] =
 `rotationMatrix`\[4\]

 6. Set `targetMatrix`\[5\] =
 `rotationMatrix`\[5\]

 7. Set `targetMatrix`\[6\] =
 `rotationMatrix`\[6\]

 8. Set `targetMatrix`\[7\] =
 `rotationMatrix`\[7\]

 9. Set `targetMatrix`\[8\] =
 `rotationMatrix`\[8\]

 10. Set `targetMatrix`\[9\] =
 `rotationMatrix`\[9\]

 11. Set `targetMatrix`\[10\] =
 `rotationMatrix`\[10\]

 12. Set `targetMatrix`\[11\] =
 `rotationMatrix`\[11\]

 13. Set `targetMatrix`\[12\] =
 `rotationMatrix`\[12\]

 14. Set `targetMatrix`\[13\] =
 `rotationMatrix`\[13\]

 15. Set `targetMatrix`\[14\] =
 `rotationMatrix`\[14\]

 16. Set `targetMatrix`\[15\] =
 `rotationMatrix`\[15\]

6. If `targetMatrix` is of
 [`DOMMatrix`](https://drafts.csswg.org/geometry-1/#dommatrix) type, run these sub-steps:

 1. Set `targetMatrix`.m11 =
 `rotationMatrix`\[0\]

 2. Set `targetMatrix`.m12 =
 `rotationMatrix`\[1\]

 3. Set `targetMatrix`.m13 =
 `rotationMatrix`\[2\]

 4. Set `targetMatrix`.m14 =
 `rotationMatrix`\[3\]

 5. Set `targetMatrix`.m21 =
 `rotationMatrix`\[4\]

 6. Set `targetMatrix`.m22 =
 `rotationMatrix`\[5\]

 7. Set `targetMatrix`.m23 =
 `rotationMatrix`\[6\]

 8. Set `targetMatrix`.m24 =
 `rotationMatrix`\[7\]

 9. Set `targetMatrix`.m31 =
 `rotationMatrix`\[8\]

 10. Set `targetMatrix`.m32 =
 `rotationMatrix`\[9\]

 11. Set `targetMatrix`.m33 =
 `rotationMatrix`\[10\]

 12. Set `targetMatrix`.m34 =
 `rotationMatrix`\[11\]

 13. Set `targetMatrix`.m41 =
 `rotationMatrix`\[12\]

 14. Set `targetMatrix`.m42 =
 `rotationMatrix`\[13\]

 15. Set `targetMatrix`.m43 =
 `rotationMatrix`\[14\]

 16. Set `targetMatrix`.m44 =
 `rotationMatrix`\[15\]

### 6.2. The AbsoluteOrientationSensor Interface

```
[SecureContext, Exposed=Window]
interface AbsoluteOrientationSensor : OrientationSensor {
 constructor(optional OrientationSensorOptions sensorOptions = );
};
```

To construct an
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) object the user agent must invoke the [construct an
orientation sensor
object](#construct-an-orientation-sensor-object) abstract operation for the
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) interface.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for
[`AbsoluteOrientationSensor`](#absoluteorientationsensor) are \"frequency\" and \"referenceFrame\".

### 6.3. The RelativeOrientationSensor Interface

```
[SecureContext, Exposed=Window]
interface RelativeOrientationSensor : OrientationSensor {
 constructor(optional OrientationSensorOptions sensorOptions = );
};
```

To construct a
[`RelativeOrientationSensor`](#relativeorientationsensor) object the user agent must invoke the [construct an
orientation sensor
object](#construct-an-orientation-sensor-object) abstract operation for the
[`RelativeOrientationSensor`](#relativeorientationsensor) interface.

[Supported sensor
options](https://w3c.github.io/sensors/#supported-sensor-options) for
[`RelativeOrientationSensor`](#relativeorientationsensor) are \"frequency\" and \"referenceFrame\".

## 7. Abstract Operations

### 7.1. Construct an Orientation Sensor object

: `orientation_interface`, an
 [interface](https://webidl.spec.whatwg.org/#dfn-interface)
 [identifier](https://webidl.spec.whatwg.org/#dfn-identifier) whose [inherited
 interfaces](https://webidl.spec.whatwg.org/#dfn-inherited-interfaces) contains
 [`OrientationSensor`](#orientationsensor).

: `options`, a
 [`OrientationSensorOptions`](#dictdef-orientationsensoroptions) object.

output

: An
 [`OrientationSensor`](#orientationsensor) object.

1. Let `allowed` be the result of invoking [check sensor
 policy-controlled
 features](https://w3c.github.io/sensors/#check-sensor-policy-controlled-features) with the
 [interface](https://webidl.spec.whatwg.org/#dfn-interface) identified by `orientation_interface`.

2. If `allowed` is false, then:

 1. [Throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

3. Let `orientation` be a new instance of the
 [interface](https://webidl.spec.whatwg.org/#dfn-interface) identified by `orientation_interface`.

4. Invoke [initialize a sensor
 object](https://w3c.github.io/sensors/#initialize-a-sensor-object) with `orientation` and
 `options`.

5. If
 `options`.[`referenceFrame`](#dom-orientationsensoroptions-referenceframe) is \"screen\", then:

 1. Define [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) for `orientation` as the [screen
 coordinate
 system](https://w3c.github.io/accelerometer/#screen-coordinate-system).

6. Otherwise, define [local coordinate
 system](https://w3c.github.io/sensors/#local-coordinate-system) for `orientation` as the [device
 coordinate
 system](https://w3c.github.io/accelerometer/#device-coordinate-system).

7. Return `orientation`.

### 7.2. Convert quaternion to rotation matrix

The [convert a quaternion to rotation
matrix](#converting-a-quaternion-to-rotation-matrix) algorithm creates a
[list](https://infra.spec.whatwg.org/#list) representation of a rotation matrix in column-major
order converted from a quaternion
[\[QUATCONV\]](#biblio-quatconv "Advanced animation and rendering techniques., page 362"),
as shown below:

![Converting quaternion to rotation
matrix.](images/quaternion_to_rotation_matrix.png){height="205"
style="display: block;margin: auto; width: 50%; height: 50%;"
width="795"}

where:

- W = cos(θ/2)

- X = V~x~ \* sin(θ/2)

- Y = V~y~ \* sin(θ/2)

- Z = V~z~ \* sin(θ/2)

To [convert a quaternion to rotation
matrix] given a number `x`, a number `y`, a
number `z`, and a number `w`:

1. Let `m11` be 1 - 2 \* y \* y - 2 \* z \* z

2. Let `m12` be 2 \* x \* y - 2 \* z \* w

3. Let `m13` be 2 \* x \* z + 2 \* y \* w

4. Let `m14` be 0

5. Let `m21` be 2 \* x \* y + 2 \* z \* w

6. Let `m22` be 1 - 2 \* x \* x - 2 \* z \* z

7. Let `m23` be 2 \* y \* z - 2 \* x \* w

8. Let `m24` be 0

9. Let `m31` be 2 \* x \* z - 2 \* y \* w

10. Let `m32` be 2 \* y \* z + 2 \* x \* w

11. Let `m33` be 1 - 2 \* x \* x - 2 \* y \* y

12. Let `m34` be 0

13. Let `m41` be 0

14. Let `m42` be 0

15. Let `m43` be 0

16. Let `m44` be 1

17. Return « `m11`, `m12`, `m13`,
 `m14`, `m21`, `m22`,
 `m23`, `m24`, `m31`,
 `m32`, `m33`, `m34`,
 `m41`, `m42`, `m43`,
 `m44` ».

### 7.3. Create a quaternion from Euler angles

To [create a quaternion from Euler
angles] given a number `alpha`, a number
`beta` and a number `gamma`:

1. Let `alphaInRadians` be `alpha` converted from
 degrees to radians.

2. Let `betaInRadians` be `beta` converted from
 degrees to radians.

3. Let `gammaInRadians` be `gamma` converted from
 degrees to radians.

4. Let `cosZ` be the cosine of (0.5 \*
 `alphaInRadians`).

5. Let `sinZ` be the sine of (0.5 \*
 `alphaInRadians`).

6. Let `cosX` be the cosine of (0.5 \*
 `betaInRadians`).

7. Let `sinX` be the sine of (0.5 \*
 `betaInRadians`).

8. Let `cosY` be the cosine of (0.5 \*
 `gammaInRadians`).

9. Let `sinY` be the sine of (0.5 \*
 `gammaInRadians`).

10. Let `quaternionX` be (`sinX` \*
 `cosY` \* `cosZ` - `cosX` \*
 `sinY` \* `sinZ`).

11. Let `quaternionY` be (`cosX` \*
 `sinY` \* `cosZ` + `sinX` \*
 `cosY` \* `sinZ`).

12. Let `quaternionZ` be (`cosX` \*
 `cosY` \* `sinZ` + `sinX` \*
 `sinY` \* `cosZ`).

13. Let `quaternionW` be (`cosX` \*
 `cosY` \* `cosZ` - `sinX` \*
 `sinY` \* `sinZ`).

14. Return « `quaternionX`, `quaternionY`,
 `quaternionZ`, `quaternionW` ».

## 8. Automation

This section extends [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation) by providing
[Orientation Sensor](#orientation-sensor)-specific virtual sensor metadata.

### 8.1. Modifications to other specifications

This specification integrates with [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation) as
follows.

The [parse orientation data
reading](https://w3c.github.io/deviceorientation/#parse-orientation-data-reading) algorithm is modified as follows:

- Add the following steps after setting `reading`'s
 \"`alpha`\", \"`beta`\", and \"`gamma`\" keys and before returning
 `reading`:

 1. [Set](https://infra.spec.whatwg.org/#map-set) `reading`\[\"`quaternion`\"\] to the
 result of invoking [create a quaternion from Euler
 angles](#create-a-quaternion-from-euler-angles) with `reading`\[\"`alpha`\"\],
 `reading`\[\"`beta`\"\], and
 `reading`\[\"`gamma`\"\].

 This specification does not currently provide a way for
specifying quaternions in WebDriver (and consequently deriving Euler
angles from the quaternion) directly. This decision was made for
simplicity and under the assumption that automation users are much more
likely to work with Euler angles as inputs (or pick specific quaternion
values and provide the corresponding Euler angle values on their own).
Feedback from users with different use cases who are interested in being
able to provide quaternion values directly is welcome via [this
specification's issue
tracker](https://github.com/w3c/orientation-sensor/issues).

### 8.2. Absolute Orientation Sensor automation

The [absolute-orientation virtual sensor
type](https://w3c.github.io/deviceorientation/#absolute-orientation-virtual-sensor-type) and its corresponding entry in the [per-type virtual
sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) are defined in [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation).

### 8.3. Relative Orientation Sensor automation

The [relative-orientation virtual sensor
type](https://w3c.github.io/deviceorientation/#relative-orientation-virtual-sensor-type) and its corresponding entry in the [per-type virtual
sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) are defined in [Device Orientation and Motion
§ automation](https://w3c.github.io/deviceorientation/#automation).

## 9. Acknowledgements

Tobie Langel for the work on Generic Sensor API.
