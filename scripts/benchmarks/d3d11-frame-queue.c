#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdint.h>

enum { width = 960, height = 540, maximumFrames = 8192 };
static uint64_t intervals[maximumFrames];
static WCHAR outputPath[32768];

static uint64_t counter(void) {
    LARGE_INTEGER time;
    QueryPerformanceCounter(&time);
    return time.QuadPart;
}

static uint64_t cpuTime(void) {
    FILETIME created, exited, kernel, user;
    if (!GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user)) ExitProcess(20);
    return (((uint64_t)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime)
        + (((uint64_t)user.dwHighDateTime << 32) | user.dwLowDateTime);
}

static unsigned setting(const char *name, unsigned fallback, unsigned maximum) {
    char text[12];
    DWORD length = GetEnvironmentVariableA(name, text, sizeof(text));
    if (length == 0 || length >= sizeof(text)) return fallback;
    unsigned value = 0;
    for (DWORD i = 0; i < length; i++) {
        if (text[i] < '0' || text[i] > '9' || value > maximum) return fallback;
        value = value * 10 + text[i] - '0';
    }
    return value <= maximum ? value : fallback;
}

static ID3DBlob *compile(const char *source, unsigned size, const char *profile) {
    ID3DBlob *code = NULL, *error = NULL;
    if (FAILED(D3DCompile(source, size, NULL, NULL, NULL, "main", profile,
                          D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &error))) {
        DWORD written;
        if (error) WriteFile(GetStdHandle(STD_ERROR_HANDLE), ID3D10Blob_GetBufferPointer(error),
                             (DWORD)ID3D10Blob_GetBufferSize(error), &written, NULL);
        ExitProcess(21);
    }
    if (error) ID3D10Blob_Release(error);
    return code;
}

static void writeResults(const uint64_t *header, DWORD headerSize, unsigned count) {
    DWORD length = GetModuleFileNameW(NULL, outputPath, 32768);
    if (length < 4 || length >= 32768) ExitProcess(22);
    lstrcpyW(outputPath + length - 4, L".bin");
    HANDLE file = CreateFileW(outputPath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD written;
    DWORD frameBytes = count * sizeof(*intervals);
    if (file == INVALID_HANDLE_VALUE || !WriteFile(file, header, headerSize, &written, NULL) || written != headerSize
        || !WriteFile(file, intervals, frameBytes, &written, NULL) || written != frameBytes) ExitProcess(23);
    CloseHandle(file);
}

static void checkFirstDraw(ID3D11Device *device, ID3D11DeviceContext *context, ID3D11Texture2D *backBuffer) {
    D3D11_TEXTURE2D_DESC desc = {1, 1, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0},
                                D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0};
    ID3D11Texture2D *readback = NULL;
    if (FAILED(ID3D11Device_CreateTexture2D(device, &desc, NULL, &readback))) ExitProcess(24);
    D3D11_BOX pixel = {20, 20, 0, 21, 21, 1};
    ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)readback, 0, 0, 0, 0,
                                             (ID3D11Resource *)backBuffer, 0, &pixel);
    D3D11_MAPPED_SUBRESOURCE map;
    if (FAILED(ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &map))) {
        ExitProcess(25);
    }
    const unsigned char *rgba = map.pData;
    if (rgba[2] != 191 || rgba[3] != 255) ExitProcess(26);
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
    ID3D11Texture2D_Release(readback);
}

