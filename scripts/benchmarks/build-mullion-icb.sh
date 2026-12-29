set -eu
if [ "$#" != 4 ]; then
  echo "Usage: bash $0 MetalSharp-Wine.app mullion-source new-output-directory allocator-directory" >&2
  exit 2
fi
app=$(cd "$1" && pwd -P)
source_dir=$(cd "$2" && pwd -P)
patch_dir=$(cd "$(dirname "$0")" && pwd -P)
core=$(cd "$4" && pwd -P)/d3d12core.dll
test -s "$core"
(cd "$4" && shasum -a 256 d3d12core.dll | cmp - allocator.sha256)
target=src/winemetal/unix/winemetal_unix.c
library=Contents/lib/mullion/aarch64-unix/winemetal.so
check_hash() {
  if [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" != "$2" ]; then
    echo "Unexpected build of $1" >&2
    exit 1
  fi
}
test "$(uname -m)" = arm64
original="$app/$library"
if [ -f "$app/Contents/lib/mullion/aarch64-unix/original.so" ]; then
  check_hash "$app/$library" 96c0d7c8a2b92cc49e337b2858336f98a807120655ff79d11a5fcc4fe3231f95
  original="$app/Contents/lib/mullion/aarch64-unix/original.so"
else
  codesign --verify --strict "$app"
fi
check_hash "$original" a5b8110a016fc228e874197a8bf40127473e7da7b92b2a816a8a7770fe31737d
check_hash "$app/Contents/lib/mullion/aarch64-windows/d3d12core.dll" fcaf6723b565edd10c36fa3460c0615eb1d903d363ff95670d8597d6f6fb5928
check_hash "$source_dir/$target" 76ce07237dba91dcc002d56083a1aa3e7a9dee13e44dd9db94eeb06fc4f12c65
parent=$(cd "$(dirname "$3")" && pwd -P)
case "$parent/" in "$app/"*) exit 1 ;; esac
mkdir "$3"
cd "$3"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
patch -s -o "$work/bridge.c" "$source_dir/$target" < "$patch_dir/mullion-icb.patch"
if [ -f "$(dirname "$core")/stages.sha256" ]; then
  cmp "$(dirname "$core")/stages.sha256" "$(dirname "$core")/allocator.sha256"
  patch -s -F0 "$work/bridge.c" < "$patch_dir/mullion-stages.patch"
fi
sed 's/\[device supportsPlacementSparse\]/[(id)device supportsPlacementSparse]/g' "$work/bridge.c" > "$work/bridge.m"
cat > "$work/sdk.h" <<'HEADER'
#import <Metal/Metal.h>
struct WMTMemoryKeeper;
@interface NSObject (PlacementSparse)
- (BOOL)supportsPlacementSparse;
@end
HEADER
flags=()
if [ -f "$(dirname "$core")/p4.sha256" ]; then
  cmp "$(dirname "$core")/p4.sha256" "$(dirname "$core")/allocator.sha256"
  flags+=("-DMB_P4=1")
fi
if [ -f "$(dirname "$core")/resource-control.sha256" ]; then
  cmp "$(dirname "$core")/resource-control.sha256" "$(dirname "$core")/allocator.sha256"
  flags+=("-DMB_LAYOUT_CONTROL=1")
fi
for name in MullionMetal4Buffer MullionMetal4Encoder MullionMetal4Parts MullionMetalHost MullionMetalView WMTListenerHold WMTSharedNameKeeper; do
  flags+=("-D$name=MB$name")
done
xcrun clang -O2 -fblocks -include "$work/sdk.h" -I"$patch_dir" -I"$source_dir/src/airconv" -I"$source_dir/src/winemetal" \
  -I"$source_dir/include" -I"$source_dir/src/winemetal/unix" "${flags[@]}" -c "$work/bridge.m" -o "$work/bridge.o"
cp -cR "$app" MetalSharp-Wine.app
lib=MetalSharp-Wine.app/Contents/lib
m=$lib/mullion/aarch64-unix
w=$lib/wine/aarch64-unix
test "$(cd "$m" && pwd -P)" = "$(pwd -P)/$m"
if [ -f "$m/original.so" ]; then
  rm "$m/winemetal.so"
else
  mv "$m/winemetal.so" "$m/original.so"
fi
xcrun clang -dynamiclib -Wl,-install_name,@rpath/macbottle-winemetal.so -Wl,-rpath,@loader_path/ \
  -Wl,-rpath,@loader_path/../../ -Wl,-rpath,@loader_path/../../wine/aarch64-unix -Wl,-headerpad_max_install_names \
  "$work/bridge.o" "$w/ntdll.so" "$w/winemac.so" -framework CoreFoundation -framework Metal -framework MetalFX \
  -framework Foundation -framework CoreGraphics -framework QuartzCore -framework ColorSync -framework Cocoa \
  -framework IOKit -lsqlite3 "$m/original.so" -o "$m/winemetal.so"
install_name_tool -change @rpath/winemetal.so @loader_path/original.so "$m/winemetal.so"
codesign -s - --force "$m/winemetal.so"
otool -L "$m/winemetal.so" | grep '@loader_path/original.so'
windows=$lib/mullion/aarch64-windows
test "$(cd "$windows" && pwd -P)" = "$(pwd -P)/$windows"
test ! -L "$windows/d3d12core.dll"
cp "$core" "$windows/d3d12core.dll"
shasum -a 256 "$m/winemetal.so" "$windows/d3d12core.dll" | cut -d' ' -f1 > "$m/macbottle-icb-v3.sha256"
for version in v8 v7 v6 v5 v4 v3 v2; do
  marker="$(dirname "$core")/chunks-$version.sha256"
  if [ -f "$marker" ]; then
    cmp "$marker" "$(dirname "$core")/allocator.sha256"
    cp "$m/macbottle-icb-v3.sha256" "$m/macbottle-icb-chunks-$version.sha256"
    break
  fi
done
if [ -f "$(dirname "$core")/pacing.sha256" ]; then
  cmp "$(dirname "$core")/pacing.sha256" "$(dirname "$core")/allocator.sha256"
  cp "$m/macbottle-icb-v3.sha256" "$m/macbottle-pacing.sha256"
fi
if [ -f "$(dirname "$core")/p4.sha256" ]; then
  cp "$m/macbottle-icb-v3.sha256" "$m/macbottle-p4.sha256"
fi
