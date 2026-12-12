#!/bin/bash
# Build the image codecs and geometry used by PaddleOCR without the video stack.
set -euo pipefail
archive=${1:?Provide opencv-contrib-python-4.10.0.84.tar.gz}
python=${2:?Provide an arm64 Python 3.11 executable with NumPy installed}
output=${3:?Provide a new output directory}
test "$(uname -sm)" = 'Darwin arm64'
test ! -e "$output"
echo "4a3eae0ed9cadf1abe9293a6938a25a540e2fd6d7fc308595caa5896c8b36a0c  $archive" | shasum -a 256 -c -
work=$(mktemp -d /tmp/billdesk-cv.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
tar -xzf "$archive" -C "$work" --strip-components 1 opencv-contrib-python-4.10.0.84/opencv
prefix=$("$python" -IB -c 'import sys; assert sys.version_info[:2] == (3,11); print(sys.prefix)')
numpy=$("$python" -IB -c 'import numpy; print(numpy.get_include())')
cmake -S "$work/opencv" -B "$work/build" \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
  -DCMAKE_C_FLAGS="-ffile-prefix-map=$work=." -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$work=." \
  -DCMAKE_INSTALL_PREFIX="$work/install" -DCMAKE_IGNORE_PREFIX_PATH='/opt/homebrew;/usr/local' \
  -DBUILD_LIST=core,imgproc,imgcodecs,calib3d,python3 -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_opencv_apps=OFF \
  -DPYTHON3_EXECUTABLE="$python" -DPYTHON3_INCLUDE_DIR="$prefix/include/python3.11" \
  -DPYTHON3_LIBRARY="$prefix/lib/libpython3.11.dylib" -DPYTHON3_NUMPY_INCLUDE_DIRS="$numpy" \
  -DPYTHON3_PACKAGES_PATH=lib/python3.11/site-packages -DOPENCV_SKIP_PYTHON_LOADER=ON \
  -DWITH_ADE=OFF -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF -DWITH_OPENEXR=OFF -DWITH_OPENJPEG=OFF \
  -DWITH_JASPER=OFF -DWITH_WEBP=OFF -DWITH_TIFF=OFF -DWITH_AVIF=OFF -DWITH_ITT=OFF \
  -DWITH_OPENCL=OFF -DWITH_LAPACK=OFF -DWITH_EIGEN=OFF -DWITH_PROTOBUF=OFF \
  -DWITH_IPP=OFF -DWITH_CAROTENE=OFF -DBUILD_JPEG=ON -DBUILD_PNG=ON -DBUILD_ZLIB=ON
cmake --build "$work/build" --target opencv_python3 --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-6}"
mkdir -p "$output/licenses"
cp "$work"/build/lib/python3/cv2*.so "$output/"
cp "$work/opencv/LICENSE" "$output/licenses/OpenCV.txt"
for dep in libjpeg-turbo libpng zlib; do
  mkdir "$output/licenses/$dep"
  find "$work/opencv/3rdparty/$dep" -maxdepth 1 -type f \( -iname 'license*' -o -name 'README*' \) -exec cp {} "$output/licenses/$dep/" \;
done
