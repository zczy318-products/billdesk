# Local macOS distribution candidate

Use a disposable build directory on Apple Silicon. Start with a [reviewed source export](source-publication.md), a clean Flutter release build and an isolated package cache. Keep the candidate private through the [release checks](release-checklist.md). The local package targets `/Applications/Billdesk.app`. Inspect the expanded payload without installing over a working copy.

## Inputs

- Use Flutter with the checked-in lockfile, Xcode, CMake, Python 3.11 and Gitleaks 8.30.1. The image-only extension targets macOS 13 or later.
- Set `RUNTIME` to a trusted, disposable standalone CPython 3.11 directory with the [Python requirements](../requirements.txt) already installed, including NumPy and `opencv-contrib-python` 4.10.0.84. Use a clean managed interpreter dedicated to this build. A virtual environment and a developer's home directory are unsuitable. Record the specific interpreter build, installed package versions, hashes and build options. The requirements file allows multiple resolutions.
- Download the [OpenCV source archive](https://files.pythonhosted.org/packages/1d/33/7b8ec6c4d45e678b26297e4a5e76464a93033a9adcc8c17eac01097065f6/opencv-contrib-python-4.10.0.84.tar.gz) and set `ARCHIVE` to its absolute path. The build script checks the SHA-256 before unpacking and disables FFmpeg. Inspect its build summary and native dependencies.
- Use [model setup](../setup_models.py) in the disposable source tree. Review any changes to the six approved hashes in [the package checks](../scripts/public_bundle.py) against the upstream model files and license terms.

## Build and verify

Run these commands from the extracted source root. Keep `work` outside that tree. The final hard link needs a local filesystem supporting hard links. A normal development build can include additional dependencies and local paths. Use the checked workflow for each candidate.

```sh
set -eu
work=$(mktemp -d /tmp/billdesk-stage.XXXXXXXX)
export PUB_CACHE="$work/pub-cache"
python3 scripts/public_source.py
python3 setup_models.py
(cd mobile && flutter pub get --enforce-lockfile && flutter build macos --release --no-pub)
cp -R mobile/build/macos/Build/Products/Release/Billdesk.app "$work/"
bash scripts/build_macos_opencv.sh "$ARCHIVE" "$RUNTIME/bin/python3.11" "$work/opencv"
otool -L "$work"/opencv/cv2.*.so
python3 scripts/package_desktop.py --platform macos --app "$work/Billdesk.app" \
  --standalone-python "$RUNTIME" --models models --public-opencv "$work/opencv" \
  --macos-pkg "$work/Billdesk-internal.pkg"
pkgutil --expand-full "$work/Billdesk-internal.pkg" "$work/check"
python3 scripts/public_bundle.py "$work/check"
python3 scripts/verify_macos_app.py --app "$work/check/Payload/Billdesk.app"
shasum -a 256 "$work/Billdesk-internal.pkg"
```

Use a Python environment with `openpyxl` for the last application test. It launches a moved copy with an isolated ledger and loopback ports. Confirm OCR, PDF preview, approval, Excel contents, device permissions, process cleanup and the app seal. The checked package path scans the sealed application and expanded installer before creating the output. Verify `Contents/Resources/backend/runtime-inventory.json`, the model hashes, actual native linkage and all [third-party notices](../THIRD_PARTY_NOTICES.md). The original wheel metadata remains for dependency discovery. Its file list describes the upstream wheel before pruning and replacement.

The scanner checks binary content and runs Gitleaks separately inside Python's `site-packages`. [Reviewed dependency matches](../scripts/reviewed-runtime.json) cover selected upstream `generic-api-key` alerts only at recorded lines of exact files. They include type annotations, model names, test vectors, public client identifiers and protocol examples. A changed hash or new alert requires private inspection. Compare the affected file with independently obtained upstream material and review its actual contents before changing a record. Never copy a detected value into the review file. Source export uses no such exceptions.

The resulting app has an ad hoc signature and the installer is unsigned. Apply distribution signing and notarization separately for an approved public binary. Recheck the final signed payload, inventory and checksums after signing. Keep all signing material outside the source and package staging directories.
