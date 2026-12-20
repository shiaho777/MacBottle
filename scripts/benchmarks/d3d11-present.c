#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>

static LARGE_INTEGER intervals[32768];
static WCHAR outputPath[32768];

static unsigned long long cpuTime(void) {
    FILETIME creation, exitTime, kernel, user;
    if (!GetProcessTimes(GetCurrentProcess(), &creation, &exitTime, &kernel, &user)) return 0;
    return (((unsigned long long)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime)
        + (((unsigned long long)user.dwHighDateTime << 32) | user.dwLowDateTime);
}

#ifndef PROBE_SYNC_INTERVAL
#define PROBE_SYNC_INTERVAL 0
#endif

void entry(void) {
    HWND window = CreateWindowExW(0, L"STATIC", L"MacBottle frame pacing probe", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                                  25, 25, 480, 320, NULL, NULL, NULL, NULL);
    if (!window) ExitProcess(10);
    DXGI_SWAP_CHAIN_DESC desc = {0};
    desc.BufferCount = 2;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.OutputWindow = window;
    desc.SampleDesc.Count = 1;
    desc.Windowed = TRUE;
    IDXGISwapChain *swap = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    HRESULT status = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                                   D3D11_SDK_VERSION, &desc, &swap, &device, NULL, &context);
    if (FAILED(status)) ExitProcess(11);
    const GUID textureID = {0x6f15aaf2, 0xd208, 0x4e89, {0x9a,0xb4,0x48,0x95,0x35,0xd3,0x4f,0x9c}};
    ID3D11Texture2D *buffer = NULL;
    ID3D11RenderTargetView *view = NULL;
    if (FAILED(IDXGISwapChain_GetBuffer(swap, 0, &textureID, (void **)&buffer))) ExitProcess(12);
    if (FAILED(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view))) ExitProcess(13);
    ID3D11Texture2D_Release(buffer);

    LARGE_INTEGER frequency, start, last, now;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&start);
    last = start;
    unsigned count = 0;
    unsigned long long cpuStart = 0;
    for (;;) {
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT || !IsWindow(window)) ExitProcess(14);
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        float color[4] = {0.1f, 0.3f, 0.5f, 1.0f};
        ID3D11DeviceContext_ClearRenderTargetView(context, view, color);
#ifdef PROBE_INSERT_STALL
        if (cpuStart && (count == 50 || count == 150)) Sleep(85);
#endif
        if (IDXGISwapChain_Present(swap, PROBE_SYNC_INTERVAL, 0) != S_OK) ExitProcess(15);
        QueryPerformanceCounter(&now);
        if (cpuStart) {
            intervals[count++].QuadPart = now.QuadPart - last.QuadPart;
            if (now.QuadPart - start.QuadPart >= 4 * frequency.QuadPart || count == 32768) break;
        } else if (now.QuadPart - start.QuadPart >= frequency.QuadPart) {
            cpuStart = cpuTime();
            if (!cpuStart) ExitProcess(16);
            start = now;
        }
        last = now;
    }

    unsigned long long header[3] = {frequency.QuadPart, cpuTime() - cpuStart, count};
    DWORD length = GetModuleFileNameW(NULL, outputPath, 32768);
    if (length < 4 || length >= 32768) ExitProcess(17);
    lstrcpyW(outputPath + length - 4, L".bin");
    HANDLE output = CreateFileW(outputPath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD written;
    if (output == INVALID_HANDLE_VALUE || !WriteFile(output, header, sizeof(header), &written, NULL)
        || written != sizeof(header) || !WriteFile(output, intervals, count * sizeof(*intervals), &written, NULL)
        || written != count * sizeof(*intervals)) ExitProcess(18);
    CloseHandle(output);
    ExitProcess(0);
}
