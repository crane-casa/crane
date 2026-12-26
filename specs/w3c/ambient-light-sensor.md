## 1. Introduction

The Ambient Light Sensor extends the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API")
to provide information about ambient light levels, as detected by the
device's main light detector, in terms of lux units.

### 1.1. Scope

This document specifies an API designed for [use
cases](#usecases-requirements) which require fine grained illuminance
data, with low latency, and possibly sampled at high frequencies.

Common use cases relying on a small set of illuminance values, such as
styling webpages according to contrast level or preferred color scheme
that may be influenced by a device's measured ambient light level are
best served by the `prefers-contrast` and `prefers-color-scheme` CSS
media features
[\[MEDIAQUERIES-5\]](#biblio-mediaqueries-5 "Media Queries Level 5")
as well as the accompanying `matchMedia` API
[\[CSSOM-VIEW-1\]](#biblio-cssom-view-1 "CSSOM View Module")
and are out of scope of this API.

 The
[\[MEDIAQUERIES-5\]](#biblio-mediaqueries-5 "Media Queries Level 5")
specification used to contain a `light-level` media feature that was
more directly tied to ambient light readings. It has since been
[dropped](https://github.com/w3c/csswg-drafts/commit/f5b663c27d5a2715239633f4916880563969d770)
from the specification in favor of the higher-level
`prefers-color-scheme` and `prefers-contrast` media features.

## 2. Examples

In this simple example, ambient light
sensor is created with default configuration. Whenever a new
[reading](https://w3c.github.io/sensors/#sensor-reading) is available, it is printed to the console.

``` highlight
const sensor = new AmbientLightSensor();
sensor.onreading = () => console.log(sensor.illuminance);
sensor.onerror = event => console.log(event.error.name, event.error.message);
sensor.start();
```

In this example, the exposure value
(EV) at ISO 100 is calculated from the ambient light [sensor
readings](https://w3c.github.io/sensors/#sensor-reading). Initially, we check that the user agent has
permissions to access ambient light [sensor
readings](https://w3c.github.io/sensors/#sensor-reading). Then, the
[`illuminance`](#dom-ambientlightsensor-illuminance) value is converted to the closest
exposure value.

``` highlight
navigator.permissions.query({ name: 'ambient-light-sensor' }).then(result => {
 if (result.state === 'denied') {
 console.log('Permission to use ambient light sensor is denied.');
 return;
 }

 const als = new AmbientLightSensor({frequency: 20});
 als.addEventListener('activate', () => console.log('Ready to measure EV.'));
 als.addEventListener('error', event => console.log(`Error: ${event.error.name}`));
 als.addEventListener('reading', () => {
 // Defaut ISO value.
 const ISO = 100;
 // Incident-light calibration constant.
 const C = 250;

 let EV = Math.round(Math.log2((als.illuminance * ISO) / C));
 console.log(`Exposure Value (EV) is: ${EV}`);
 });

 als.start();
});
```

This example demonstrates how ambient
light [sensor
readings](https://w3c.github.io/sensors/#sensor-reading) can be mapped to recommended workplace light levels.

``` highlight
const als = new AmbientLightSensor();

als.onreading = () => {
 let str = luxToWorkplaceLevel(als.illuminance);
 if (str) {
 console.log(`Light level is suitable for: ${str}.`);
 }
};

als.start();

function luxToWorkplaceLevel(lux) {
 if (lux > 20 && lux < 100) {
 return 'public areas, short visits';
 } else if (lux > 100 && lux < 150) {
 return 'occasionally performed visual tasks';
 } else if (lux > 150 && lux < 250) {
 return 'easy office work, classes, homes, theaters';
 } else if (lux > 250 && lux < 500) {
 return 'normal office work, groceries, laboratories';
 } else if (lux > 500 && lux < 1000) {
 return 'mechanical workshops, drawing, supermarkets';
 } else if (lux > 1000 && lux < 5000) {
 return 'detailed drawing work, visual tasks of low contrast';
 }

 return;
}
```

## 3. Security and Privacy Considerations

[!(data:image/svg+xml;base64,PHN2ZyBhcmlhLWxhYmVsPSIoVGhpcyBpcyBhIHRyYWNraW5nIHZlY3Rvci4pIiBjbGFzcz0iZGFya21vZGUtYXdhcmUiIGhlaWdodD0iNjQiIHJvbGU9ImltZyIgd2lkdGg9IjQ2Ij48dGl0bGU+VGhlcmUgaXMgYSB0cmFja2luZyB2ZWN0b3IgaGVyZS48L3RpdGxlPjx1c2UgaHJlZj0iI2I3MzJiM2ZlIiAvPjwvc3ZnPg==)](https://infra.spec.whatwg.org/#tracking-vector) Ambient Light Sensor provides information
about lighting conditions near the device environment. Potential privacy
risks include:

- Profiling. Ambient Light Sensor can leak information about user's use
 patterns and surrounding. This information can be used to enhance user
 profiling and behavioral analysis.

- Cross-device linking. Two devices can access web sites that include
 the same third-party script that correlates lighting levels over time.

- Cross-device communication. A simple broadcast communication method
 can use device screen or camera LED flashes to broadcast messages read
 out with an Ambient Light Sensor in a close by device.

- Cross-origin leaks. Light emitted from the screen can be reflected
 back to the sensor from nearby reflective surfaces. Malicious sites
 can embed resources from different origins and scale the content to
 display particular pixels to allow distinguishing the contents, pixel
 by pixel.

- Hijacking browsing history. Styling visited links to allow
 distinguishing the light levels associated with visited and unvisited
 links i.e. visited links styled as a block of black screen; white for
 unvisited.

Works such as
[\[ALSPRIVACYANALYSIS\]](#biblio-alsprivacyanalysis "Privacy analysis of Ambient Light Sensors"),
[\[PINSKIMMINGVIASENSOR\]](#biblio-pinskimmingviasensor "PIN Skimming: Exploiting the Ambient-Light Sensor in Mobile Devices"),
[\[STEALINGSENSITIVEDATA\]](#biblio-stealingsensitivedata "Stealing sensitive browser data with the W3C Ambient Light Sensor API"),
[\[VIDEORECOGNITIONAMBIENTLIGHT\]](#biblio-videorecognitionambientlight "Video recognition using ambient light sensors"),
and
[\[IMAGINGPRIVACY\]](#biblio-imagingprivacy "Imaging privacy threats from an ambient light sensor")
delve further into these issues.

To mitigate these threats specific to Ambient Light Sensor, user agents
must [reduce
accuracy](https://w3c.github.io/sensors/#reduce-accuracy) of sensor readings. User agents may also [limit maximum
sampling
frequency](https://w3c.github.io/sensors/#limit-max-frequency).

These mitigation strategies complement the [generic
mitigations](https://w3c.github.io/sensors/#mitigation-strategies) defined in the Generic Sensor API
[\[GENERIC-SENSOR\]](#biblio-generic-sensor "Generic Sensor API").

### 3.1. Reducing sensor readings accuracy

In order to [reduce
accuracy](https://w3c.github.io/sensors/#reduce-accuracy) of sensor readings, this specification defines a
[threshold check
algorithm](https://w3c.github.io/sensors/#threshold-check-algorithm) (the [ambient light threshold check
algorithm](#ambient-light-threshold-check-algorithm)) and a [reading quantization
algorithm](https://w3c.github.io/sensors/#reading-quantization-algorithm) (the [ambient light reading quantization
algorithm](#ambient-light-reading-quantization-algorithm)).

These algorithms make use of the [illuminance rounding
multiple](#illuminance-rounding-multiple) and the [illuminance threshold
value](#illuminance-threshold-value). Implementations must adhere to the following
requirements for their values:

- The [illuminance rounding
 multiple](#illuminance-rounding-multiple) must be at least 50 lux.

- The [illuminance threshold
 value](#illuminance-threshold-value) should be at least half of the [illuminance rounding
 multiple](#illuminance-rounding-multiple).

 Choosing an [illuminance rounding
multiple](#illuminance-rounding-multiple) requires balancing not exposing readouts that are too
precise while also providing readouts that are still useful for API
users. The value of 50 lux as a minimum for the [illuminance rounding
multiple](#illuminance-rounding-multiple) was determined in [GitHub issue
#13](https://github.com/w3c/ambient-light/issues/13#issuecomment-302393458)
after different ambient light level measurements under different
lighting conditions were
[gathered](https://docs.google.com/spreadsheets/d/1vUojkaaif6AmftQmtqra1w9Z7CH00Cn9pb0Ci6v5_Jk)
and shown to thwart the attack described in
[\[STEALINGSENSITIVEDATA\]](#biblio-stealingsensitivedata "Stealing sensitive browser data with the W3C Ambient Light Sensor API").
50 lux is also higher than the 5 lux required to make video recognition
using ambient light sensor readings
([\[VIDEORECOGNITIONAMBIENTLIGHT\]](#biblio-videorecognitionambientlight "Video recognition using ambient light sensors"))
infeasible.

 The [illuminance threshold
value](#illuminance-threshold-value) is used to prevent leaking the fact that readings are
hovering around a particular value but getting quantized to different
values. For example, if [illuminance rounding
multiple](#illuminance-rounding-multiple) is 50, this prevents switching the illuminance value
between 0 and 50 if the raw readouts switch between 24 and 26. The
efficacy of the [threshold check
algorithm](https://w3c.github.io/sensors/#threshold-check-algorithm) as an auxiliary fingerprinting mitigation strategy has
not been mathematically proven, but it has been added to this
specification based on implementation experience. [Chromium bug
1332536](https://crbug.com/1332536) and [Chromium review
3666917](https://crrev.com/c/3666917) contain more information about
this.

## 4. Model

The [Ambient Light Sensor] [sensor
type](https://w3c.github.io/sensors/#sensor-type)'s associated
[`Sensor`](https://w3c.github.io/sensors/#sensor) subclass is the
[`AmbientLightSensor`](#ambientlightsensor) class.

The [Ambient Light
Sensor](#ambient-light-sensor) has a [default
sensor](https://w3c.github.io/sensors/#default-sensor), which is the device's main light detector.

The [Ambient Light
Sensor](#ambient-light-sensor) is a [powerful
feature](https://w3c.github.io/permissions/#dfn-powerful-feature) that is identified by the
[name](https://w3c.github.io/permissions/#dfn-name)
\"[`ambient-light-sensor`]\", which is also
its associated [sensor permission
name](https://w3c.github.io/sensors/#sensor-permission-names). Its [permission revocation
algorithm](https://w3c.github.io/permissions/#dfn-permission-revocation-algorithm) is the result of calling the [generic sensor permission
revocation
algorithm](https://w3c.github.io/sensors/#generic-sensor-permission-revocation-algorithm) with \"ambient-light-sensor\".

The [Ambient Light
Sensor](#ambient-light-sensor) is a [policy-controlled
feature](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature) identified by the string \"ambient-light-sensor\". Its
[default
allowlist](https://w3c.github.io/webappsec-permissions-policy/#policy-controlled-feature-default-allowlist) is `'self'`.

The [Ambient Light
Sensor](#ambient-light-sensor) has a [virtual sensor
type](https://w3c.github.io/sensors/#virtual-sensor-type), which is
\"[`ambient-light`]\".

The [current light level] or [illuminance] is a value that represents the
ambient light level around the hosting device. Its unit is the lux (lx)
[\[SI\]](#biblio-si "SI Brochure: The International System of Units (SI), 8th edition").

 The precise lux value reported by different devices in
the same light can be different, due to differences in detection method,
sensor construction, etc.

The [Ambient Light
Sensor](#ambient-light-sensor) has an [illuminance rounding
multiple], measured
in lux, which represents a number whose multiples the illuminance
readings will be rounded up to.

The [Ambient Light
Sensor](#ambient-light-sensor) has an [illuminance threshold
value], measured in lux, which is used in the [ambient light
threshold check
algorithm](#ambient-light-threshold-check-algorithm).

 see [§ 3.1 Reducing sensor readings
accuracy](#reduce-sensor-accuracy) for minimum requirements for the
values described above.

## 5. API

### 5.1. The AmbientLightSensor Interface

```
[SecureContext, Exposed=Window]
interface AmbientLightSensor : Sensor {
 constructor(optional SensorOptions sensorOptions = );
 readonly attribute double? illuminance;
};
```

To construct an
[`AmbientLightSensor`](#ambientlightsensor) object the user agent must invoke the [construct an
ambient light sensor
object](#construct-an-ambient-light-sensor-object) abstract operation.

#### 5.1.1. The illuminance attribute

The
[`illuminance`](#dom-ambientlightsensor-illuminance) getter steps are:

1. Let `illuminance` be the result of invoking [get value
 from latest
 reading](https://w3c.github.io/sensors/#get-value-from-latest-reading) with
 [this](https://webidl.spec.whatwg.org/#this) and \"illuminance\" as arguments.

2. Return `illuminance`.

## 6. Abstract Operations

### 6.1. Construct an ambient light sensor object

: `options`, a
 [`SensorOptions`](https://w3c.github.io/sensors/#dictdef-sensoroptions) object.

output

: An
 [`AmbientLightSensor`](#ambientlightsensor) object.

1. Let `allowed` be the result of invoking [check sensor
 policy-controlled
 features](https://w3c.github.io/sensors/#check-sensor-policy-controlled-features) with
 [`AmbientLightSensor`](#ambientlightsensor).

2. If `allowed` is false, then:

 1. [Throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

3. Let `ambient_light_sensor` be the new
 [`AmbientLightSensor`](#ambientlightsensor) object.

4. Invoke [initialize a sensor
 object](https://w3c.github.io/sensors/#initialize-a-sensor-object) with `ambient_light_sensor` and
 `options`.

5. Return `ambient_light_sensor`.

### 6.2. Ambient light threshold check algorithm

The [Ambient Light
Sensor](#ambient-light-sensor) [sensor
type](https://w3c.github.io/sensors/#sensor-type) defines the following [threshold check
algorithm](https://w3c.github.io/sensors/#threshold-check-algorithm):

: `newReading`, a [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

: `latestReading`, a [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

output

: A [boolean](https://infra.spec.whatwg.org/#boolean) indicating whether the difference in readings is
 significant enough.

1. If `newReading`\[\"illuminance\"\] is null, return true.

2. If `latestReading`\[\"illuminance\"\] is null, return
 true.

3. Let `newIlluminance` be
 `newReading`\[\"illuminance\"\].

4. Let `latestIlluminance` be
 `latestReading`\[\"illuminance\"\].

5. If [abs](https://tc39.es/ecma262/#eqn-abs)(`latestIlluminance` -
 `newIlluminance`) \< [illuminance threshold
 value](#illuminance-threshold-value), return false.

6. Let `roundedNewReading` be the result of invoking the
 [ambient light reading quantization
 algorithm](#ambient-light-reading-quantization-algorithm) algorithm with `newIlluminance`.

7. Let `roundedLatestReading` be the result of invoking the
 [ambient light reading quantization
 algorithm](#ambient-light-reading-quantization-algorithm) algorithm with `latestIlluminance`.

8. If `roundedNewReading`\[\"illuminance\"\] and
 `roundedLatestIlluminance`\[\"illuminance\"\] are equal,
 return false.

9. Otherwise, return true.

 This algorithm invokes the [ambient light reading
quantization
algorithm](#ambient-light-reading-quantization-algorithm) to ensure that readings that round up to the same value
do not trigger an update in the main [update latest
reading](https://w3c.github.io/sensors/#update-latest-reading) algorithm. Not doing so would indicate to users that
the raw illuminance readings are within a range where they differ by at
least the [illuminance threshold
value](#illuminance-threshold-value) but do not round up to different [illuminance rounding
multiple](#illuminance-rounding-multiple).

### 6.3. Ambient light reading quantization algorithm

The [Ambient Light
Sensor](#ambient-light-sensor) [sensor
type](https://w3c.github.io/sensors/#sensor-type) defines the following [reading quantization
algorithm](https://w3c.github.io/sensors/#reading-quantization-algorithm):

: `reading`, a [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

output

: A [sensor
 reading](https://w3c.github.io/sensors/#sensor-reading)

1. Let `quantizedReading` be `reading`.

2. Set `quantizedReading`\[\"illuminance\"\] to the multiple
 of the [illuminance rounding
 multiple](#illuminance-rounding-multiple) that `reading`\[\"illuminance\"\] is
 closest to.

3. Return `quantizedReading`.

## 7. Automation

This section extends [Generic Sensor API § 9
Automation](https://w3c.github.io/sensors/#automation) by providing
[Ambient Light
Sensor](#ambient-light-sensor)-specific virtual sensor metadata.

The [illuminance reading parsing
algorithm], given a JSON
[`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects) `parameters`, must return the result of
invoking [parse single-value number
reading](https://w3c.github.io/sensors/#parse-single-value-number-reading) with `parameters` and \"`illuminance`\".

The [per-type virtual sensor
metadata](https://w3c.github.io/sensors/#per-type-virtual-sensor-metadata)
[map](https://infra.spec.whatwg.org/#ordered-map) must have the following
[entry](https://infra.spec.whatwg.org/#map-entry):

[key](https://infra.spec.whatwg.org/#map-key)

: \"[`ambient-light`](#ambient-light-virtual-sensor-type)\"

[value](https://infra.spec.whatwg.org/#map-value)

: A [virtual sensor
 metadata](https://w3c.github.io/sensors/#virtual-sensor-metadata) whose [reading parsing
 algorithm](https://w3c.github.io/sensors/#virtual-sensor-metadata-reading-parsing-algorithm) is [illuminance reading parsing
 algorithm](#illuminance-reading-parsing-algorithm).

## 8. Use Cases and Requirements

- A Web application provides input for a smart home system to control
 lighting.

- A Web application checks whether light level at work space is
 sufficient.

- A Web application calculates settings for a camera with manual
 controls (aperture, shutter speed, ISO).

- A Web application checks the current light level to determine whether
 a camera stream will contain data that is accurate enough for its
 purposes (e.g. human presence verification).

While some of the use cases may benefit from obtaining precise ambient
light measurements, the use cases that convert ambient light level
fluctuations to user input events would benefit from higher [sampling
frequencies](https://w3c.github.io/sensors/#sampling-frequency).

## 9. Acknowledgements

Doug Turner for the initial prototype and Marcos Caceres for the test
suite.

Paul Bakaus for the LightLevelSensor idea.

Mikhail Pozdnyakov and Alexander Shalamov for the use cases and
requirements.

Lukasz Olejnik for the privacy risk assessment.
