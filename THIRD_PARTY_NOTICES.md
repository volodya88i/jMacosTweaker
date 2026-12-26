# Third-party notices

Gliese contains no third-party source code and links no third-party libraries. It uses only Apple system
frameworks. XcodeGen is a build-time tool and is not part of the app.

Stats, Macs Fan Control and AlDente informed which features to offer. No code was copied from them. Apart from the
sources below, SMC keys, IOKit properties and data formats used here were checked on real hardware by enumeration, and
are marked UNVERIFIED in the code where their meaning could not be confirmed.

macmon (https://github.com/vladkens/macmon) is the source for one key, `PD0R`, the power use of a Mac Studio.

## Asahi Linux and Aurora Linux

The table in `Core/Sensors/ChipSensors.swift` takes the meaning of most temperature keys from their device tree files
(https://github.com/aurora-silicon/linux, commit 72fae0a, `arch/arm64/boot/dts/apple`). The files are offered under
"GPL-2.0+ OR MIT". Gliese uses them under the MIT License:

Copyright The Asahi Linux Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