void entry(void) {
    HWND window = CreateWindowExW(0, L"STATIC", L"MacBottle frame queue probe", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                                  25, 25, width, height, NULL, NULL, NULL, NULL);
    if (!window) ExitProcess(10);
    DXGI_SWAP_CHAIN_DESC swapDesc = {0};
    swapDesc.BufferDesc.Width = width;
    swapDesc.BufferDesc.Height = height;
    swapDesc.BufferCount = 3;
    swapDesc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    swapDesc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    swapDesc.OutputWindow = window;
    swapDesc.SampleDesc.Count = 1;
    swapDesc.Windowed = TRUE;
    IDXGISwapChain *swap = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    if (FAILED(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                             D3D11_SDK_VERSION, &swapDesc, &swap, &device, NULL, &context))) {
        ExitProcess(11);
    }
    const GUID textureID = {0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}};
    ID3D11Texture2D *backBuffer = NULL;
    ID3D11RenderTargetView *view = NULL;
    if (FAILED(IDXGISwapChain_GetBuffer(swap, 0, &textureID, (void **)&backBuffer))
        || FAILED(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)backBuffer, NULL, &view))) {
        ExitProcess(12);
    }

    static const char vertexSource[] = "float4 main(uint i:SV_VertexID):SV_Position{"
        "float2 p=float2((i<<1u)&2u,i&2u);return float4(p*float2(2,-2)+float2(-1,1),0,1);}";
    static const char pixelSource[] = "cbuffer Scene:register(b0){uint iterations;float frame;float2 padding;};"
        "float4 main(float4 p:SV_Position):SV_Target{float x=(p.x+p.y)*0.001+frame*0.0001;"
        "[loop]for(uint i=0;i<iterations;++i)x=sin(x*1.703+float(i)*0.134)*0.499+0.5;"
        "return float4(x*0.7+0.25,frac(x+p.x*0.0001),0.75,1);}";
    ID3DBlob *vertexCode = compile(vertexSource, sizeof(vertexSource) - 1, "vs_5_0");
    ID3DBlob *pixelCode = compile(pixelSource, sizeof(pixelSource) - 1, "ps_5_0");
    ID3D11VertexShader *vertex = NULL;
    ID3D11PixelShader *pixel = NULL;
    if (FAILED(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vertexCode),
                                               ID3D10Blob_GetBufferSize(vertexCode), NULL, &vertex))
        || FAILED(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(pixelCode),
                                                  ID3D10Blob_GetBufferSize(pixelCode), NULL, &pixel))) ExitProcess(13);
    ID3D10Blob_Release(vertexCode);
    ID3D10Blob_Release(pixelCode);

    unsigned iterations = setting("MACBOTTLE_PROBE_GPU_ITERATIONS", 32, 4096);
    unsigned cpuMicros = setting("MACBOTTLE_PROBE_CPU_MICROS", 0, 10000);
    unsigned vsync = setting("MACBOTTLE_PROBE_VSYNC", 1, 1);
    unsigned seconds = setting("MACBOTTLE_PROBE_SECONDS", 4, 15);
    struct { uint32_t iterations; float frame; float padding[2]; } scene = {iterations, 0, {0, 0}};
    D3D11_BUFFER_DESC constantsDesc = {sizeof(scene), D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0};
    ID3D11Buffer *constants = NULL;
    if (FAILED(ID3D11Device_CreateBuffer(device, &constantsDesc, NULL, &constants))) ExitProcess(14);
    ID3D11DeviceContext_PSSetConstantBuffers(context, 0, 1, &constants);
    ID3D11DeviceContext_VSSetShader(context, vertex, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, pixel, NULL, 0);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    D3D11_VIEWPORT viewport = {0, 0, width, height, 0, 1};
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);

    LARGE_INTEGER frequency;
    if (!QueryPerformanceFrequency(&frequency)) ExitProcess(15);
    uint64_t cpuTicks = frequency.QuadPart * (uint64_t)cpuMicros / 1000000;
    uint64_t warmStart = counter(), start = 0, startCPU = 0, last = 0;
    unsigned count = 0;
    for (;;) {
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT || !IsWindow(window)) ExitProcess(16);
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        if (cpuTicks) {
            uint64_t endWork = counter() + cpuTicks;
            while (counter() < endWork) {}
        }
        scene.frame += 1;
        ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)constants, 0, NULL, &scene, 0, 0);
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
        ID3D11DeviceContext_Draw(context, 3, 0);
        if (scene.frame == 1) checkFirstDraw(device, context, backBuffer);
        if (IDXGISwapChain_Present(swap, vsync, 0) != S_OK) ExitProcess(17);
        uint64_t now = counter();
        if (start) {
            intervals[count++] = now - last;
            if (now - start >= seconds * (uint64_t)frequency.QuadPart || count == maximumFrames) break;
        } else if (now - warmStart >= (uint64_t)frequency.QuadPart) {
            start = now;
            startCPU = cpuTime();
        }
        last = now;
    }

    uint64_t header[] = {frequency.QuadPart, cpuTime() - startCPU, count, iterations, cpuMicros, vsync};
    writeResults(header, sizeof(header), count);
    ExitProcess(0);
}
