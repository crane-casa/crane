## 1. Introduction

*This section is non-normative.*

This specification provides two new DOM events for obtaining information
about the physical orientation and movement of the hosting device. The
information provided by the events is not raw sensor data, but rather
high-level data which is agnostic to the underlying source of
information. Common sources of information include gyroscopes, compasses
and accelerometers.

The
[`deviceorientation`](#def-deviceorientation) event represents the physical orientation of the
device, expressed as a series of rotations from a local coordinate
frame.

The [`devicemotion`](#def-devicemotion) event represents the acceleration of the device,
expressed in Cartesian coordinates in a coordinate frame defined in the
device. It also supplies the rotation rate of the device about a local
coordinate frame. Where practically possible, the event should provide
the acceleration of the device's center of mass.

The following code extracts illustrate basic use of the events.

Registering to receive
[`deviceorientation`](#def-deviceorientation) events:

```
window.addEventListener("deviceorientation", event => {
 // process event.alpha, event.beta and event.gamma
});

// Alternatively...
window.ondeviceorientation = event => {
 // process event.alpha, event.beta and event.gamma
};
```

A device lying flat on a horizontal
surface with the top of the screen pointing West has the following
orientation:

```
{
 alpha: 90,
 beta: 0,
 gamma: 0
};
```

To get the compass heading, one would simply subtract
[`alpha`](#dom-deviceorientationevent-alpha) from 360 degrees. As the device is turned on the
horizontal surface, the compass heading is (360 - alpha).

A user is holding the device in their
hand, with the screen in a vertical plane and the top of the screen
pointing upwards. The value of
[`beta`](#dom-deviceorientationevent-beta) is 90, irrespective of what
[`alpha`](#dom-deviceorientationevent-alpha) and
[`gamma`](#dom-deviceorientationevent-gamma) are.

A user facing a compass heading of
alpha degrees is holding the device in their hand, with the screen in a
vertical plane and the top of the screen pointing to their right. The
orientation of the device is:

```
{
 alpha: 270 - alpha,
 beta: 0,
 gamma: 90
};
```

Registering to receive
[`devicemotion`](#def-devicemotion) events:

```
window.addEventListener("devicemotion", (event) => {
 // Process event.acceleration, event.accelerationIncludingGravity,
 // event.rotationRate and event.interval
});

// Alternatively...
window.ondevicemotion = (event) => {
 // Process event.acceleration, event.accelerationIncludingGravity,
 // event.rotationRate and event.interval
};
```

A device lying flat on a horizontal
surface with the screen upmost has an
[`acceleration`](#dom-devicemotionevent-acceleration) of zero and the following value for
[`accelerationIncludingGravity`](#dom-devicemotionevent-accelerationincludinggravity):

```
{
 x: 0,
 y: 0,
 z: 9.8
};
```

A device in free-fall, with the screen
horizontal and upmost, has an
[`accelerationIncludingGravity`](#dom-devicemotionevent-accelerationincludinggravity) of zero and the following value for acceleration:

```
{
 x: 0,
 y: 0,
 z: -9.8
};
```

A device is mounted in a vehicle, with
the screen in a vertical plane, the top uppermost and facing the rear of
the vehicle. The vehicle is travelling at speed v around a right-hand
bend of radius r. The device records a positive x component for both
[`acceleration`](#dom-devicemotionevent-acceleration) and
[`accelerationIncludingGravity`](#dom-devicemotionevent-accelerationincludinggravity). The device also records a negative value for
[`rotationRate`](#dom-devicemotionevent-rotationrate).[`gamma`](#dom-devicemotioneventrotationrate-gamma):

```
{
 acceleration: {x: v^2/r, y: 0, z: 0},
 accelerationIncludingGravity: {x: v^2/r, y: 9.8, z: 0},
 rotationRate: {alpha: 0, beta: 0, gamma: -v/r*180/pi}
};
```

## 2. Scope

*This section is non-normative.*

Within the scope of this specification are events that represent the
physical orientation and motion of the hosting device. Out of scope are
utilities for manipulating orientation data, such as transformation
libraries, and providing access to raw sensor data or methods for
directly interfacing with these sensors.

## 3. Model

### 3.1. Device Orientation

This specification expresses a device's physical orientation as a series
of rotations relative to an
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) reference coordinate frame.

The sequence of rotation steps is a set of intrinsic Tait-Bryan angles
of type Z - X\' - Y\'\'
([\[EULERANGLES\]](#biblio-eulerangles "Euler Angles"))
that are applied on the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system) defined in
[\[ACCELEROMETER\]](#biblio-accelerometer "Accelerometer")
and summarized below:

- [x] is in the
 plane of the screen or keyboard and is positive towards the right hand
 side of the screen or keyboard.

- [y] is in the
 plane of the screen or keyboard and is positive towards the top of the
 screen or keyboard.

- [z] is
 perpendicular to the screen or keyboard, positive out of the screen or
 keyboard.

For a mobile device such as a phone or tablet, the device coordinate
frame is defined relative to the screen in its standard orientation,
typically portrait. This means that slide-out elements such as keyboards
are not deployed, and swiveling elements such as displays are folded to
their default position.

If the orientation of the screen changes when the device is rotated or a
slide-out keyboard is deployed, this does not affect the orientation of
the coordinate frame relative to the device.

For a laptop computer, the device coordinate frame is defined relative
to the integrated keyboard.

 Developers wanting to detect changes in screen
orientation can refer to
[\[SCREEN-ORIENTATION\]](#biblio-screen-orientation "Screen Orientation").

Rotations use the right-hand convention, such that positive rotation
around an axis is clockwise when viewed along the positive direction of
the axis.

 The coordinate system used by this specification
differs from [CSS Transforms 2 § 4 The Transform Rendering
Model](https://drafts.csswg.org/css-transforms-2/#transform-rendering),
where the y axis is positive to the bottom and rotations follow the
left-hand convention. Additionally,
[`rotateSelf()`](https://drafts.csswg.org/geometry-1/#dom-dommatrix-rotateself) and
[`rotate()`](https://drafts.csswg.org/geometry-1/#dom-dommatrixreadonly-rotate), specified in
[\[GEOMETRY-1\]](#biblio-geometry-1 "Geometry Interfaces Module Level 1"),
apply rotations in an Z - Y\' - X\'\' order, which differs from the
order specified here.

A rotation represented by
[`alpha`](#dom-deviceorientationevent-alpha),
[`beta`](#dom-deviceorientationevent-beta) and
[`gamma`](#dom-deviceorientationevent-gamma) is carried out by the following steps:

1. Rotate the device frame around its
 [z](#device-orientation-z) axis by
 [`alpha`](#dom-deviceorientationevent-alpha) degrees, with
 [`alpha`](#dom-deviceorientationevent-alpha) in \[0, 360).

 ![Device in the initial position, with the reference (XYZ) and body
 (xyz) frames aligned.](start.png){a
 height="450" width="450"}

 ![Device rotated through angle alpha about z axis, with previous
 locations of x and y axes shown as x~0~ and
 y~0~.](c-rotation.png){a height="450"
 width="450"}

2. Rotate the device frame around its
 [x](#device-orientation-x) axis by
 [`beta`](#dom-deviceorientationevent-beta) degrees, with
 [`beta`](#dom-deviceorientationevent-beta) in \[-180, 180).

 ![Device rotated through angle beta about new x axis, with previous
 locations of y and z axes shown as y~0~ and
 z~0~.](a-rotation.png){a height="450"
 width="450"}

3. Rotate the device frame around its
 [y](#device-orientation-y) axis by
 [`gamma`](#dom-deviceorientationevent-gamma) degrees, with
 [`gamma`](#dom-deviceorientationevent-gamma) in \[-90, 90).

 ![Device rotated through angle gamma about new y axis, with previous
 locations of x and z axes shown as x~0~ and
 z~0~.](b-rotation.png){a height="450"
 width="450"}

 This choice of angles follows mathematical convention,
but means that alpha is in the opposite sense to a compass heading. It
also means that the angles do not match the roll-pitch-yaw convention
used in vehicle dynamics.

#### 3.1.1. Choice of reference coordinate system

A device's orientation is always relative to another coordinate system,
whose choice influences the kind of information that the orientation
conveys as well as the source of the orientation data.

[Relative device orientation]
is measured with an accelerometer and a gyroscope, and the reference
coordinate system is arbitrary. Consequently, the orientation data
provides information about changes relative to the initial position of
the device.

 In native platform terms, this is similar to a relative
[OrientationSensor](https://learn.microsoft.com/en-us/uwp/api/windows.devices.sensors.sensorreadingtype#remarks)
on Windows, a [game rotation vector
sensor](https://developer.android.com/reference/android/hardware/Sensor#TYPE_GAME_ROTATION_VECTOR)
on Android, or the
[xArbitraryZVertical](https://developer.apple.com/documentation/coremotion/cmattitudereferenceframe/1615953-xarbitraryzvertical)
option for Core Motion.

[Absolute orientation] is measured with an accelerometer, a
gyroscope and a magnetometer, and the reference coordinate system is the
[Earth's reference coordinate
system](https://w3c.github.io/orientation-sensor/#earths-reference-coordinate-system).

 In native platform terms, this is similar to an
absolute
[OrientationSensor](https://learn.microsoft.com/en-us/uwp/api/windows.devices.sensors.sensorreadingtype#remarks)
on Windows, a [rotation vector
sensor](https://developer.android.com/reference/android/hardware/Sensor#TYPE_ROTATION_VECTOR)
on Android, or the
[xMagneticNorthZVertical](https://developer.apple.com/documentation/coremotion/cmattitudereferenceframe/1616123-xmagneticnorthzvertical)
option for Core Motion.

### 3.2. Device Motion

This specification expresses a device's motion in space by measuring its
acceleration and rotation rate, which are obtained from an accelerometer
and a gyroscope. The data is provided relative to the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system) summarized in the previous section.

Acceleration is the rate of change of velocity of a device with respect
to time. It is expressed in meters per second squared (m/s^2^).

[Linear device acceleration]
represents the device's acceleration rate without the contribution of
the gravity force. When the device is laying flat on a table, its
[linear
acceleration](#linear-device-acceleration) is 0 m/s^2^.

When the acceleration [includes gravity],
its value includes the effect of gravity and represents proper
acceleration
([\[PROPERACCELERATION\]](#biblio-properacceleration "Proper acceleration")).
When the device is in free-fall, the acceleration is 0 m/s^2^. This is
less useful in many applications but is provided as a means of providing
best-effort support by implementations that are unable to provide
[linear
acceleration](#linear-device-acceleration) (due, for example, to the lack of a gyroscope).

 In practice, [acceleration with
gravity](#acceleration-with-gravity) represents the raw readings obtained from an [Motion
Sensors Explainer
§ accelerometer](https://w3c.github.io/motion-sensors/#accelerometer),
or the [\[G-FORCE\]](#biblio-g-force "G-Force")
whereas [linear
acceleration](#linear-device-acceleration) provides the readings of a [Motion Sensors Explainer
§ linear-acceleration-sensor](https://w3c.github.io/motion-sensors/#linear-acceleration-sensor)
and is likely a fusion sensor.
[\[MOTION-SENSORS\]](#biblio-motion-sensors "Motion Sensors Explainer")
and
[\[ACCELEROMETER\]](#biblio-accelerometer "Accelerometer")
both contain a more detailed discussion about the different types of
accelerometers and accelerations that can be measured.

The [rotation rate] measures the rate at which the device rotates about a
specified axis in the [device coordinate
system](https://w3c.github.io/accelerometer/#device-coordinate-system). As with device orientation, rotations must use the
right-hand convention, such that positive rotation around an axis is
clockwise when viewed along the positive direction of the axis. The
[rotation rate](#rotation-rate)
is measured in degrees per second (deg/s).

[\[MOTION-SENSORS\]](#biblio-motion-sensors "Motion Sensors Explainer")
and [\[GYROSCOPE\]](#biblio-gyroscope "Gyroscope")
both contain a more detailed discussion of gyroscopes, rotation rates
and measurements.

## 4. Permissions

This integration is [at
risk](https://www.w3.org/policies/process/#at-risk) due to the low pass rate of the
[`DeviceMotionEvent.requestPermission()`](https://wpt.fyi/results/orientation-event/motion/requestPermission.https.window.html)
and
[`DeviceOrientationEvent.requestPermission()`](https://wpt.fyi/results/orientation-event/orientation/requestPermission.https.window.html)
tests.

This specification is a [powerful
feature](https://w3c.github.io/permissions/#dfn-powerful-feature) and, as such, it defines the following
[permissions](https://w3c.github.io/permissions/#dfn-permission) which are [policy-controlled
features](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) with the given [default
allowlists](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist):

- [`"accelerometer"`], whose [default
 allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is
 [\'self\'](https://w3c.github.io/webappsec-permissions-policy/#default-allowlist-self).

- [`"gyroscope"`], whose [default
 allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is
 [\'self\'](https://w3c.github.io/webappsec-permissions-policy/#default-allowlist-self).

- [`"magnetometer"`], whose [default
 allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is
 [\'self\'](https://w3c.github.io/webappsec-permissions-policy/#default-allowlist-self).

 Which events get
[dispatched](https://dom.spec.whatwg.org/#concept-event-dispatch) depends on which
[permissions](https://w3c.github.io/permissions/#dfn-permission) have been
[granted](https://w3c.github.io/permissions/#dfn-granted):

- When providing [relative
 orientation](#relative-device-orientation) data, the
 [deviceorientation](#def-deviceorientation) event is only
 [dispatched](https://dom.spec.whatwg.org/#concept-event-dispatch) if the
 [\"accelerometer\"](#permissiondef-accelerometer) and
 [\"gyroscope\"](#permissiondef-gyroscope)
 [permissions](https://w3c.github.io/permissions/#dfn-permission) are
 [granted](https://w3c.github.io/permissions/#dfn-granted). For the implementation to fall back to [absolute
 orientation](#absolute-orientation) data, the
 [\"magnetometer\"](#permissiondef-magnetometer)
 [permission](https://w3c.github.io/permissions/#dfn-permission) must also be
 [granted](https://w3c.github.io/permissions/#dfn-granted).

- The
 [deviceorientationabsolute](#def-deviceorientationabsolute) event is only
 [dispatched](https://dom.spec.whatwg.org/#concept-event-dispatch) if the
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope), and
 [\"magnetometer\"](#permissiondef-magnetometer)
 [permissions](https://w3c.github.io/permissions/#dfn-permission) are
 [granted](https://w3c.github.io/permissions/#dfn-granted).

- The [devicemotion](#def-devicemotion) event is only
 [dispatched](https://dom.spec.whatwg.org/#concept-event-dispatch) if the
 [\"accelerometer\"](#permissiondef-accelerometer) and
 [\"gyroscope\"](#permissiondef-gyroscope)
 [permissions](https://w3c.github.io/permissions/#dfn-permission) are
 [granted](https://w3c.github.io/permissions/#dfn-granted).

## 5. Task Source

The [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) for the
[tasks](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) mentioned in this specification is the [device motion
and orientation task source].

## 6. API

### 6.1. deviceorientation Event

```
partial interface Window {
 [SecureContext] attribute EventHandler ondeviceorientation;
};

[Exposed=Window, SecureContext]
interface DeviceOrientationEvent : Event {
 constructor(DOMString type, optional DeviceOrientationEventInit eventInitDict = );
 readonly attribute double? alpha;
 readonly attribute double? beta;
 readonly attribute double? gamma;
 readonly attribute boolean absolute;

 static Promise<PermissionState> requestPermission(optional boolean absolute = false);
};

dictionary DeviceOrientationEventInit : EventInit {
 double? alpha = null;
 double? beta = null;
 double? gamma = null;
 boolean absolute = false;
};
```

The [`ondeviceorientation`]
attribute is an [event handler IDL
attribute](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-idl-attributes) for the `ondeviceorientation` [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers), whose [event handler event
type](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type) is [`deviceorientation`].

The [`alpha`] attribute must return the value it was initialized to. It
represents the rotation around the Z axis in the Z - X\' - Y\'\'
intrinsic Tait-Bryan angles described in [§ 3.1 Device
Orientation](#device-orientation-model).

The [`beta`] attribute must return the value it was initialized to. It
represents the rotation around the X\' axis (produced after the rotation
around the Z axis has been applied) axis in the Z - X\' - Y\'\'
intrinsic Tait-Bryan angles described in [§ 3.1 Device
Orientation](#device-orientation-model).

The [`gamma`] attribute must return the value it was initialized to. It
represents the rotation around the Y\'\' axis (produced after the
rotation around the Z and X\' axes have been applied in this order) in
the Z - X\' - Y\'\' intrinsic Tait-Bryan angles described in [§ 3.1
Device Orientation](#device-orientation-model).

The [`absolute`] attribute must return the value it was initialized to. It
indicates whether [relative
orientation](#relative-device-orientation) or [absolute
orientation](#absolute-orientation) data is being provided.

[`requestPermission(``absolute``)`] method steps are:

1. Let `global` be the [current global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#current-global-object).

2. Let `document` be `global`'s [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

3. If `document` is not [fully
 active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active), return [a promise rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) an
 \"[`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

4. Let `hadTransientActivation` be true if
 `global` has [transient
 activation](https://html.spec.whatwg.org/multipage/interaction.html#transient-activation), or false otherwise.

5. Let `promise` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise) in `global`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm).

6. Let `permissions` be «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) ».

7. If `absolute` is true,
 [append](https://infra.spec.whatwg.org/#set-append)
 [\"magnetometer\"](#permissiondef-magnetometer) » to `permissions`.

8. Run these steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `name` of `permissions`:

 1. If `name`'s [permission
 state](https://w3c.github.io/permissions/#dfn-permission-state) is
 \"[`prompt`](https://w3c.github.io/permissions/#dom-permissionstate-prompt)\" and `hadTransientActivation`
 is false:

 1. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation
 task
 source](#device-motion-and-orientation-task-source) given `global` to
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Return.

 2. Let `permissionState` be
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\".

 3. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `name` of `permissions`:

 There is no algorithm for requesting multiple
 permissions at once. However, user agents are encouraged to
 bundle concurrent requests for different kinds of media into a
 single user-facing permission prompt.

 1. If the result of [requesting permission to
 use](https://w3c.github.io/permissions/#dfn-request-permission-to-use) `name` is not
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\":

 1. Set `permissionState` to
 \"[`denied`](https://w3c.github.io/permissions/#dom-permissionstate-denied)\".

 2. [Break](https://drafts.csswg.org/css-break-4/#break).

 4. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation task
 source](#device-motion-and-orientation-task-source) given `global` to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with
 `permissionState`.

9. Return `promise`.

To [fire an orientation event] given a
[`DOMString`](https://webidl.spec.whatwg.org/#idl-DOMString) `event`,
[`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) `window` and
[`boolean`](https://webidl.spec.whatwg.org/#idl-boolean) `absolute`:

1. Let `orientation` be null.

2. Let `topLevelTraversable` be `window`'s
 [navigable](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-navigable)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-top).

3. Let `virtualSensorType` be
 \"[`relative-orientation`](#relative-orientation-virtual-sensor-type)\" if `absolute` is false, and
 \"[`absolute-orientation`](#absolute-orientation-virtual-sensor-type)\" otherwise.

4. If `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)
 [contains](https://infra.spec.whatwg.org/#map-exists) `virtualSensorType`:

 1. Let `virtualSensor` be
 `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)\[`virtualSensorType`\].

 2. If `virtualSensor`'s [can provide readings
 flag](https://w3c.github.io/sensors/#virtual-sensor-can-provide-readings-flag) is true:

 1. Set `orientation` to the latest readings provided
 to `virtualSensor` with the \"`alpha`\",
 \"`beta`\", and \"`gamma`\" keys.

5. Otherwise:

 1. If `absolute` is false:

 1. Set `orientation` to the device's [relative
 orientation](#relative-device-orientation) in the tridimensional plane.

 2. Otherwise:

 1. Set `orientation` to the device's [absolute
 orientation](#absolute-orientation) in the tridimensional plane.

6. Let `permissions` be null.

7. If `absolute` is false:

 1. Set `permissions` to «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) ».

8. Otherwise:

 1. Set `permissions` to «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope),
 [\"magnetometer\"](#permissiondef-magnetometer) ».

9. Let `environment` be `window`'s [relevant
 settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object).

10. Run these steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `permission` in
 `permissions`:

 1. Let `state` be the result of [getting the current
 permission
 state](https://w3c.github.io/permissions/#dfn-getting-the-current-permission-state) with `permission` and
 `environment`.

 2. If `state` is not
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\", return.

 2. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation task
 source](#device-motion-and-orientation-task-source) given `window` to run the following
 steps:

 1. Let `document` be `window`'s
 [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

 2. If `document` is not [fully
 active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active), return.

 3. If `document`'s [visibility
 state](https://html.spec.whatwg.org/multipage/interaction.html#visibility-state) is not \"`visible`\", return.

 4. Let `z` be `orientation`'s
 representation as intrinsic Tait-Bryan angles Z - X\' -
 Y\'\' along the Z axis, or null if the implementation cannot
 provide an angle value.

 5. If `z` is not null, limit `z`'s
 precision to 0.1 degrees.

 6. Let `x` be `orientation`'s
 representation as intrinsic Tait-Bryan angles Z - X\' -
 Y\'\' along the X\' axis, or null if the implementation
 cannot provide an angle value.

 7. If `x` is not null, limit `x`'s
 precision to 0.1 degrees.

 8. Let `y` be `orientation`'s
 representation as intrinsic Tait-Bryan angles Z - X\' -
 Y\'\' along the Y\'\' axis, or null if the implementation
 cannot provide an angle value.

 9. If `y` is not null, limit `y`'s
 precision to 0.1 degrees.

 10. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named `event` at
 `window`, using
 [`DeviceOrientationEvent`](#deviceorientationevent), with the
 [`alpha`](#dom-deviceorientationevent-alpha) attribute initialized to `z`,
 the
 [`beta`](#dom-deviceorientationevent-beta) attribute initialized to `x`,
 the
 [`gamma`](#dom-deviceorientationevent-gamma) attribute initialized to `y`,
 and the
 [`absolute`](#dom-deviceorientationevent-absolute) attribute initialized to
 `absolute`.

A [significant change in orientation] indicates a difference in
orientation values compared to the previous ones that warrants the
firing of a
[deviceorientation](#def-deviceorientation) or
[deviceorientationabsolute](#def-deviceorientationabsolute) event. The process of determining whether a
[significant change in
orientation](#significant-change-in-orientation) has occurred is
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined), though a maximum threshold for change of 1 degree is
recommended. Implementations may also consider that it has occurred if
they have reason to believe that the page does not have sufficiently
fresh data.

 Implementations must take [§ 9 Automation](#automation)
into account to determine whether a [significant change in
orientation](#significant-change-in-orientation) has occurred, so that a virtual sensor reading update
causes it to be assessed.

Whenever a [significant change in
orientation](#significant-change-in-orientation) occurs, the user agent must execute the following steps
on a
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
window](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-window) `window`:

1. Let `document` be `window`'s [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

2. Let `absolute` be false.

3. Let `features` be «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) ».

4. If the implementation cannot provide [relative
 orientation](#relative-device-orientation) or the resulting [absolute
 orientation](#absolute-orientation) data is more accurate:

 1. Set `absolute` to true.

 2. [Append](https://infra.spec.whatwg.org/#list-append)
 [\"magnetometer\"](#permissiondef-magnetometer) to `features`.

5. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `feature` of `features`:

 1. If `document` is not [allowed to
 use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use) `feature`, return.

6. [Fire an orientation
 event](#fire-an-orientation-event) with
 [deviceorientation](#def-deviceorientation), `window`, and
 `absolute`.

If an implementation can never provide orientation information, the
event should be fired with the
[`alpha`](#dom-deviceorientationevent-alpha),
[`beta`](#dom-deviceorientationevent-beta) and
[`gamma`](#dom-deviceorientationevent-gamma) attributes set to null, and the
[`absolute`](#dom-deviceorientationevent-absolute) attribute set to false.

### 6.2. deviceorientationabsolute Event

The
[`deviceorientationabsolute`](#def-deviceorientationabsolute) event and its
[`ondeviceorientationabsolute`](#dom-window-ondeviceorientationabsolute) event handler IDL attribute are [at
risk](https://www.w3.org/policies/process/#at-risk) due to [limited implementation
experience](https://wpt.fyi/results/orientation-event/idlharness.https.window.html).

```
partial interface Window {
 [SecureContext] attribute EventHandler ondeviceorientationabsolute;
};
```

The
[`ondeviceorientationabsolute`] attribute is an [event handler IDL
attribute](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-idl-attributes) for the `ondeviceorientationabsolute` [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers), whose [event handler event
type](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type) is
[`deviceorientationabsolute`].

A
[deviceorientationabsolute](#def-deviceorientationabsolute) event is completely analogous to the
[deviceorientation](#def-deviceorientation) event, except that it must always provide
[absolute
orientation](#absolute-orientation) data.

Whenever a [significant change in
orientation](#significant-change-in-orientation) occurs, the user agent must execute the following steps
on a
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
window](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-window) `window`:

1. [Fire an orientation
 event](#fire-an-orientation-event) with
 [deviceorientationabsolute](#def-deviceorientationabsolute), `window`, and true.

If an implementation can never provide absolute orientation information,
the event should be fired with the
[`alpha`](#dom-deviceorientationevent-alpha),
[`beta`](#dom-deviceorientationevent-beta) and
[`gamma`](#dom-deviceorientationevent-gamma) attributes set to null, and the
[`absolute`](#dom-deviceorientationevent-absolute) attribute set to true.

### 6.3. devicemotion Event

#### 6.3.1. The DeviceMotionEventAcceleration interface

```
[Exposed=Window, SecureContext]
interface DeviceMotionEventAcceleration {
 readonly attribute double? x;
 readonly attribute double? y;
 readonly attribute double? z;
};
```

The
[`DeviceMotionEventAcceleration`](#devicemotioneventacceleration) interface represents the device's acceleration as
described in [§ 3.2 Device Motion](#device-motion-model). It has the
following associated data:

[x axis acceleration]

: The device's acceleration rate along the X axis, or null. It is
 initially null.

[y axis acceleration]

: The device's acceleration rate along the Y axis, or null. It is
 initially null.

[z axis acceleration]

: The device's acceleration rate along the Z axis, or null. It is
 initially null.

The [`x`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [x axis
acceleration](#devicemotioneventacceleration-x-axis-acceleration).

The [`y`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [y axis
acceleration](#devicemotioneventacceleration-y-axis-acceleration).

The [`z`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [z axis
acceleration](#devicemotioneventacceleration-z-axis-acceleration).

#### 6.3.2. The DeviceMotionEventRotationRate interface

```
[Exposed=Window, SecureContext]
interface DeviceMotionEventRotationRate {
 readonly attribute double? alpha;
 readonly attribute double? beta;
 readonly attribute double? gamma;
};
```

The
[`DeviceMotionEventRotationRate`](#devicemotioneventrotationrate) interface represents the device's [rotation
rate](#rotation-rate) as
described in [§ 3.2 Device Motion](#device-motion-model). It has the
following associated data:

[x axis rotation rate]

: The device's rotation rate about the X axis, or null. It is
 initially null.

[y axis rotation rate]

: The device's rotation rate about the Y axis, or null. It is
 initially null.

[z axis rotation rate]

: The device's rotation rate about the Z axis, or null. It is
 initially null.

The [`alpha`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [x axis rotation
rate](#devicemotioneventrotationrate-x-axis-rotation-rate).

The [`beta`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [y axis rotation
rate](#devicemotioneventrotationrate-y-axis-rotation-rate).

The [`gamma`] getter steps are to return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [z axis rotation
rate](#devicemotioneventrotationrate-z-axis-rotation-rate).

#### 6.3.3. The DeviceMotionEvent interface

```
partial interface Window {
 [SecureContext] attribute EventHandler ondevicemotion;
};

[Exposed=Window, SecureContext]
interface DeviceMotionEvent : Event {
 constructor(DOMString type, optional DeviceMotionEventInit eventInitDict = );
 readonly attribute DeviceMotionEventAcceleration? acceleration;
 readonly attribute DeviceMotionEventAcceleration? accelerationIncludingGravity;
 readonly attribute DeviceMotionEventRotationRate? rotationRate;
 readonly attribute double interval;

 static Promise<PermissionState> requestPermission();
};

dictionary DeviceMotionEventAccelerationInit {
 double? x = null;
 double? y = null;
 double? z = null;
};

dictionary DeviceMotionEventRotationRateInit {
 double? alpha = null;
 double? beta = null;
 double? gamma = null;
};

dictionary DeviceMotionEventInit : EventInit {
 DeviceMotionEventAccelerationInit acceleration;
 DeviceMotionEventAccelerationInit accelerationIncludingGravity;
 DeviceMotionEventRotationRateInit rotationRate;
 double interval = 0;
};
```

The [`ondevicemotion`] attribute is
an [event handler IDL
attribute](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-idl-attributes) for the `ondevicemotion` [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers), whose [event handler event
type](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type) is [`devicemotion`].

The [`acceleration`] attribute must return the value it was initialized to. When
the object is created, this attribute must be initialized to null. It
represents the device's [linear
acceleration](#linear-device-acceleration).

The
[`accelerationIncludingGravity`] attribute must return the value it was
initialized to. When the object is created, this attribute must be
initialized to null. It represents the device's [acceleration with
gravity](#acceleration-with-gravity).

The [`rotationRate`] attribute must return the value it was initialized to. When
the object is created, this attribute must be initialized to null. It
represents the device's [rotation
rate](#rotation-rate).

The [`interval`]
attribute must return the value it was initialized to. It represents the
interval at which data is obtained from the underlying hardware and must
be expressed in milliseconds (ms). It is constant to simplify filtering
of the data by the Web application.

The [`requestPermission()`] method steps are:

1. Let `global` be the [current global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#current-global-object).

2. Let `document` be `global`'s [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

3. If `document` is not [fully
 active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active), return [a promise rejected
 with](https://webidl.spec.whatwg.org/#a-promise-rejected-with) an
 \"[`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

4. Let `hadTransientActivation` be true if
 `global` has [transient
 activation](https://html.spec.whatwg.org/multipage/interaction.html#transient-activation), or false otherwise.

5. Let `result` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise) in `global`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm).

6. Run these steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. Let `permissions` be «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) ».

 2. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `name` of `permissions`:

 1. If `name`'s [permission
 state](https://w3c.github.io/permissions/#dfn-permission-state) is
 \"[`prompt`](https://w3c.github.io/permissions/#dom-permissionstate-prompt)\" and `hadTransientActivation`
 is false:

 1. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation
 task
 source](#device-motion-and-orientation-task-source) given `global` to
 [reject](https://webidl.spec.whatwg.org/#reject) `result` with a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Return.

 3. Let `permissionState` be
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\".

 4. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `name` of `permissions`:

 There is no algorithm for requesting multiple
 permissions at once. However, user agents are encouraged to
 bundle concurrent requests for different kinds of media into a
 single user-facing permission prompt.

 1. If the result of [requesting permission to
 use](https://w3c.github.io/permissions/#dfn-request-permission-to-use) `name` is not
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\":

 1. Set `permissionState` to
 \"[`denied`](https://w3c.github.io/permissions/#dom-permissionstate-denied)\".

 2. [Break](https://drafts.csswg.org/css-break-4/#break).

 5. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation task
 source](#device-motion-and-orientation-task-source) given `global` to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `result` with
 `permissionState`.

7. Return `result`.

At an
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) interval `interval`, the user agent must
execute the following steps on a
[navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
window](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-window) `window`:

1. Let `document` be `window`'s [associated
 Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window).

2. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `policy` of «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) »:

 1. If `document` is not [allowed to
 use](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#allowed-to-use) the [policy-controlled
 feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) named `policy`, return.

3. Let `topLevelTraversable` be `window`'s
 [navigable](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-navigable)'s [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-top).

4. Let `platformLinearAcceleration` be null.

5. If `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)
 [contains](https://infra.spec.whatwg.org/#map-exists) \"`linear-acceleration`\":

 1. Let `virtualSensor` be
 `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)\[\"`linear-acceleration`\"\].

 2. If `virtualSensor`'s [can provide readings
 flag](https://w3c.github.io/sensors/#virtual-sensor-can-provide-readings-flag) is true, then set
 `platformLinearAcceleration` to the latest readings
 provided to `virtualSensor`.

6. Otherwise, if the implementation is able to provide [linear
 acceleration](#linear-device-acceleration):

 1. Set `platformLinearAcceleration` to the device's
 [linear
 acceleration](#linear-device-acceleration) along the X, Y and Z axes.

7. Let `acceleration` be null.

8. If `platformLinearAcceleration` is not null:

 1. Set `acceleration` to a
 [new](https://webidl.spec.whatwg.org/#new)
 [`DeviceMotionEventAcceleration`](#devicemotioneventacceleration) created in `window`'s
 [realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-global-object-realm).

 2. Set `acceleration`'s [x axis
 acceleration](#devicemotioneventacceleration-x-axis-acceleration) to `platformLinearAcceleration`'s
 value along the X axis, or null if it cannot be provided.

 3. If `acceleration`'s [x axis
 acceleration](#devicemotioneventacceleration-x-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

 4. Set `acceleration`'s [y axis
 acceleration](#devicemotioneventacceleration-y-axis-acceleration) to `platformLinearAcceleration`'s
 value along the Y axis, or null if it cannot be provided.

 5. If `acceleration`'s [y axis
 acceleration](#devicemotioneventacceleration-y-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

 6. Set `acceleration`'s [z axis
 acceleration](#devicemotioneventacceleration-z-axis-acceleration) to `platformLinearAcceleration`'s
 value along the Z axis, or null if it cannot be provided.

 7. If `acceleration`'s [z axis
 acceleration](#devicemotioneventacceleration-z-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

9. Let `platformAccelerationIncludingGravity` be null.

10. If `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)
 [contains](https://infra.spec.whatwg.org/#map-exists) \"`accelerometer`\":

 1. Let `virtualSensor` be
 `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)\[\"`accelerometer`\"\].

 2. If `virtualSensor`'s [can provide readings
 flag](https://w3c.github.io/sensors/#virtual-sensor-can-provide-readings-flag) is true, then set
 `platformAccelerationIncludingGravity` to the latest
 readings provided to `virtualSensor`.

11. Otherwise, if the implementation is able to provide [acceleration
 with
 gravity](#acceleration-with-gravity):

 1. Set `platformAccelerationIncludingGravity` to the
 device's [acceleration with
 gravity](#acceleration-with-gravity) along the X, Y and Z axes.

12. Let `accelerationIncludingGravity` be null.

13. If `platformAccelerationIncludingGravity` is not null:

 1. Set `accelerationIncludingGravity` to a
 [new](https://webidl.spec.whatwg.org/#new)
 [`DeviceMotionEventAcceleration`](#devicemotioneventacceleration) created in `window`'s
 [realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-global-object-realm).

 2. Set `accelerationIncludingGravity`'s [x axis
 acceleration](#devicemotioneventacceleration-x-axis-acceleration) to
 `platformAccelerationIncludingGravity`'s value along
 the X axis, or null if it cannot be provided.

 3. If `accelerationIncludingGravity`'s [x axis
 acceleration](#devicemotioneventacceleration-x-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

 4. Set `accelerationIncludingGravity`'s [y axis
 acceleration](#devicemotioneventacceleration-y-axis-acceleration) to
 `platformAccelerationIncludingGravity`'s value along
 the Y axis, or null if it cannot be provided.

 5. If `accelerationIncludingGravity`'s [y axis
 acceleration](#devicemotioneventacceleration-y-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

 6. Set `accelerationIncludingGravity`'s [z axis
 acceleration](#devicemotioneventacceleration-z-axis-acceleration) to
 `platformAccelerationIncludingGravity`'s value along
 the Z axis, or null if it cannot be provided.

 7. If `accelerationIncludingGravity`'s [z axis
 acceleration](#devicemotioneventacceleration-z-axis-acceleration) is not null, limit its precision to no more
 than 0.1 m/s^2^.

14. Let `platformRotationRate` be null.

15. If `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)
 [contains](https://infra.spec.whatwg.org/#map-exists) \"`gyroscope`\":

 1. Let `virtualSensor` be
 `topLevelTraversable`'s [virtual sensor
 mapping](https://w3c.github.io/sensors/#virtual-sensor-mapping)\[\"`gyroscope`\"\].

 2. If `virtualSensor`'s [can provide readings
 flag](https://w3c.github.io/sensors/#virtual-sensor-can-provide-readings-flag) is true, then set
 `platformRotationRate` to the latest readings
 provided to `virtualSensor`.

16. Otherwise, if the implementation is able to provide [rotation
 rate](#rotation-rate):

 1. Set `platformRotationRate` to the device's [rotation
 rate](#rotation-rate)
 about the X, Y and Z axes.

17. Let `rotationRate` be null.

18. If `platformRotationRate` is not null:

 1. Set `rotationRate` to a
 [new](https://webidl.spec.whatwg.org/#new)
 [`DeviceMotionEventRotationRate`](#devicemotioneventrotationrate) created in `window`'s
 [realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-global-object-realm).

 2. Set `rotationRate`'s [x axis rotation
 rate](#devicemotioneventrotationrate-x-axis-rotation-rate) to `platformRotationRate`'s value
 about the X axis, or null if it cannot be provided.

 3. If `rotationRate`'s [x axis rotation
 rate](#devicemotioneventrotationrate-x-axis-rotation-rate) is not null, limit its precision to no more
 than 0.1 deg/s.

 4. Set `rotationRate`'s [y axis rotation
 rate](#devicemotioneventrotationrate-y-axis-rotation-rate) to `platformRotationRate`'s value
 about the Y axis, or null if it cannot be provided.

 5. If `rotationRate`'s [y axis rotation
 rate](#devicemotioneventrotationrate-y-axis-rotation-rate) is not null, limit its precision to no more
 than 0.1 deg/s.

 6. Set `rotationRate`'s [z axis rotation
 rate](#devicemotioneventrotationrate-z-axis-rotation-rate) to `platformRotationRate`'s value
 about the Z axis, or null if it cannot be provided.

 7. If `rotationRate`'s [z axis rotation
 rate](#devicemotioneventrotationrate-z-axis-rotation-rate) is not null, limit its precision to no more
 than 0.1 deg/s.

19. Let `environment` be `window`'s [relevant
 settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object).

20. Run these steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):

 1. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `permission` in «
 [\"accelerometer\"](#permissiondef-accelerometer),
 [\"gyroscope\"](#permissiondef-gyroscope) »:

 1. Let `state` be the result of [getting the current
 permission
 state](https://w3c.github.io/permissions/#dfn-getting-the-current-permission-state) with `permission` and
 `environment`.

 2. If `state` is not
 \"[`granted`](https://w3c.github.io/permissions/#dom-permissionstate-granted)\", return.

 2. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the [device motion and orientation task
 source](#device-motion-and-orientation-task-source) given `window` to run the following
 steps:

 1. If `document` is not [fully
 active](https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active), return.

 2. If `document`'s [visibility
 state](https://html.spec.whatwg.org/multipage/interaction.html#visibility-state) is not \"`visible`\", return.

 3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 \"[devicemotion](#def-devicemotion)\" at `window`, using
 [`DeviceMotionEvent`](#devicemotionevent), with the
 [`acceleration`](#dom-devicemotionevent-acceleration) attribute initialized to
 `acceleration`, the
 [`accelerationIncludingGravity`](#dom-devicemotionevent-accelerationincludinggravity) attribute initialized to
 `accelerationIncludingGravity`, the
 [`rotationRate`](#dom-devicemotionevent-rotationrate) attribute initialized to
 `rotationRate`, and the
 [`interval`](#dom-devicemotionevent-interval) attribute initialized to
 `interval`.

If an implementation can never provide motion information, the event
should be fired with the
[`acceleration`](#dom-devicemotionevent-acceleration),
[`accelerationIncludingGravity`](#dom-devicemotionevent-accelerationincludinggravity) and
[`rotationRate`](#dom-devicemotionevent-rotationrate) attributes set to null.

## 7. Security and privacy considerations

The API defined in this specification can be used to obtain information
from hardware sensors, such as accelerometer, gyroscope and
magnetometer. Provided data may be considered as sensitive and could
become a subject of attack from malicious web pages. The calibration of
accelerometers, gyroscopes and magnetometers may reveal persistent
details about the particular sensor hardware
[\[SENSORID\]](#biblio-sensorid "SensorID: Sensor Calibration Fingerprinting for Smartphones").
The main attack vectors can be categorized into following categories:

- Monitoring of a user input
 [\[TOUCH\]](#biblio-touch "TouchSignatures: Identification of User Touch Actions and PINs Based on Mobile Sensor Data via JavaScript")

- Location tracking
 [\[INDOORPOS\]](#biblio-indoorpos "Indoor positioning using sensor-fusion in android devices")

- User identification
 [\[FINGERPRINT\]](#biblio-fingerprint "Mobile Device Identification via Sensor Fingerprinting")

In light of that, implementations may consider visual indicators to
signify the use of sensors by the web page. Additionally, this
specification requires users to give [express
permission](https://w3c.github.io/permissions/#dfn-express-permission) for the user agent to provide device motion and/or
orientation data via the `requestPermission()` API calls.

Furthermore, to minimize privacy risks, the chance of fingerprinting and
other attacks the implementations must:

- fire events only when a
 [navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)'s [visibility
 state](https://html.spec.whatwg.org/multipage/interaction.html#visibility-state) is \"`visible`\",

- implement [§ 4 Permissions](#permissions-integration) so that events
 are fired on [child
 navigables](https://html.spec.whatwg.org/multipage/document-sequences.html#child-navigable) (including but not restricted to cross-origin ones)
 only if allowed by the [top-level
 traversable](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-traversable),

- fire events on a
 [navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#navigable)'s [active
 windows](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-window) only when its [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object) is a [secure
 context](https://html.spec.whatwg.org/multipage/webappapis.html#secure-context),

- limit precision of attribute values as described in the previous
 sections.

Additionally, implementing these items may also have a beneficial impact
on the battery life of mobile devices.

[Further implementation
experience](https://github.com/w3c/deviceorientation/issues/87) is being
gathered to inform the limit for the maximum sampling frequency cap.

## 8. Accessibility considerations

DeviceOrientation events provide opportunities for novel forms of input,
which can open up novel interactions for users. In order to ensure that
as many people as possible will be able to interact with the experiences
you build, please consider the following:

- It is important for alternative means of providing input to be
 available, so that people who cannot make the required gestures have
 another way to interact. Examples may include people with
 dexterity-related disabilities, or people who use eye gaze, or
 head-tracking input.

 - For games, consider supporting either game controller, keyboard or
 mouse input as alternative interaction methods.

 - For web apps, consider providing UI, such as a button, menu command,
 and/or keyboard shortcut, to perform the function.

- It is essential that users can undo any accidental input - this may be
 particularly relevant for people with tremors.

There are two user needs that can arise, which would likely be managed
by the user agent, or underlying operating system. However, it can be
helpful to bear these considerations in mind, as they represent ways
that your content or app may be used.

- It is important that the user is able to disable the use of gesture or
 motion-based input. The web app should provide an appropriate
 accessible means for the user to supply this input, such as a button.

 - For example: whilst the shake-to-undo feature can provide a natural
 and thoughtful interaction for some, for people with tremors, it may
 present a barrier. This could be managed by declining permission, or
 more likely by changing a browser or OS setting, coupled with the
 web app providing alternative input means.

- It is also important that the device's orientation can be locked - a
 primary use case being someone who is interacting with a touch device,
 such as a phone, non-visually. They may have built up \'muscle
 memory\' as to where elements are on the screen in a given
 orientation, and having the layout shift would break their ability to
 navigate. Again, this would most likely be done at the operating
 system level.

## 9. Automation

This feature is [at
risk](https://www.w3.org/policies/process/#at-risk) due to limited implementation experience.

This specification can pose a challenge to test authors, as the events
defined here depend on the presence of physical hardware whose readings
cannot be easily controlled.

To address this challenge, this document builds upon the
[\[WEBDRIVER2\]](#biblio-webdriver2 "WebDriver")
[extension
commands](https://w3c.github.io/webdriver/#dfn-extension-commands) and infrastructure laid out by [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation). This was chosen
over the option of developing completely new and independent
infrastructure with separate [extension
commands](https://w3c.github.io/webdriver/#dfn-extension-commands) because there is significant overlap between the two
specifications: not only does testing the
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
specification present similar challenges, but many derived APIs (e.g.
[\[GYROSCOPE\]](#biblio-gyroscope "Gyroscope"))
obtain and provide similar information.

This specification only requires implementations to support the [Generic
Sensor API § 9 Automation](https://w3c.github.io/sensors/#automation)
section of the
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
specification, not its interfaces and events.

### 9.1. Device Orientation Automation

Automation support for the
[`deviceorientation`](#def-deviceorientation) event is built upon virtual sensors that
represent accelerometers, gyroscopes and, optionally, magnetometers.

Orientation data retrieved from the platform by the user agent comes
from accelerometers, gyroscopes and, optionally, magnetometers. Contrary
to motion data, however, these lower-level readings must be transformed
into Euler angles in the formation described in [§ 3.1 Device
Orientation](#device-orientation-model). Furthermore, the platform might
provide extra APIs to the user agent that already perform some of those
conversions from raw acceleration and rotation data.

Therefore, instead of requiring implementations (and automation users)
to provide orientation readings via lower-level virtual sensors which
use different units of measurement, this specification defines extra
[virtual sensor
types](https://w3c.github.io/sensors/#virtual-sensor-type) for relative and orientation data in the format used by
this specification.

#### 9.1.1. Parse orientation reading data algorithm

To perform the [parse orientation data
reading] algorithm, given a JSON
[`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects) `parameters`:

1. Let `alpha` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"alpha\".

2. If `alpha` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is NaN, +∞, or −∞, return
 `undefined`.

3. If `alpha` is not in the range \[0, 360), then return
 `undefined`.

4. Let `beta` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"beta\".

5. If `beta` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is NaN, +∞, or −∞, return
 `undefined`.

6. If `beta` is not in the range \[-180, 180), then return
 `undefined`.

7. Let `gamma` be the result of invoking [get a
 property](https://w3c.github.io/webdriver/#dfn-getting-properties) from `parameters` with \"gamma\".

8. If `gamma` is not a
 [`Number`](https://tc39.es/ecma262/multipage/numbers-and-dates.html#sec-number-objects), or its value is NaN, +∞, or −∞, return
 `undefined`.

9. If `gamma` is not in the range \[-90, 90), then return
 `undefined`.

10. Return a new [ordered
 map](https://infra.spec.whatwg.org/#ordered-map) «\[ \"alpha\" → `alpha`, \"beta\" →
 `beta`, \"gamma\" → `gamma` \]».

 The return value is a [ordered
map](https://infra.spec.whatwg.org/#ordered-map) to prevent a dependency on the [sensor
reading](https://w3c.github.io/sensors/#sensor-reading) concept from the
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
specification. They should be interchangeable for the purposes of the
algorithm above.

#### 9.1.2. The \"absolute-orientation\" virtual sensor type

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[Key](https://infra.spec.whatwg.org/#map-key)

: \"[`absolute-orientation`]\"

[Value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse orientation data
 reading](#parse-orientation-data-reading).

#### 9.1.3. The \"relative-orientation\" virtual sensor type

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[Key](https://infra.spec.whatwg.org/#map-key)

: \"[`relative-orientation`]\"

[Value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse orientation data
 reading](#parse-orientation-data-reading).

### 9.2. Device Motion Automation

The motion data retrieved from the platform by the user agent comes from
accelerometers and gyroscopes. This specification defines certain
[per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata) entries that are shared with the
[\[ACCELEROMETER\]](#biblio-accelerometer "Accelerometer")
and [\[GYROSCOPE\]](#biblio-gyroscope "Gyroscope")
specifications.

Accelerometer virtual sensors are used to provide [acceleration with
gravity](#acceleration-with-gravity) data to the platform. Linear Acceleration virtual
sensors are used to provide [linear
acceleration](#linear-device-acceleration) data to the platform. Gyroscope virtual sensors are
used to provide [rotation rate](#rotation-rate) data to the platform.

#### 9.2.1. The \"accelerometer\" virtual sensor type

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[Key](https://infra.spec.whatwg.org/#map-key)

: \"[`accelerometer`]\"

[Value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse xyz
 reading](https://w3c.github.io/sensors/#parse-xyz-reading).

#### 9.2.2. The \"linear-acceleration\" virtual sensor type

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[Key](https://infra.spec.whatwg.org/#map-key)

: \"[`linear-acceleration`]\"

[Value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse xyz
 reading](https://w3c.github.io/sensors/#parse-xyz-reading).

#### 9.2.3. The \"gyroscope\" virtual sensor type

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[Key](https://infra.spec.whatwg.org/#map-key)

: \"[`gyroscope`]\"

[Value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [parse xyz
 reading](https://w3c.github.io/sensors/#parse-xyz-reading).

## [A Examples]
*This section is non-normative.*

### [A.1 Calculating compass heading]
*This section is non-normative.*

The following worked example is intended as an aid to users of the
DeviceOrientation event.

[Introduction](#introduction) section provided an example of using the
DeviceOrientation event to obtain a compass heading when the device is
held with the screen horizontal. This example shows how to determine the
compass heading that the user is facing when holding the device with the
screen approximately vertical in front of them. An application of this
is an augmented-reality system.

More precisely, we wish to determine the compass heading of the
horizontal component of a vector which is orthogonal to the device's
screen and pointing out of the back of the screen.

If v represents this vector in the rotated device body frame xyz, then v
is as follows.

![v = \[0; 0; -1\]](equation1.png){height="64" width="81"}

The transformation of v due to the rotation about the z axis can be
represented by the following rotation matrix.

![Z = \[cos(alpha) -sin(alpha) 0; sin(alpha) cos(alpha) 0; 0 0
1\]](equation2.png){height="71" width="203"}

The transformation of v due to the rotation about the x axis can be
represented by the following rotation matrix.

![X = \[1 0 0; 0 cos(beta) -sin(beta); 0 sin(beta)
cos(beta)\]](equation3.png){height="72" width="203"}

The transformation of v due to the rotation about the y axis can be
represented by the following rotation matrix.

![Y = \[cos(gamma) 0 sin(gamma); 0 1 0; -sin(gamma) 0
cos(gamma)\]](equation4.png){height="72" width="203"}

If R represents the full rotation matrix of the device in the earth
frame XYZ, then since the initial body frame is aligned with the earth,
R is as follows.

![R = ZXY = \[\[cos(alpha) cos(gamma)-sin(alpha) sin(beta) sin(gamma),
-cos(beta) sin(alpha), cos(gamma) sin(alpha) sin(beta)+cos(alpha)
sin(gamma)\], \[cos(gamma) sin(alpha)+cos(alpha) sin(beta) sin(gamma),
cos(alpha) cos(beta), sin(alpha) sin(gamma)-cos(alpha) cos(gamma)
sin(beta)\], \[-cos(beta) sin(gamma), sin(beta), cos(beta)
cos(gamma)\]\]](equation13a.png){height="76" width="763"}

If v\' represents the vector v in the earth frame XYZ, then since the
initial body frame is aligned with the earth, v\' is as follows.

![v\' = Rv](equation5a.png){height="26" width="62"}

![v\' = \[-cos(alpha)sin(gamma)-sin(alpha)sin(beta)cos(gamma);
-sin(alpha)sin(gamma)+cos(alpha)sin(beta)cos(gamma);
-cos(beta)cos(gamma)\]](equation5e.png){height="76" width="332"}

The compass heading θ is given by

![theta = atan((v\'\_x)/(v\'\_y)) =
atan((-cos(alpha)sin(gamma)-sin(alpha)sin(beta)cos(gamma))/(-sin(alpha)sin(gamma)+cos(alpha)sin(beta)cos(gamma)))](equation6.png){height="62"
width="491"}

provided that β and γ are not both zero.

The compass heading calculation above can be represented in JavaScript
as follows to return the correct compass heading when the provided
parameters are defined, not null and represent
[`absolute`](#dom-deviceorientationevent-absolute) values.

```
var degtorad = Math.PI / 180; // Degree-to-Radian conversion

function compassHeading( alpha, beta, gamma ) {

 var _x = beta ? beta * degtorad : 0; // beta value
 var _y = gamma ? gamma * degtorad : 0; // gamma value
 var _z = alpha ? alpha * degtorad : 0; // alpha value

 var cX = Math.cos( _x );
 var cY = Math.cos( _y );
 var cZ = Math.cos( _z );
 var sX = Math.sin( _x );
 var sY = Math.sin( _y );
 var sZ = Math.sin( _z );

 // Calculate Vx and Vy components
 var Vx = - cZ * sY - sZ * sX * cY;
 var Vy = - sZ * sY + cZ * sX * cY;

 // Calculate compass heading
 var compassHeading = Math.atan( Vx / Vy );

 // Convert compass heading to use whole unit circle
 if( Vy < 0 ) {
 compassHeading += Math.PI;
 } else if( Vx < 0 ) {
 compassHeading += 2 * Math.PI;
 }

 return compassHeading * ( 180 / Math.PI ); // Compass Heading (in degrees)

}
```

As a consistency check, if we set γ = 0, then

![theta = atan(-sin(alpha)sin(beta)/cos(alpha)sin(beta)) =
-alpha](equation7.png){height="59" width="263"}

as expected.

Alternatively, if we set β = 90, then

![theta =
atan((-cos(alpha)sin(gamma)-sin(alpha)cos(gamma))/(-sin(alpha)sin(gamma)+cos(alpha)cos(gamma)))](equation8a.png){height="61"
width="327"}

![theta = atan(-sin(alpha+gamma)/cos(alpha+gamma)) =
-(alpha+gamma)](equation8b.png){height="61" width="288"}

as expected.

### [A.2 Alternate device orientation representations]
*This section is non-normative.*

Describing orientation using Tait-Bryan angles can have some
disadvantages such as introducing gimbal lock
[\[GIMBALLOCK\]](#biblio-gimballock "Gimbal Lock").
Depending on the intended application it can be useful to convert the
Device Orientation values to other rotation representations.

The first alternate orientation representation uses rotation matrices.
By combining the component rotation matrices provided in the [worked
example](#worked-example) above we can represent the orientation of the
device body frame as a combined rotation matrix.

If R represents the rotation matrix of the device in the earth frame
XYZ, then since the initial body frame is aligned with the earth, R is
as follows.

![R = ZXY = \[\[cos(alpha) cos(gamma)-sin(alpha) sin(beta) sin(gamma),
-cos(beta) sin(alpha), cos(gamma) sin(alpha) sin(beta)+cos(alpha)
sin(gamma)\], \[cos(gamma) sin(alpha)+cos(alpha) sin(beta) sin(gamma),
cos(alpha) cos(beta), sin(alpha) sin(gamma)-cos(alpha) cos(gamma)
sin(beta)\], \[-cos(beta) sin(gamma), sin(beta), cos(beta)
cos(gamma)\]\]](equation13a.png){height="76" width="763"}

The above combined rotation matrix can
be represented in JavaScript as follows provided passed parameters are
defined, not null and represent
[`absolute`](#dom-deviceorientationevent-absolute) values.

```
var degtorad = Math.PI / 180; // Degree-to-Radian conversion

function getRotationMatrix( alpha, beta, gamma ) {

 var _x = beta ? beta * degtorad : 0; // beta value
 var _y = gamma ? gamma * degtorad : 0; // gamma value
 var _z = alpha ? alpha * degtorad : 0; // alpha value

 var cX = Math.cos( _x );
 var cY = Math.cos( _y );
 var cZ = Math.cos( _z );
 var sX = Math.sin( _x );
 var sY = Math.sin( _y );
 var sZ = Math.sin( _z );

 //
 // ZXY rotation matrix construction.
 //

 var m11 = cZ * cY - sZ * sX * sY;
 var m12 = - cX * sZ;
 var m13 = cY * sZ * sX + cZ * sY;

 var m21 = cY * sZ + cZ * sX * sY;
 var m22 = cZ * cX;
 var m23 = sZ * sY - cZ * cY * sX;

 var m31 = - cX * sY;
 var m32 = sX;
 var m33 = cX * cY;

 return [
 m11, m12, m13,
 m21, m22, m23,
 m31, m32, m33
 ];

};
```

Another alternate representation of device orientation data is as
Quaternions.
[\[QUATERNIONS\]](#biblio-quaternions "Quaternions")

If q represents the unit quaternion of the device in the earth frame
XYZ, then since the initial body frame is aligned with the earth, q is
as follows.

![q = \[\[q_w\], \[q_x\], \[q_y\], \[q_z\]\] =
\[\[cos(beta/2)cos(gamma/2)cos(alpha/2) -
sin(beta/2)sin(gamma/2)sin(alpha/2)\],
\[sin(beta/2)cos(gamma/2)cos(alpha/2) -
cos(beta/2)sin(gamma/2)sin(alpha/2)\],
\[cos(beta/2)sin(gamma/2)cos(alpha/2) +
sin(beta/2)cos(gamma/2)sin(alpha/2)\],
\[cos(beta/2)cos(gamma/2)sin(alpha/2) +
sin(beta/2)sin(gamma/2)cos(alpha/2)\]\]](equation14.png){height="192"
width="534"}

The above quaternion can be
represented in JavaScript as follows provided the passed parameters are
defined, are
[`absolute`](#dom-deviceorientationevent-absolute) values and those parameters are not null.

```
var degtorad = Math.PI / 180; // Degree-to-Radian conversion

function getQuaternion( alpha, beta, gamma ) {

 var _x = beta ? beta * degtorad : 0; // beta value
 var _y = gamma ? gamma * degtorad : 0; // gamma value
 var _z = alpha ? alpha * degtorad : 0; // alpha value

 var cX = Math.cos( _x/2 );
 var cY = Math.cos( _y/2 );
 var cZ = Math.cos( _z/2 );
 var sX = Math.sin( _x/2 );
 var sY = Math.sin( _y/2 );
 var sZ = Math.sin( _z/2 );

 //
 // ZXY quaternion construction.
 //

 var w = cX * cY * cZ - sX * sY * sZ;
 var x = sX * cY * cZ - cX * sY * sZ;
 var y = cX * sY * cZ + sX * cY * sZ;
 var z = cX * cY * sZ + sX * sY * cZ;

 return [ w, x, y, z ];

}
```

We can check that a Unit Quaternion has been constructed correctly using
Lagrange's four-square theorem

![q_w\^2 + q_x\^2 + q_y\^2 + q_z\^2 = 1](equation18.png){height="28"
width="164"}

as expected.

## [Acknowledgments]
The Device Orientation and Motion specification, originally published as
a Candidate Recommendation in August 2016 under the title
DeviceOrientation Event Specification, was initially developed by the
[Geolocation Working Group](https://www.w3.org/2008/geolocation/). After
the group was closed in 2017, the specification was temporarily retired.
Revitalized in 2019 by the [Devices and Sensors Working
Group](https://www.w3.org/groups/wg/das/), this document has undergone
significant enhancements including improvements in interoperability,
test automation, privacy, and editorial content (see [§ 10
Changes](#changes) section).

In 2024, the Devices and Sensors Working Group partnered with the [Web
Applications Working Group](https://www.w3.org/groups/wg/webapps/),
making this a joint deliverable and continuing the advancement of the
specification. The initial design discussions are preserved not in this
GitHub repository but can be explored through the [Geolocation Working
Group's mailing list
archives](https://lists.w3.org/Archives/Public/public-geolocation/).

The W3C acknowledges Lars Erik Bolstad, Dean Jackson, Claes Nilsson,
George Percivall, Doug Turner, Matt Womer, and Chris Dumez for their
contributions.

## 10. Changes

This section summarizes substantial changes and notable editorial
improvements to guide review. Full details are available from the
[commit log](https://github.com/w3c/deviceorientation/commits/main).
Changes since the [Candidate Recommendation
2016-08-18](https://www.w3.org/TR/2016/CR-orientation-event-20160818/):

- Add Permissions Policy integration, which supersedes the previous
 requirement of only firing events on iframes that were same-origin
 with the top-level frame

- Add note to implementers about bundling permission requests

- Export powerful features Accelerometer, Gyroscope and Magnetometer

- Add Permissions API integration, start requiring requestPermission()
 usage

- editorial: Define API section more normatively and with more dfns

- editorial: Reorder acceleration explanation in Device Motion Model
 section

- editorial: Update explanations of the device rotation and motion
 references

- editorial: Use more precise event handling terms, modernize others

- editorial: Refer to
 [\[SCREEN-ORIENTATION\]](#biblio-screen-orientation "Screen Orientation")
 instead of the orientation change event

- editorial: Reword requirements in \"Security and privacy
 considerations\"

- Mark use cases and requirements and examples sections non-normative

- Remove the oncompassneedscalibration event

- Update references to \"triggered by user activation\", now referred to
 as \"transient activation\"

- Align with DOM phrasing on firing events

- Add a note about acceleration properties for DeviceMotionEvent

- Add a note explaining how the coordinate system differs from the CSS
 coordinate system

- Require no more precise than 0.1 degrees, 0.1 degrees per second, 0.1
 meters per second squared to mitigate a [passive fingerprinting
 issue](https://github.com/w3c/deviceorientation/issues/85)

- Update constructor definition in IDL with the Web IDL

- Add explicit \[Exposed\] to interfaces

- Update IDL dictionaries with new dictionary defaulting setup

- Note the deviceorientationabsolute event and its
 ondeviceorientationabsolute event handler IDL attribute have limited
 implementation experience

- Add requestPermission() API static operation to both
 DeviceOrientationEvent and DeviceMotionEvent

- Add \[SecureContext\] to event handlers ondeviceorientation,
 ondevicemotion and ondeviceorientationabsolute

- Restrict all interfaces to secure contexts

- Remove \[NoInterfaceObject\] from DeviceAcceleration and
 DeviceRotationRate

- Make security and privacy considerations normative

- Add the ondeviceorientationabsolute event handler attribute into the
 IDL block (was only in prose)

- Remove \'?\' from dictionary members of DeviceMotionEventInit

- Use \[Exposed=Window\] extended attribute
