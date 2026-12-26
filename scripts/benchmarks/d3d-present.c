#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <dxgi.h>
#include <stdio.h>
#include <stdlib.h>
#ifdef PROBE_RPCSS
#include <objbase.h>
#include <winsvc.h>
#endif
#ifdef PROBE_D3D12
#include <d3d12.h>
#else
#include <d3d11.h>
#endif

static void check(HRESULT result, const char *stage) {
    if (FAILED(result)) {
        fprintf(stderr, "stage=%s HRESULT=0x%08lx\n", stage, (unsigned long)result);
        exit(81);
    }
}

static void verify(const unsigned char *bytes) {
    if (!bytes || bytes[0] != 255 || bytes[1] != 0 || bytes[2] != 0 || bytes[3] != 255) {
        fprintf(stderr, "stage=pixel\n");
        exit(82);
    }
}

static void module(const char *name) {
    char path[1024];
    HMODULE handle = GetModuleHandleA(name);
    if (handle && GetModuleFileNameA(handle, path, sizeof(path)) > 0) {
        path[sizeof(path) - 1] = 0;
        fprintf(stderr, "module=%s path=%s\n", name, path);
    }
}

static const float color[4] = {1, 0, 0, 1};

#ifdef PROBE_D3D12
#ifdef PROBE_RESOURCES
#include "d3d12-resource-probe.h"
#endif
static IDXGISwapChain *draw(DXGI_SWAP_CHAIN_DESC *desc) {
    ID3D12Device *device = NULL;
    HRESULT hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device);
    module("d3d12.dll");
    module("d3d12core.dll");
    check(hr, "device");
    ID3D12CommandQueue *queue = NULL;
    D3D12_COMMAND_QUEUE_DESC q = {0};
    check(ID3D12Device_CreateCommandQueue(device, &q, &IID_ID3D12CommandQueue, (void **)&queue), "queue");
    IDXGIFactory *factory = NULL;
    check(CreateDXGIFactory(&IID_IDXGIFactory, (void **)&factory), "factory");
    IDXGISwapChain *swap = NULL;
    fprintf(stderr, "stage=swapchain\n");
    check(IDXGIFactory_CreateSwapChain(factory, (IUnknown *)queue, desc, &swap), "swapchain");
    ID3D12Resource *image = NULL;
    check(IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D12Resource, (void **)&image), "buffer");
    D3D12_DESCRIPTOR_HEAP_DESC view = {D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1, 0, 0};
    ID3D12DescriptorHeap *heap = NULL;
    check(ID3D12Device_CreateDescriptorHeap(device, &view, &IID_ID3D12DescriptorHeap, (void **)&heap), "heap");
    D3D12_CPU_DESCRIPTOR_HANDLE handle = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(heap);
#ifdef PROBE_RESOURCES
    resourceProbe(device, queue, swap, handle);
