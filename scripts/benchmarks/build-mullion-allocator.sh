set -eu
case "$#:${4:-}" in
  3:|4:--chunks|4:--chunks-paced|4:--chunks-control|4:--chunks-buffers|4:--chunks-stages) ;;
  *)
    echo "Usage: bash $0 MetalSharp-Wine.app mullion-source new-output-directory [--chunks|--chunks-paced|--chunks-control|--chunks-buffers|--chunks-stages]" >&2
    exit 2
    ;;
esac
app=$(cd "$1" && pwd -P)
src=$(cd "$2" && pwd -P)
here=$(cd "$(dirname "$0")" && pwd -P)
test "$(shasum -a 256 "$src/src/d3d12/d3d12_command_allocator.cpp" | cut -d' ' -f1)" = e99e4dc9d8b3ed2ecef330514dc8a5bc433e9a5be5af01b542598739a43294f5
test "$(shasum -a 256 "$src/src/d3d12/d3d12_device.hpp" | cut -d' ' -f1)" = 9e85754ba19fc68b7a668dbd09966e87e0a950de997c1d9c0cf8cc2960ebb6ac
command -v arm64ec-w64-mingw32-clang++
mkdir "$3"
cd "$3"
mkdir source
cp -cR "$src"/{include,libs,src,meson.build,meson.options,build-arm64ec.txt,version.h.in,tests} source/
cd source
cp "$here/mullion-icb-policy.h" src/d3d12/
patch -s -F0 -p1 < "$here/mullion-allocator.patch"
if [ "$#" = 4 ]; then
  shasum -a 256 -c <<'HASHES'
79331f69a11f97ad087f6507afa934378de6c4ba1f899e6f215a70cd10ad3059  src/d3d12/d3d12_command_queue.cpp
b371fb6fb88ee64b6c12503e64d9455bb0349feae13260090fbe6a22f819376c  src/mullion/mullion_context.hpp
cccf6ba72a31e6ee4f76ca3bc1b8cf0d3240d7bc5fa663c4367c349c3d2acc7b  src/d3d12/d3d12_command_list.cpp
7d53e179adb0aa0a2852ef681f4f97bc427008f8967239c3448a55ec731b713f  src/d3d12/d3d12_command_signature.cpp
108c8ef08494c2a2d991b981d9b4a49e3a236a9dea26365140379919153afdfe  src/d3d12/d3d12_command_allocator.hpp
HASHES
  shasum -a 256 -c <<'HASHES'
94595e8e3879aa8f818f4cd3dffd5d1b33a6d3f57655e3b3d61d04a761531e2c  src/d3d12/d3d12_texture.cpp
3084cf985bbbc8f54e6a8e9071ac5a8638242af32b3c351092a07683271a02fa  src/d3d12/d3d12_heap.cpp
f9839bc43f4090e433e3e4ce4696cf67bb466b19e1b6687687801783f91fca93  src/d3d12/d3d12_buffer.cpp
HASHES
  patch -s -F0 -p1 < "$here/mullion-buffer-trace.patch"
  if [ "$4" != --chunks-control ]; then
    patch -s -F0 -p1 < "$here/mullion-resources.patch"
  fi
  if [ "$4" = --chunks-stages ]; then
    patch -s -F0 -p1 < "$here/mullion-extents.patch"
  fi
  if [ "$4" = --chunks-buffers ]; then
    patch -s -F0 -p1 < "$here/mullion-buffer-storage.patch"
  fi
  if [ "$4" = --chunks-paced ]; then
    patch -s -F0 -p1 < "$here/mullion-pacing.patch"
  fi
  patch -s -F0 -p1 < "$here/mullion-chunks.patch"
  if [ "$4" = --chunks-stages ]; then
    patch -s -F0 -p1 < "$here/mullion-indices.patch"
  fi
  cp "$here/mullion-icb-chunks.hpp" "$here/mullion-icb-scan.hpp" src/d3d12/
fi
sed -i '' "/subdir('darwin')/d" src/airconv/meson.build
sed -i '' "/subdir('unix')/d" src/winemetal/meson.build
sed -i '' 's/if not fs.is_file/if not mullion_crossbuild and not fs.is_file/' meson.build
export PATH="$app/Contents/MacOS:$PATH"
export GIT_CEILING_DIRECTORIES="$(dirname "$PWD")"
meson setup --cross-file build-arm64ec.txt -Dwine_install_path="$app/Contents" --buildtype release --strip ../obj
cd ..
nice -n 15 ninja -j1 -C obj src/d3d12/d3d12core.dll.postproc
cp obj/src/d3d12/d3d12core.dll .
llvm-readobj --file-headers d3d12core.dll | grep 'Format: COFF-ARM64X'
shasum -a 256 d3d12core.dll > allocator.sha256
if [ "$#" = 4 ]; then
  cp allocator.sha256 chunks-v8.sha256
  if [ "$4" = --chunks-paced ]; then
    cp allocator.sha256 pacing.sha256
  fi
  if [ "$4" = --chunks-stages ]; then
    cp allocator.sha256 stages.sha256
  fi
  if [ "$4" = --chunks-control ]; then
    cp allocator.sha256 resource-control.sha256
  fi
fi
