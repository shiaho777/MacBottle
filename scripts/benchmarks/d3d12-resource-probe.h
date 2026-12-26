#include <dxgi1_4.h>

static void resourceProbe(ID3D12Device *device, ID3D12CommandQueue *queue, IDXGISwapChain *swap,
                          D3D12_CPU_DESCRIPTOR_HANDLE rtv) {
    IDXGISwapChain3 *chain = NULL;
    check(IDXGISwapChain_QueryInterface(swap, &IID_IDXGISwapChain3, (void **)&chain), "chain3");
    ID3D12CommandAllocator *allocator = NULL;
    ID3D12GraphicsCommandList *list = NULL;
    ID3D12Fence *fence = NULL;
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    check(ID3D12Device_CreateFence(device, 0, 0, &IID_ID3D12Fence, (void **)&fence), "fence");
    check(ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
          &IID_ID3D12CommandAllocator, (void **)&allocator), "allocator");
    check(ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator,
          NULL, &IID_ID3D12GraphicsCommandList, (void **)&list), "list");
    D3D12_HEAP_PROPERTIES local = {.Type = D3D12_HEAP_TYPE_DEFAULT};
    D3D12_RESOURCE_DESC texture = {.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D, .Width = 2048, .Height = 2048,
        .DepthOrArraySize = 1, .MipLevels = 1, .Format = DXGI_FORMAT_R8G8B8A8_UNORM, .SampleDesc = {1, 0},
        .Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET};
    ID3D12Resource *old[16], *upload = NULL, *resident = NULL, *readback = NULL;
    ID3D12Heap *heap = NULL, *small = NULL;
    D3D12_HEAP_DESC desc = {.SizeInBytes = 128 << 20, .Properties = local, .Flags = D3D12_HEAP_FLAG_ALLOW_ONLY_RT_DS_TEXTURES};
    D3D12_RESOURCE_DESC buffer = {.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER, .Width = 128 << 20, .Height = 1,
        .DepthOrArraySize = 1, .MipLevels = 1, .SampleDesc = {1, 0}, .Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    D3D12_HEAP_PROPERTIES shared = {.Type = D3D12_HEAP_TYPE_UPLOAD};
    LARGE_INTEGER frequency, start, end;
    QueryPerformanceFrequency(&frequency);
    for (int i = 0; i <= 256; i++) {
        ID3D12Resource *back = NULL, *placed = NULL, *slice = NULL;
        if (i == 1) {
            for (int j = 0; j < 16; j++)
                ID3D12Resource_Release(old[j]);
            Sleep(325);
            check(ID3D12Device_CreateHeap(device, &desc, &IID_ID3D12Heap, (void **)&heap), "heap");
            check(ID3D12Device_CreateCommittedResource(device, &shared, 0, &buffer, D3D12_RESOURCE_STATE_GENERIC_READ,
                  NULL, &IID_ID3D12Resource, (void **)&upload), "upload");
            void *mapped = NULL;
            check(ID3D12Resource_Map(upload, 0, NULL, &mapped), "upload-map");
            memset(mapped, 1, buffer.Width);
            ID3D12Resource_Unmap(upload, 0, NULL);
            buffer.Width = 16 << 20;
            D3D12_HEAP_PROPERTIES read = {.Type = D3D12_HEAP_TYPE_READBACK};
            check(ID3D12Device_CreateCommittedResource(device, &local, 0, &buffer, D3D12_RESOURCE_STATE_COPY_DEST,
                  NULL, &IID_ID3D12Resource, (void **)&resident), "resident");
            buffer.Width = 32 << 20;
            check(ID3D12Device_CreateCommittedResource(device, &read, 0, &buffer, D3D12_RESOURCE_STATE_COPY_DEST,
                  NULL, &IID_ID3D12Resource, (void **)&readback), "readback");
            desc.SizeInBytes = 4 << 20;
            desc.Properties = shared;
            desc.Flags = D3D12_HEAP_FLAG_ALLOW_ONLY_BUFFERS;
            buffer.Width = 65536;
            check(ID3D12Device_CreateHeap(device, &desc, &IID_ID3D12Heap, (void **)&small), "small-heap");
        }
        if (i == 17)
            QueryPerformanceCounter(&start);
        if (i) {
            check(ID3D12CommandAllocator_Reset(allocator), "reset");
            check(ID3D12GraphicsCommandList_Reset(list, allocator, NULL), "list-reset");
            check(ID3D12Device_CreatePlacedResource(device, heap, (i % 4) * (32 << 20), &texture,
                  D3D12_RESOURCE_STATE_RENDER_TARGET, NULL, &IID_ID3D12Resource, (void **)&placed), "placed");
            check(ID3D12Device_CreatePlacedResource(device, small, (i % 64) * 65536, &buffer,
                  D3D12_RESOURCE_STATE_GENERIC_READ, NULL, &IID_ID3D12Resource, (void **)&slice), "slice");
            check(IDXGISwapChain_GetBuffer(swap, IDXGISwapChain3_GetCurrentBackBufferIndex(chain),
                  &IID_ID3D12Resource, (void **)&back), "back");
        }
        if (i == 1) {
            ID3D12GraphicsCommandList_CopyBufferRegion(list, resident, 0, upload, 112 << 20, 16 << 20);
            D3D12_RESOURCE_BARRIER ready = {
                .Transition = {resident, 0, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_COPY_SOURCE}};
            ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &ready);
        }
        if (i == 1 || i == 16)
            ID3D12GraphicsCommandList_CopyBufferRegion(list, readback, i == 1 ? 0 : 16 << 20, resident, 0, 16 << 20);
        for (int j = 0; j < (i ? 1 : 16); j++) {
            if (!i)
                check(ID3D12Device_CreateCommittedResource(device, &local, 0, &texture, D3D12_RESOURCE_STATE_RENDER_TARGET,
                      NULL, &IID_ID3D12Resource, (void **)&old[j]), "texture");
            ID3D12Device_CreateRenderTargetView(device, i ? placed : old[j], NULL, rtv);
            ID3D12GraphicsCommandList_ClearRenderTargetView(list, rtv, color, 0, NULL);
        }
        if (i) {
            D3D12_RESOURCE_BARRIER barriers[2] = {
                {.Transition = {placed, 0, D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_SOURCE}},
                {.Transition = {back, 0, D3D12_RESOURCE_STATE_PRESENT, D3D12_RESOURCE_STATE_COPY_DEST}}};
            ID3D12GraphicsCommandList_ResourceBarrier(list, 2, barriers);
            D3D12_TEXTURE_COPY_LOCATION dst = {.pResource = back}, src = {.pResource = placed};
            D3D12_BOX box = {0, 0, 0, 160, 90, 1};
            ID3D12GraphicsCommandList_CopyTextureRegion(list, &dst, 0, 0, 0, &src, &box);
            barriers[1].Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
            barriers[1].Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
            ID3D12GraphicsCommandList_ResourceBarrier(list, 1, barriers + 1);
        }
        check(ID3D12GraphicsCommandList_Close(list), "close");
        ID3D12CommandList *commands[] = {(ID3D12CommandList *)list};
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, commands);
        if (i && IDXGISwapChain_Present(swap, 0, 0) != S_OK)
            exit(84);
        check(ID3D12CommandQueue_Signal(queue, fence, i + 1), "signal");
        check(ID3D12Fence_SetEventOnCompletion(fence, i + 1, event), "completion");
        if (WaitForSingleObject(event, 10000) != WAIT_OBJECT_0)
            exit(83);
        if (i == 1 || i == 16) {
            size_t offset = i == 1 ? 0 : 16 << 20;
            D3D12_RANGE range = {offset, offset + (16 << 20)};
            void *mapped = NULL;
            check(ID3D12Resource_Map(readback, 0, &range, &mapped), "verify-buffer");
            for (size_t byte = range.Begin; byte < range.End; byte++)
                if (((unsigned char *)mapped)[byte] != 1)
                    exit(82);
            ID3D12Resource_Unmap(readback, 0, NULL);
            fprintf(stderr, "resource verified frame=%d bytes=16777216\n", i);
            if (i == 1)
                ID3D12Resource_Release(upload);
        }
        if (i) {
            ID3D12Resource_Release(back);
            ID3D12Resource_Release(placed);
            ID3D12Resource_Release(slice);
        }
    }
    QueryPerformanceCounter(&end);
    fprintf(stderr, "resource frames=240 fps=%.3f\n", 240.0 * frequency.QuadPart / (end.QuadPart - start.QuadPart));
    ID3D12Resource_Release(resident);
    ID3D12Resource_Release(readback);
    ID3D12Heap_Release(heap);
    ID3D12Heap_Release(small);
    ID3D12GraphicsCommandList_Release(list);
    ID3D12CommandAllocator_Release(allocator);
    ID3D12Fence_Release(fence);
    CloseHandle(event);
    IDXGISwapChain3_Release(chain);
}
