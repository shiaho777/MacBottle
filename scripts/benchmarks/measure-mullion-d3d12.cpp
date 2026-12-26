#include "d3d12_test.hpp"
#include <chrono>

static const char shader[] = R"(
struct Vertex { float4 p : SV_Position; nointerpolation uint value : VALUE; };
Vertex vs(uint id : SV_VertexID) {
  Vertex v;
  v.p = float4((float2(id % 256, id / 256) + 0.5) * float2(2, -2) / 256 + float2(-1, 1), 0, 1);
  v.value = id + 1;
  return v;
}
uint ps(Vertex v) : SV_Target { return v.value; }
)";

int main(int argc, char **argv) {
  Compiler compiler;
  if (!front_end(argc, argv, compiler))
    return 77;
  auto vs = compiler.compile(shader, "vs", "vs"), ps = compiler.compile(shader, "ps", "ps");
  if (vs.empty() || ps.empty())
    return 1;
  constexpr UINT side = 256, batch = 20000, total = 2 * batch;
  using Draw = D3D12_DRAW_INDEXED_ARGUMENTS;
  ComPtr<ID3D12Device> device;
  CHECK(make_device(nullptr, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&device)));
  auto root = root_signature(device.Get(), {});
  if (!root)
    return 1;
  constexpr auto format = DXGI_FORMAT_R32_UINT;
  D3D12_GRAPHICS_PIPELINE_STATE_DESC pipeline{};
  pipeline.pRootSignature = root.Get();
  pipeline.VS = bytecode(vs);
  pipeline.PS = bytecode(ps);
  pipeline.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
  pipeline.SampleMask = ~0u;
  pipeline.RasterizerState = {D3D12_FILL_MODE_SOLID, D3D12_CULL_MODE_NONE};
  pipeline.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_POINT;
  pipeline.NumRenderTargets = 1;
  pipeline.RTVFormats[0] = format;
  pipeline.SampleDesc = {1, 0};
  ComPtr<ID3D12PipelineState> pso;
  CHECK(device->CreateGraphicsPipelineState(&pipeline, IID_PPV_ARGS(&pso)));
  D3D12_HEAP_PROPERTIES heap{D3D12_HEAP_TYPE_DEFAULT};
  D3D12_RESOURCE_DESC desc{D3D12_RESOURCE_DIMENSION_TEXTURE2D, 0, side, side, 1, 1, format, {1, 0},
                           D3D12_TEXTURE_LAYOUT_UNKNOWN, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET};
  ComPtr<ID3D12Resource> target;
  CHECK(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_RENDER_TARGET,
                                        nullptr, IID_PPV_ARGS(&target)));
  ComPtr<ID3D12DescriptorHeap> views;
  D3D12_DESCRIPTOR_HEAP_DESC view{D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 1};
  CHECK(device->CreateDescriptorHeap(&view, IID_PPV_ARGS(&views)));
  auto rtv = views->GetCPUDescriptorHandleForHeapStart();
  device->CreateRenderTargetView(target.Get(), nullptr, rtv);
  D3D12_PLACED_SUBRESOURCE_FOOTPRINT layout;
  UINT64 bytes;
  device->GetCopyableFootprints(&desc, 0, 1, 0, &layout, nullptr, nullptr, &bytes);
  auto read = buffer(device.Get(), D3D12_HEAP_TYPE_READBACK, bytes, D3D12_RESOURCE_STATE_COPY_DEST);
  auto indices = buffer(device.Get(), D3D12_HEAP_TYPE_UPLOAD, total * sizeof(UINT), D3D12_RESOURCE_STATE_GENERIC_READ);
  auto args = buffer(device.Get(), D3D12_HEAP_TYPE_UPLOAD, total * sizeof(Draw), D3D12_RESOURCE_STATE_GENERIC_READ);
  if (!read || !indices || !args)
    return 1;
  UINT *ids;
  CHECK(indices->Map(0, nullptr, (void **)&ids));
  for (UINT i = 0; i < total; ++i)
    ids[i] = i;
  indices->Unmap(0, nullptr);
  D3D12_INDEX_BUFFER_VIEW ib{indices->GetGPUVirtualAddress(), total * sizeof(UINT), DXGI_FORMAT_R32_UINT};
  D3D12_INDIRECT_ARGUMENT_DESC op{D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED};
  D3D12_COMMAND_SIGNATURE_DESC signature{sizeof(Draw), 1, &op};
  ComPtr<ID3D12CommandSignature> sig;
  CHECK(device->CreateCommandSignature(&signature, nullptr, IID_PPV_ARGS(&sig)));
  ComPtr<ID3D12CommandQueue> queue;
  ComPtr<ID3D12CommandAllocator> alloc;
  ComPtr<ID3D12GraphicsCommandList> list;
  D3D12_COMMAND_QUEUE_DESC q{D3D12_COMMAND_LIST_TYPE_DIRECT};
  CHECK(device->CreateCommandQueue(&q, IID_PPV_ARGS(&queue)));
  CHECK(device->CreateCommandAllocator(q.Type, IID_PPV_ARGS(&alloc)));
  CHECK(device->CreateCommandList(0, q.Type, alloc.Get(), pso.Get(), IID_PPV_ARGS(&list)));
  CHECK(list->Close());
  D3D12_VIEWPORT viewport{0, 0, side, side, 0, 1};
  D3D12_RECT rect{0, 0, side, side};
  const float black[4] = {};
  for (UINT frame = 0; frame < 136; ++frame) {
    bool sparse = frame % 2;
    auto live = [=](UINT i) { return !sparse || (i + frame) % 127 == 0; };
    Draw *draws;
    CHECK(args->Map(0, nullptr, (void **)&draws));
    for (UINT i = 0; i < total; ++i)
      draws[i] = {UINT(live(i) || (i & 1)), UINT(live(i) || !(i & 1)), i, 0, 0};
    args->Unmap(0, nullptr);
    CHECK(forget(read.Get()));
    auto start = std::chrono::steady_clock::now();
    CHECK(alloc->Reset());
    CHECK(list->Reset(alloc.Get(), pso.Get()));
    list->ClearRenderTargetView(rtv, black, 0, nullptr);
    list->SetGraphicsRootSignature(root.Get());
    list->OMSetRenderTargets(1, &rtv, FALSE, nullptr);
    list->RSSetViewports(1, &viewport);
    list->RSSetScissorRects(1, &rect);
    list->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_POINTLIST);
    list->IASetIndexBuffer(&ib);
    for (UINT base = 0; base < total; base += batch)
      list->ExecuteIndirect(sig.Get(), batch, args.Get(), base * sizeof(Draw), nullptr, 0);
    transition(list.Get(), target.Get(), D3D12_RESOURCE_STATE_RENDER_TARGET, D3D12_RESOURCE_STATE_COPY_SOURCE);
    D3D12_TEXTURE_COPY_LOCATION src{target.Get(), D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
    D3D12_TEXTURE_COPY_LOCATION dst{read.Get(), D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
    dst.PlacedFootprint = layout;
    list->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
    transition(list.Get(), target.Get(), D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_RENDER_TARGET);
    CHECK(submit(device.Get(), queue.Get(), list.Get()));
    double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    const unsigned char *pixels;
    CHECK(read->Map(0, nullptr, (void **)&pixels));
    for (UINT i = 0; i < side * side; ++i) {
      UINT actual = ((const UINT *)(pixels + (i / side) * layout.Footprint.RowPitch))[i % side];
      UINT expected = i < total && live(i) ? i + 1 : 0;
      if (actual != expected) {
        fprintf(stderr, "frame=%u pixel=%u got=%u expected=%u\n", frame, i, actual, expected);
        return 2;
      }
    }
    read->Unmap(0, nullptr);
    printf("verified frame=%u sparse=%u ms=%.6f\n", frame, unsigned(sparse), ms);
  }
  return 0;
}
