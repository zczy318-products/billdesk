# Third-party notices

Billdesk uses the [Apache License 2.0](LICENSE). Third-party components keep their own terms. The source tree, a development environment and a packaged application can contain different material. This guide identifies known components and outstanding checks. The inventory for a particular binary must come from that build.

## Material in the source tree

**[Barlow Condensed ExtraBold](mobile/assets/fonts/BarlowCondensed-ExtraBold.ttf)**

Copyright 2017 The Barlow Project Authors. See the [SIL Open Font License 1.1 and copyright notice](mobile/assets/fonts/OFL.txt).

Keep the notice and license with redistributed copies of the font, including Flutter assets and the optional browser workbench. The OFL covers the font. The brand artwork, platform icons and fictional sample documents are separate assets. Review their provenance and publication rights independently.

## What a build may add

| Component | Where to check |
| --- | --- |
| Flutter and Dart | [App manifest](mobile/pubspec.yaml) and [resolved packages](mobile/pubspec.lock). Review the shipped engine, fonts, plugins and native dependencies for each target. Examples include `pdfx`, `paddle_ocr_flutter`, `mobile_scanner`, `sqflite` and `share_plus`. Check native PDF and OCR libraries and model assets separately. |
| Python service | [Python requirements](requirements.txt) include FastAPI, Uvicorn, python-multipart, pypdfium2, PaddleOCR, PaddlePaddle, openpyxl, Pillow, ReportLab, cryptography and Playwright. Version ranges and transitive dependencies make the installed runtime the relevant inventory for a package. |
| Desktop runtime | [Desktop packaging](scripts/package_desktop.py) can copy standalone CPython 3.11 and install the requirements into it. Inspect the interpreter license, standard library, bundled libraries, wheels, vendored code and native binaries. The Playwright driver can include Node.js and separate notices. Inspect PDFium and its dependency notices alongside pypdfium2. |
| OCR weights | [Model setup](setup_models.py) downloads `PP-OCRv5_mobile_det` and `PP-OCRv5_mobile_rec` inference artifacts. `--models` copies the supplied directory into the backend. Verify the exact files, origin, hashes and redistribution terms for each weight set independently of the Python package licenses. |
| Optional web interface | `--legacy-web` adds the web files, brand and font directories to the backend. Flutter has its own asset declarations. Inspect both copies when included. |

The Alibaba Cloud workflow expects separately installed `agent-browser` and Chrome or Chromium. Local model features use a separately running Ollama service with `qwen3:4b`. Odoo, mail servers and compatible AI endpoints are external integrations. If a distributor includes any additional executable, browser, service or model, review it as part of that distribution.

## Findings from a local macOS preview

These observations concern one Python 3.11 runtime. They do not establish the contents or redistribution terms of a future build.

- **OpenCV and FFmpeg need resolution before binary distribution.** `opencv-contrib-python` 4.10.0.84 includes `cv2/LICENSE-3RD-PARTY.txt`, which lists FFmpeg under LGPL 2.1. The bundled `libavcodec`, `libavformat` and `libavutil` binaries in `cv2/.dylibs` report **GPL version 3 or later** and include `--enable-gpl` and `--enable-version3` in their build configuration. The directory also contains `libx264` and `libx265`. Review the actual builds, linkage and corresponding source obligations. Resolve the discrepancy or replace or omit the affected components and retest before distributing a package containing them.
- **Other license checks.** `crc32c` 2.9.post0 declares LGPL-2.1-or-later. `python-bidi` 0.6.12 includes LGPL v3 text. Shapely 2.2.0 includes GEOS libraries and a `LICENSE_GEOS` identifying LGPL v2.1. Check the applicable terms for each binary, including source availability and the ability to replace or relink libraries where required. Review MPL terms for `certifi` and `tqdm` as well.
- **Nested license material.** pypdfium2 5.15.2 includes `licenses/LICENSES` and `licenses/BUILD_LICENSES` under its distribution metadata. Playwright includes driver and package notices outside its Python metadata. Check these directories, CPython's `LICENSE.txt` and native library notices even when an automated collector finds a package license.

## Before distributing binaries

The macOS `--public-opencv` packaging path uses a prebuilt Python runtime and replaces the wheel's `cv2` directory with an image-only extension. The build script `scripts/build_macos_opencv.sh` sets `WITH_FFMPEG=OFF`. The original distribution metadata remains for PaddleX. Inspect the final extension, linked libraries and packaged files to confirm which build actually shipped.

The [macOS candidate guide](docs/macos-distribution.md) describes the isolated build and unpacking checks. The packaging helper `scripts/public_bundle.py` writes `backend/runtime-inventory.json` with Python distribution names and versions, detected notice paths, model hashes and an OpenCV entry. The `bce-python-sdk` attribution is in the `baidubce` module header. The Apache 2.0 text is in `backend/LICENSE`. The `other_notices` list includes Playwright driver and nested library notices. Check the referenced files under `backend/runtime/`, including `OpenCV-licenses/`. The desktop packager also copies this notice into the public backend. The inventory does not enumerate every native library, Flutter asset or plugin.

For each platform and architecture, provide the generated dependency inventory and collected license texts with the matching package. Reconcile them against the unpacked artifact, including components without metadata or discoverable license files. Supply missing copyright and attribution notices, license texts, modification notices, corresponding source and any required build or relinking materials under the applicable terms. The Flutter license screen and generated files alone cannot establish compliance.

Hold any affected binary until unresolved terms are cleared or the component is removed or replaced. Review [source publication](docs/source-publication.md) and [binary release checks](docs/release-checklist.md) separately.
