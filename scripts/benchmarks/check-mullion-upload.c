#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdio.h>
#include <stdlib.h>

static void check(HRESULT value) {
    if (FAILED(value)) {
        fprintf(stderr, "Upload test error 0x%08lx\n", (unsigned long)value);
        exit(81);
    }
}

enum { size = 1048576, iterations = 64 };

static ID3D12Resource *make(ID3D12Device *device, D3D12_HEAP_TYPE type) {
    ID3D12Resource *resource = NULL;
    D3D12_HEAP_PROPERTIES heap = {.Type = type};
    D3D12_RESOURCE_DESC desc = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = size, .Height = 1,
        .DepthOrArraySize = 1, .MipLevels = 1, .SampleDesc = {1, 0}, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    check(ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &desc,
        type == D3D12_HEAP_TYPE_UPLOAD ? D3D12_RESOURCE_STATE_GENERIC_READ : D3D12_RESOURCE_STATE_COPY_DEST,
        NULL, &IID_ID3D12Resource, (void **)&resource));
    return resource;
}

int main(void) {
    ID3D12Device *device = NULL;
    ID3D12CommandQueue *queue = NULL;
    ID3D12CommandAllocator *allocator = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    ID3D12Fence *fence = NULL;
    D3D12_COMMAND_QUEUE_DESC desc = {0};
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!event) return 82;
    check(D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, (void **)&device));
    check(ID3D12Device_CreateCommandQueue(device, &desc, &IID_ID3D12CommandQueue, (void **)&queue));
    check(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
        &IID_ID3D12CommandAllocator, (void **)&allocator));
    check(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator,
        NULL, &IID_ID3D12GraphicsCommandList, (void **)&list));
    check(ID3D12Device_CreateFence(device, 0, 0, &IID_ID3D12Fence, (void **)&fence));
    ID3D12Resource *dst = make(device, D3D12_HEAP_TYPE_READBACK);
    ID3D12Resource *other = make(device, D3D12_HEAP_TYPE_UPLOAD);
    D3D12_RANGE empty = {0, 0};
    for (int i = 1; i <= iterations; ++i) {
        if (i > 1) {
            check(ID3D12CommandAllocator_Reset(allocator));
            check(ID3D12GraphicsCommandList_Reset(list, allocator, NULL));
        }
        ID3D12Resource *src = make(device, D3D12_HEAP_TYPE_UPLOAD);
        if (ID3D12Resource_GetGPUVirtualAddress(src) == ID3D12Resource_GetGPUVirtualAddress(other))
            return 83;
        unsigned char *data = NULL;
        check(ID3D12Resource_Map(src, 0, NULL, (void **)&data));
        for (size_t n = 0; n < size; ++n)
            if (data[n] != 0) return 84;
        memset(data, i, size);
        ID3D12Resource_Unmap(src, 0, NULL);
        ID3D12GraphicsCommandList_CopyBufferRegion(list, dst, 0, src, 0, size);
        check(ID3D12GraphicsCommandList_Close(list));
        ID3D12CommandList *commands[] = {(ID3D12CommandList *)list};
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, commands);
        check(ID3D12CommandQueue_Signal(queue, fence, i));
        check(ID3D12Fence_SetEventOnCompletion(fence, i, event));
        if (WaitForSingleObject(event, 5000) != WAIT_OBJECT_0) return 85;
        check(ID3D12Resource_Map(dst, 0, NULL, (void **)&data));
        for (size_t n = 0; n < size; ++n)
            if (data[n] != i) return 86;
        ID3D12Resource_Unmap(dst, 0, &empty);
        ID3D12Resource_Release(src);
    }
    ID3D12Resource_Release(other);
    ID3D12Resource_Release(dst);
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    ID3D12Fence_Release(fence);
    ID3D12CommandQueue_Release(queue);
    ID3D12Device_Release(device);
    CloseHandle(event);
    printf("verified uploads=%d bytes=%d\n", iterations, size);
    return 0;
}
