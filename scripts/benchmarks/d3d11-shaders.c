#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdint.h>

enum { targetSize = 128, shadersPerFrame = 4, frameCount = 64, shaderCount = frameCount * shadersPerFrame };
static const GUID textureID = {0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}};
static ID3D11PixelShader *shaders[shaderCount];
static ID3DBlob *bytecode[shaderCount];
static unsigned char expected[shaderCount];
static uint64_t intervals[frameCount];
static WCHAR outputPath[32768];
static uint32_t firstExpected, firstActual;
static unsigned firstMiss, attempts, warmMisses;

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

static char *append(char *out, const char *text) {
    while (*text) *out++ = *text++;
    return out;
}

static char *hex(char *out, uint32_t value) {
    out = append(out, "0x");
    for (int shift = 28; shift >= 0; shift -= 4) *out++ = "0123456789abcdef"[(value >> shift) & 15];
    *out++ = 'u';
    return out;
}

static ID3DBlob *compile(const char *text, unsigned length, const char *target) {
    ID3DBlob *code = NULL, *error = NULL;
    if (FAILED(D3DCompile(text, length, NULL, NULL, NULL, "main", target,
                          D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &error))) {
        DWORD size;
        if (error) WriteFile(GetStdHandle(STD_ERROR_HANDLE), ID3D10Blob_GetBufferPointer(error),
                             (DWORD)ID3D10Blob_GetBufferSize(error), &size, NULL);
        ExitProcess(21);
    }
    if (error) ID3D10Blob_Release(error);
    return code;
}

static uint32_t seed(void) {
    char text[12];
    DWORD length = GetEnvironmentVariableA("MACBOTTLE_PROBE_SEED", text, sizeof(text));
    uint32_t value = 1;
    if (length > 0 && length < sizeof(text)) {
        value = 0;
        for (DWORD i = 0; i < length && text[i] >= '0' && text[i] <= '9'; i++) value = value * 10 + text[i] - '0';
    }
    return value;
}

static ID3DBlob *compilePixelShader(uint32_t variant, unsigned char *color) {
    const uint32_t offset = (variant * 1664525u + 1013904223u) ^ (variant >> 7);
    const uint32_t multiplier = (variant * 747796405u) | 1u;
    char source[352], *end = source;
    end = append(end, "float4 main(float4 p:SV_Position):SV_Target{uint x=(uint(p.x)*19u+uint(p.y)*37u+");
    end = hex(end, offset);
    end = append(end, ")*");
    end = hex(end, multiplier);
    end = append(end, ";x^=x>>15u;return float4(float((x&127u)+32u)/255.0,0,0,1);}");
    uint32_t value = (17u * 19u + 21u * 37u + offset) * multiplier;
    *color = ((value ^ (value >> 15)) & 127u) + 32u;
    return compile(source, (unsigned)(end - source), "ps_5_0");
}

static void pumpEvents(void) {
    MSG message;
    while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
        if (message.message == WM_QUIT) ExitProcess(22);
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

static int drawAndCheck(ID3D11DeviceContext *context, ID3D11RenderTargetView *view, ID3D11Texture2D *target,
                        ID3D11Texture2D *readback, ID3D11PixelShader *shader, unsigned char color) {
    const float black[] = {0, 0, 0, 1};
    ID3D11DeviceContext_ClearRenderTargetView(context, view, black);
    ID3D11DeviceContext_PSSetShader(context, shader, NULL, 0);
    ID3D11DeviceContext_Draw(context, 3, 0);
    D3D11_BOX pixel = {17, 21, 0, 18, 22, 1};
    ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)readback, 0, 0, 0, 0,
                                             (ID3D11Resource *)target, 0, &pixel);
    D3D11_MAPPED_SUBRESOURCE map;
    if (FAILED(ID3D11DeviceContext_Map(context, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &map))) {
        ExitProcess(23);
    }
    unsigned char *actual = map.pData;
    int match = actual[0] == color && actual[1] == 0 && actual[2] == 0 && actual[3] == 255;
    if (!match && !firstExpected) {
        firstMiss = attempts;
        firstExpected = ((uint32_t)color << 24) | 255;
        firstActual = ((uint32_t)actual[0] << 24) | ((uint32_t)actual[1] << 16)
                    | ((uint32_t)actual[2] << 8) | actual[3];
    }
    attempts++;
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)readback, 0);
    return match;
}

static void present(ID3D11DeviceContext *context, IDXGISwapChain *swap, ID3D11Texture2D *target,
                    ID3D11Texture2D *backBuffer) {
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)backBuffer, (ID3D11Resource *)target);
    if (FAILED(IDXGISwapChain_Present(swap, 1, 0))) ExitProcess(24);
}

