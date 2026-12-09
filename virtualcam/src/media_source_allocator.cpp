#include "localcamera/media_source.h"

#include "localcamera/media_stream.h"

namespace localcamera {

HRESULT MediaSource::SetDefaultAllocator(DWORD outputStreamId,
                                         IUnknown* allocator) {
  if (allocator == nullptr) {
    return E_POINTER;
  }
  if (outputStreamId != 0) {
    return MF_E_INVALIDSTREAMNUMBER;
  }

  IMFVideoSampleAllocator* videoAllocator = nullptr;
  HRESULT hr = allocator->QueryInterface(IID_PPV_ARGS(&videoAllocator));
  if (FAILED(hr)) {
    return hr;
  }
  {
    std::lock_guard lock(mutex_);
    hr = CheckActive();
    if (SUCCEEDED(hr)) {
      hr = stream_->SetSampleAllocator(videoAllocator);
    }
  }
  videoAllocator->Release();
  return hr;
}

HRESULT MediaSource::GetAllocatorUsage(DWORD outputStreamId,
                                       DWORD* inputStreamId,
                                       MFSampleAllocatorUsage* usage) {
  if (inputStreamId == nullptr || usage == nullptr) {
    return E_POINTER;
  }
  if (outputStreamId != 0) {
    return MF_E_INVALIDSTREAMNUMBER;
  }

  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (FAILED(hr)) {
    return hr;
  }
  *inputStreamId = outputStreamId;
  *usage = MFSampleAllocatorUsage_UsesProvidedAllocator;
  return S_OK;
}

}  // namespace localcamera
