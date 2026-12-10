#!/bin/bash
set -euo pipefail
project="$(cd "$(dirname "$0")" && pwd)"
build_dir="${YINGDU_BUILD_DIR:-$project/build}"
target="${1:-$build_dir/映读.app}"
assets="$project/Resources"
source_dir="$project/Sources"
mkdir -p "$build_dir" "$target/Contents/MacOS" "$target/Contents/Resources" "$target/Contents/Frameworks"
tool_sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
swift_bin="${SWIFTC:-$(xcrun --find swiftc)}"
cxx_bin="${CXX:-$(xcrun --find clang++)}"
model="${YINGDU_MODEL:-$build_dir/vendor/Qwen3-1.7B-Q4_K_M.gguf}"
framework="${YINGDU_FRAMEWORK:-$build_dir/vendor/build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework}"
if [[ ! -f "$model" || ! -f "$framework/llama" ]]; then
    "$project/Tools/fetch-runtime.sh" "$build_dir/vendor"
fi
framework_dir="$(dirname "$framework")"
flags=(-sdk "$tool_sdk" -target arm64-apple-macosx26.0 -module-cache-path "$build_dir/modules" -parse-as-library)
"$cxx_bin" -std=c++17 -O2 -arch arm64 -mmacosx-version-min=26.0 -isysroot "$tool_sdk" \
    -F "$framework_dir" -c "$source_dir/LocalEngine.cpp" -o "$build_dir/LocalEngine.o"
"$swift_bin" "${flags[@]}" -O -module-name YingDu -F "$framework_dir" -import-objc-header "$source_dir/LocalEngine.h" \
    "$source_dir"/*.swift "$build_dir/LocalEngine.o" -framework llama -lc++ -Xlinker -rpath \
    -Xlinker '@executable_path/../Frameworks' -o "$target/Contents/MacOS/YingDu"
cp "$assets/Info.plist" "$target/Contents/Info.plist"
cp "$project/LICENSE" "$target/Contents/Resources/YingDu-LICENSE.txt"
cp "$assets/AppIcon.icns" "$assets/Lesson.png" "$assets/"*-LICENSE.txt "$assets/ThirdParty.txt" "$target/Contents/Resources/"
cp -c "$model" "$target/Contents/Resources/Qwen3-1.7B-Q4_K_M.gguf" 2>/dev/null ||
    cp "$model" "$target/Contents/Resources/Qwen3-1.7B-Q4_K_M.gguf"
ditto "$framework" "$target/Contents/Frameworks/llama.framework"
plutil -lint "$target/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$target/Contents/Frameworks/llama.framework"
codesign --force --sign - --identifier local.yingdu.ScreenStudy --timestamp=none "$target"
codesign --verify --deep --strict "$target"
echo "$target"