#endif
    ID3D12Device_CreateRenderTargetView(device, image, NULL, handle);
    D3D12_HEAP_PROPERTIES properties = {.Type = D3D12_HEAP_TYPE_READBACK};
    D3D12_RESOURCE_DESC buffer = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = 256, .Height = 1,
        .DepthOrArraySize = 1, .MipLevels = 1, .SampleDesc = {1, 0}, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    ID3D12Resource *readback = NULL;
    check(ID3D12Device_CreateCommittedResource(device, &properties, 0, &buffer, D3D12_RESOURCE_STATE_COPY_DEST,
          NULL, &IID_ID3D12Resource, (void **)&readback), "readback");
    ID3D12CommandAllocator *allocator = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    check(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
          &IID_ID3D12CommandAllocator, (void **)&allocator), "allocator");
    check(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator,
          NULL, &IID_ID3D12GraphicsCommandList, (void **)&list), "commands");
    D3D12_RESOURCE_BARRIER barrier = {.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION};
    barrier.Transition.pResource = image;
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
    ID3D12GraphicsCommandList_ClearRenderTargetView(list, handle, color, 0, NULL);
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
    D3D12_TEXTURE_COPY_LOCATION src = {.pResource = image, .Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
    D3D12_TEXTURE_COPY_LOCATION dst = {.pResource = readback, .Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
    dst.PlacedFootprint.Footprint = (D3D12_SUBRESOURCE_FOOTPRINT){DXGI_FORMAT_R8G8B8A8_UNORM, 1, 1, 1, 256};
    D3D12_BOX pixel = {0, 0, 0, 1, 1, 1};
    ID3D12GraphicsCommandList_CopyTextureRegion(list, &dst, 0, 0, 0, &src, &pixel);
    barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
    barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
    ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
    check(ID3D12GraphicsCommandList_Close(list), "close");
    ID3D12CommandList *commands[] = {(ID3D12CommandList *)list};
    ID3D12CommandQueue_ExecuteCommandLists(queue, 1, commands);
    ID3D12Fence *fence = NULL;
    check(ID3D12Device_CreateFence(device, 0, 0, &IID_ID3D12Fence, (void **)&fence), "fence");
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!event) {
        fprintf(stderr, "stage=event error=%lu\n", GetLastError());
        exit(83);
    }
    check(ID3D12CommandQueue_Signal(queue, fence, 1), "signal");
    check(ID3D12Fence_SetEventOnCompletion(fence, 1, event), "completion");
    if (WaitForSingleObject(event, 10000) != WAIT_OBJECT_0) {
        fprintf(stderr, "stage=gpu-wait\n");
        exit(83);
    }
    CloseHandle(event);
    void *data = NULL;
    D3D12_RANGE range = {0, 4};
    check(ID3D12Resource_Map(readback, 0, &range, &data), "map");
    fprintf(stderr, "stage=pixel\n");
    verify(data);
    ID3D12Resource_Unmap(readback, 0, NULL);
    ID3D12Fence_Release(fence);
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    ID3D12Resource_Release(readback);
    ID3D12DescriptorHeap_Release(heap);
    ID3D12Resource_Release(image);
    IDXGIFactory_Release(factory);
    ID3D12CommandQueue_Release(queue);
    ID3D12Device_Release(device);
    return swap;
}
#else
static IDXGISwapChain *draw(DXGI_SWAP_CHAIN_DESC *desc) {
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *ctx = NULL;
    IDXGISwapChain *swap = NULL;
    HRESULT hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION,
                                   &device, NULL, &ctx);
    module("d3d11.dll");
    check(hr, "device");
    IDXGIFactory *factory = NULL;
    check(CreateDXGIFactory(&IID_IDXGIFactory, (void **)&factory), "factory");
    fprintf(stderr, "stage=swapchain\n");
    check(IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, desc, &swap), "swapchain");
    ID3D11Texture2D *image = NULL, *readback = NULL;
    check(IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&image), "buffer");
    ID3D11RenderTargetView *view = NULL;
    check(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)image, NULL, &view), "rtv");
    ID3D11DeviceContext_ClearRenderTargetView(ctx, view, color);
    D3D11_TEXTURE2D_DESC staging = {1, 1, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0},
                                    D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0};
    check(ID3D11Device_CreateTexture2D(device, &staging, NULL, &readback), "readback");
    D3D11_BOX pixel = {0, 0, 0, 1, 1, 1};
    ID3D11DeviceContext_CopySubresourceRegion(ctx, (ID3D11Resource *)readback, 0, 0, 0, 0,
                                            (ID3D11Resource *)image, 0, &pixel);
    D3D11_MAPPED_SUBRESOURCE map = {0};
    check(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)readback, 0, D3D11_MAP_READ, 0, &map), "map");
    fprintf(stderr, "stage=pixel\n");
    verify(map.pData);
    ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)readback, 0);
    ID3D11Texture2D_Release(readback);
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(image);
    ID3D11DeviceContext_ClearState(ctx);
    ID3D11DeviceContext_Flush(ctx);
    ID3D11DeviceContext_Release(ctx);
    IDXGIFactory_Release(factory);
    ID3D11Device_Release(device);
    return swap;
}
#endif

#ifdef PROBE_RPCSS
static void verifyRpcss(void) {
    check(CoInitializeEx(NULL, COINIT_MULTITHREADED), "com");
    IRunningObjectTable *rot = NULL;
    IEnumMoniker *items = NULL;
    check(GetRunningObjectTable(0, &rot), "rot");
    check(IRunningObjectTable_EnumRunning(rot, &items), "enum");
    IEnumMoniker_Release(items);
    IRunningObjectTable_Release(rot);
    SC_HANDLE manager = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT);
    SC_HANDLE rpc = manager ? OpenServiceW(manager, L"RpcSs", SERVICE_QUERY_STATUS) : NULL;
    SERVICE_STATUS status = {0};
    if (!rpc || !QueryServiceStatus(rpc, &status) || status.dwCurrentState != SERVICE_RUNNING) {
        fprintf(stderr, "stage=rpcss state=%lu error=%lu\n", status.dwCurrentState, GetLastError());
        exit(85);
    }
    CloseServiceHandle(rpc);
    CloseServiceHandle(manager);
    CoUninitialize();
    fprintf(stderr, "stage=rpcss running=1\n");
}
#endif

int main(void) {
    module("libarm64ecfex.dll");
    module("libwow64fex.dll");
    fprintf(stderr, "stage=window\n");
    HWND window = CreateWindowExW(0, L"STATIC", L"MacBottle", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                                  CW_USEDEFAULT, CW_USEDEFAULT, 320, 200, NULL, NULL, NULL, NULL);
    if (!window) {
        fprintf(stderr, "stage=window error=%lu\n", GetLastError());
        return 80;
    }
    DXGI_SWAP_CHAIN_DESC desc = {0};
    desc.BufferDesc.Width = 160;
    desc.BufferDesc.Height = 90;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    fprintf(stderr, "stage=device\n");
    IDXGISwapChain *swap = draw(&desc);
    module("dxgi.dll");
    fprintf(stderr, "stage=present\n");
    HRESULT result = IDXGISwapChain_Present(swap, 1, 0);
    if (result != S_OK) {
        fprintf(stderr, "stage=present HRESULT=0x%08lx\n", (unsigned long)result);
        return 84;
    }
    fprintf(stderr, "stage=presented pixel=ff0000ff\n");
    IDXGISwapChain_Release(swap);
    DestroyWindow(window);
#ifdef PROBE_RPCSS
    verifyRpcss();
#endif
    return 0;
}