static void report(const uint64_t *header, DWORD bytes) {
    DWORD length = GetModuleFileNameW(NULL, outputPath, 32768);
    if (length < 4 || length >= 32768) ExitProcess(25);
    lstrcpyW(outputPath + length - 4, L".bin");
    HANDLE file = CreateFileW(outputPath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD written;
    if (file == INVALID_HANDLE_VALUE || !WriteFile(file, header, bytes, &written, NULL) || written != bytes
        || !WriteFile(file, intervals, sizeof(intervals), &written, NULL) || written != sizeof(intervals)) {
        ExitProcess(26);
    }
    CloseHandle(file);
    if (firstExpected) {
        char message[144], *end = append(message, "pixel-mismatch draw=");
        end = hex(end, firstMiss);
        end = hex(append(end, " expected="), firstExpected);
        end = hex(append(end, " actual="), firstActual);
        end = hex(append(end, " warmup="), warmMisses);
        *end++ = '\n';
        WriteFile(GetStdHandle(STD_ERROR_HANDLE), message, (DWORD)(end - message), &written, NULL);
    }
}

void entry(void) {
    HWND window = CreateWindowExW(0, L"STATIC", L"MacBottle shader probe", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                                  25, 25, targetSize, targetSize, NULL, NULL, NULL, NULL);
    if (!window) ExitProcess(10);
    DXGI_SWAP_CHAIN_DESC swapDesc = {0};
    swapDesc.BufferDesc.Width = targetSize;
    swapDesc.BufferDesc.Height = targetSize;
    swapDesc.BufferCount = 2;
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
    ID3D11Texture2D *backBuffer = NULL, *target = NULL, *readback = NULL;
    ID3D11RenderTargetView *view = NULL;
    if (FAILED(IDXGISwapChain_GetBuffer(swap, 0, &textureID, (void **)&backBuffer))) ExitProcess(12);
    D3D11_TEXTURE2D_DESC desc;
    ID3D11Texture2D_GetDesc(backBuffer, &desc);
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    desc.MiscFlags = 0;
    if (FAILED(ID3D11Device_CreateTexture2D(device, &desc, NULL, &target))
        || FAILED(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view))) ExitProcess(13);
    desc.Width = 1;
    desc.Height = 1;
    desc.BindFlags = 0;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (FAILED(ID3D11Device_CreateTexture2D(device, &desc, NULL, &readback))) ExitProcess(14);

    static const char vertexSource[] = "float4 main(uint i:SV_VertexID):SV_Position{"
        "float2 p=float2((i<<1u)&2u,i&2u);return float4(p*float2(2,-2)+float2(-1,1),0,1);}";
    ID3DBlob *vertexBytecode = compile(vertexSource, sizeof(vertexSource) - 1, "vs_5_0");
    ID3D11VertexShader *vertex = NULL;
    if (FAILED(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(vertexBytecode),
                                               ID3D10Blob_GetBufferSize(vertexBytecode), NULL, &vertex))) ExitProcess(15);
    ID3D10Blob_Release(vertexBytecode);
    ID3D11DeviceContext_VSSetShader(context, vertex, NULL, 0);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    D3D11_VIEWPORT viewport = {0, 0, targetSize, targetSize, 0, 1};
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);

    uint32_t variant = seed() * (shaderCount + 1);
    for (unsigned i = 0; i < shaderCount; i++) bytecode[i] = compilePixelShader(variant + i, &expected[i]);
    unsigned char warmColor;
    ID3DBlob *warmCode = compilePixelShader(variant + shaderCount, &warmColor);
    ID3D11PixelShader *warm = NULL;
    if (FAILED(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(warmCode),
                                              ID3D10Blob_GetBufferSize(warmCode), NULL, &warm))) ExitProcess(16);
    ID3D10Blob_Release(warmCode);

    LARGE_INTEGER frequency;
    if (!QueryPerformanceFrequency(&frequency)) ExitProcess(17);
    uint64_t createStart = counter(), startCPU = cpuTime();
    for (unsigned i = 0; i < shaderCount; i++) {
        if (FAILED(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(bytecode[i]),
                                                  ID3D10Blob_GetBufferSize(bytecode[i]), NULL, &shaders[i]))) {
            ExitProcess(18);
        }
        ID3D10Blob_Release(bytecode[i]);
    }
    uint64_t createTime = counter() - createStart;
    for (unsigned i = 0; i < 24; i++) {
        pumpEvents();
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
        warmMisses += !drawAndCheck(context, view, target, readback, warm, warmColor);
        present(context, swap, target, backBuffer);
    }

    unsigned missed = 0, failedFrames = 0;
    uint64_t last = counter(), renderCPU = cpuTime();
    for (unsigned frame = 0; frame < frameCount; frame++) {
        pumpEvents();
        int complete = 1;
        for (unsigned i = frame * shadersPerFrame; i < (frame + 1) * shadersPerFrame; i++) {
            ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
            if (!drawAndCheck(context, view, target, readback, shaders[i], expected[i])) {
                missed++;
                complete = 0;
            }
        }
        failedFrames += !complete;
        present(context, swap, target, backBuffer);
        uint64_t now = counter();
        intervals[frame] = now - last;
        last = now;
    }

    uint64_t endCPU = cpuTime();
    uint64_t header[] = {frequency.QuadPart, createTime, endCPU - startCPU, endCPU - renderCPU,
                         frameCount, shaderCount, missed, failedFrames};
    report(header, sizeof(header));
    Sleep(250);
    ExitProcess(missed || failedFrames || warmMisses ? 27 : 0);
}
