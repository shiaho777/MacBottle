set -eu
case "$#:${4:-}" in
  3:|4:--chunks|4:--chunks-uploads|4:--chunks-tuned|4:--chunks-sync|4:--chunks-baseline|4:--chunks-paced|4:--chunks-control|4:--chunks-buffers|4:--chunks-stages) ;;
  *)
    echo "Usage: bash $0 MetalSharp-Wine.app mullion-source new-output-directory [--chunks|--chunks-uploads|--chunks-tuned|--chunks-sync|--chunks-baseline|--chunks-paced|--chunks-control|--chunks-buffers|--chunks-stages]" >&2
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
  if [ "$4" = --chunks ] || [ "$4" = --chunks-uploads ] || [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then
    shasum -a 256 -c <<'HASHES'
32531800b14908a793b09e20a21689790616483545f93abe7336a2c4f2a83c64  src/d3d12/d3d12_pipeline_graphics.cpp
HASHES
    cp "$here/mullion-shader-cache.hpp" "$here/mullion-p4.hpp" src/d3d12/
    patch -s -F0 -p1 < "$here/mullion-p4.patch"
  fi
  if [ "$4" = --chunks-uploads ] || [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then
    shasum -a 256 -c <<'HASHES'
072459750636508f033387da1e5cd580318ec704730e9d8921e339d7213f699b  src/mullion/mullion_allocation.hpp
f2e02e27333ddf13b3c79f5e7343380403ca8e54aae65cd9ff45b04d3c0acb2b  src/mullion/mullion_buffer.hpp
5f9b27458efa121436d704823ab0a1b6891e31f184fe191ffaad7423bdf70e77  src/d3d12/d3d12_buffer.cpp
64952cb93e48ff974230866f23cec758417ea8dc373bf06b1fd472c24b1fdf8d  src/d3d12/d3d12_device.hpp
42ce6f648b4947771636781ff8fd43bc30e7ff758fe29f09edbcbd1e0b204d52  src/d3d12/d3d12_texture.cpp
HASHES
    cp "$here/mullion-upload-pool.hpp" src/d3d12/
    patch -s -F0 -p1 < "$here/mullion-uploads.patch"
    if [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then
      shasum -a 256 -c <<'HASHES'
8b6e44ac1db6cefb86e51996e0ad119fff43f148163b542cc05b3e40c265bcef  src/d3d12/d3d12_device.cpp
6421311a19e65dcdbe6b90aa1e0edaa5361ca3272f47284cd701d80b8130f52a  src/d3d12/d3d12_device.hpp
97be69a646a76976bc7724f18c3bfe60596cfd7b0f47b90ab04689048de14020  src/d3d12/d3d12_pipeline_graphics.cpp
4bccc711ac1714ec9f956aa1e26651cb32ce9b501522ce3a7d290904b2b1d29b  src/d3d12/d3d12_buffer.cpp
cdcbdaa3865422576eb0d45e3524247f0bc433b63a372bf762abc7ef0437da65  src/d3d12/d3d12_texture.cpp
HASHES
      cp "$here/mullion-recent-shaders.hpp" src/d3d12/
      patch -s -F0 -p1 < "$here/mullion-tuned.patch"
      if [ "$4" = --chunks-sync ]; then
        shasum -a 256 -c <<'HASHES'
2255c6fa46c9f3336cf8ba7b2a5e8924b7fca56e36776299a68cf8a2afba4c2a  src/d3d12/d3d12_command_queue.cpp
391ff34630c6f5247321cecf47afc7db6625ecbe5a7cbf3824bd1d3acd13d5c6  src/d3d12/d3d12_queue_watch.hpp
HASHES
        patch -s -F0 -p1 < "$here/mullion-sync.patch"
      fi
    fi
  fi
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
  if [ "$4" = --chunks ] || [ "$4" = --chunks-uploads ] || [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then
    cp allocator.sha256 p4.sha256
    if [ "$4" = --chunks-uploads ] || [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then cp allocator.sha256 uploads.sha256; fi
    if [ "$4" = --chunks-tuned ] || [ "$4" = --chunks-sync ]; then cp allocator.sha256 tuned.sha256; fi
    if [ "$4" = --chunks-sync ]; then cp allocator.sha256 sync.sha256; fi
  fi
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
