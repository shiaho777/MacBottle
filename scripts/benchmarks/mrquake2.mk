CFLAGS=-DNDEBUG -fms-extensions -Isrc -O2 -w -D_CRT_SECURE_NO_WARNINGS
CXXFLAGS=$(CFLAGS) -std=c++20 -DMRQ2_RENDERER_DLL_D3D12 -D_WINDOWS -D_USRDLL -msse4.1
CFILES=$(shell cat MrQuake2.txt)
CPPS=$(shell cat RendererD3D12.txt)
all: bin/MrQuake2.exe bin/RendererD3D12.dll
bin/MrQuake2.exe: $(CFILES:.c=.o)
	x86_64-w64-mingw32-clang -static -mwindows $^ -o $@ -lwinmm -ldsound -lws2_32 -ldxguid -lgdi32 -lole32 -ldinput8
bin/RendererD3D12.dll: $(CPPS:.cpp=.o)
	x86_64-w64-mingw32-clang++ -shared -static $^ -o $@ -ld3d12 -ldxgi -ldxguid -ld3dcompiler_47 -lgdi32 -luser32 -lole32
%.o: %.c
	x86_64-w64-mingw32-clang -std=gnu17 $(CFLAGS) -c $< -o $@
%.o: %.cpp
	x86_64-w64-mingw32-clang++ $(CXXFLAGS) -c $< -o $@
