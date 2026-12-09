# NOTICE

modularOS (the macOS app in `apps/macos/`, the core in `core/`, the installer in `enabler/` and the scripts in
`scripts/`) is released under the MIT License. See `LICENSE` for the full text. SPDX identifier: `MIT`.

Copyright (c) 2026 receptionOS

Code that other contributors wrote for modularOS before its first public release is released under the MIT License
too, with their consent given on 7 December 2026.

## Trademarks

The names receptionOS, modularOS and moduleONE, the receptionOS signet (`apps/macos/Resources/brand/`,
`apps/macos/Resources/StatusIcon.pdf`) and the app icon (`apps/macos/Resources/AppIcon.icns`) are trademarks of
their owner. This is separate from the license: the MIT License covers the code and does not grant any right to use
these names or marks, except as needed to describe where the software comes from. Modified versions may not be
distributed under these names or with this signet or icon.

## Third-party marks shown in the app

The agents board (`core/packages/daemon/src/core/dock-page.ts`) draws small marks in front of an agent's name so
you can tell which tool runs it. They are trademarks of their owners and are used only to identify those tools;
nothing here implies an integration with, or an endorsement by, their owners. They are not covered by this
project's license.

- The Claude Code character: a trademark of Anthropic, PBC.
- The OpenAI Blossom (shown for Codex): a trademark of OpenAI. Path geometry taken from `docs/assets/logo.svg` in
  https://github.com/openai/openai-agents-python.
- The OpenClaw logo: a mark of its owner. Path geometry taken from `ui/public/favicon.svg` in
  https://github.com/openclaw/openclaw at commit 59c74d52601820df7f751b89391acc34e187cd87.

The two repositories above are published under the MIT License. For the copied SVG path data:

    MIT License

    Copyright (c) 2025 OpenAI
    Copyright (c) 2026 OpenClaw Foundation

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

## Third-party components in this repository

### internetvin-terminal (MIT)

Parts of `core/packages/plugin` derive from internetvin-terminal.

    MIT License

    Copyright (c) 2025 Vin Verma (original internetvin-terminal)

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

### eM3499-Monitor (MIT)

The USB display protocol constants in `apps/macos/Sources/MOCore/DirectUSB/` (frame header layout and the display
vendor's public RSA key) follow eM3499-Monitor (https://github.com/xormal/eM3499-Monitor), `src/em3499_monitor/display.py`.
The Swift code is our own implementation.

    MIT License

    Copyright (c) 2026 Alexander Romanoff

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

### Inter Tight (SIL Open Font License 1.1)

`core/packages/daemon/src/core/assets/inter-tight.ttf`, Copyright 2022 The Inter Project Authors
(https://github.com/rsms/inter-tight). The font stays under the OFL-1.1; its full text is next to it in
`inter-tight-OFL.txt`.

### Flux (MIT)

`core/packages/daemon/src/core/assets/flux/`, Copyright (c) 2021 Sander Melnikov (https://github.com/sandydoo/flux).
The full MIT text is next to it in `flux/flux-MIT.txt`.

## Components downloaded at build time (not in this repository)

`apps/macos/scripts/fetch-vendor.sh` downloads these when you build, checks them against the checksums pinned in
`apps/macos/scripts/vendor.lock`, and takes their license files from the downloaded archives:

- Node.js 24.22.1 (MIT; bundles OpenSSL under Apache-2.0, ICU and other components with their own licenses),
  embedded in the app as `Contents/Helpers/node`.
- Sparkle 2.10.1 (MIT, with BSD-licensed components), embedded as `Contents/Frameworks/Sparkle.framework`.

npm dependencies of `core/` are installed by `npm ci` from `core/package-lock.json`; each package carries its own
license. The production dependencies use permissive licenses (MIT, ISC, Apache-2.0, BSD variants,
(MPL-2.0 OR Apache-2.0), (MIT OR CC0-1.0)).
Two of them are bundled into the service file `dockd.cjs` and their notices are in `core/NOTICE.md`: the A2A
JavaScript SDK `@a2a-js/sdk` (Apache-2.0, used by the experimental Multiplayer feature) and its dependency `jose` (MIT).

The optional moduleONE display needs the display vendor's macOS driver. It is not part of this repository; you
provide it yourself when you build (`scripts/zbuduj.sh --sterownik <file.pkg>`).
