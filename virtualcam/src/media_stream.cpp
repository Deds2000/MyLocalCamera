#include "localcamera/media_stream.h"

#include "localcamera/media_source.h"
#include "localcamera/module_state.h"

namespace localcamera {

MediaStream::MediaStream(MediaSource* owner,
                         IMFStreamDescriptor* descriptor) noexcept
    : owner_(owner), descriptor_(descriptor) {
  if (descriptor_ != nullptr) {
    descriptor_->AddRef();
  }
  g_liveObjects.fetch_add(1, std::memory_order_relaxed);
}

MediaStream::~MediaStream() {
  Shutdown();
  if (allocator_ != nullptr) {
    allocator_->Release();
  }
  if (descriptor_ != nullptr) {
    descriptor_->Release();
  }
  if (events_ != nullptr) {
    events_->Release();
  }
  g_liveObjects.fetch_sub(1, std::memory_order_relaxed);
}

HRESULT MediaStream::Create(MediaSource* owner,
                            IMFStreamDescriptor* descriptor,
                            MediaStream** stream) noexcept {
  if (owner == nullptr || descriptor == nullptr || stream == nullptr) {
    return E_POINTER;
  }
  *stream = nullptr;
  auto* result = new (std::nothrow) MediaStream(owner, descriptor);
  if (result == nullptr) {
    return E_OUTOFMEMORY;
  }
  HRESULT hr = result->Initialize();
  if (FAILED(hr)) {
    result->Release();
    return hr;
  }
  *stream = result;
  return S_OK;
}

HRESULT MediaStream::Initialize() noexcept {
  return MFCreateEventQueue(&events_);
}

void MediaStream::DetachOwner() noexcept {
  std::lock_guard lock(mutex_);
  owner_ = nullptr;
}

HRESULT MediaStream::QueryInterface(REFIID iid, void** object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  if (iid == IID_IUnknown || iid == __uuidof(IMFMediaEventGenerator) ||
      iid == __uuidof(IMFMediaStream) || iid == __uuidof(IMFMediaStream2)) {
    *object = static_cast<IMFMediaStream2*>(this);
  } else {
    return E_NOINTERFACE;
  }
  AddRef();
  return S_OK;
}

ULONG MediaStream::AddRef() {
  return references_.fetch_add(1, std::memory_order_relaxed) + 1;
}

ULONG MediaStream::Release() {
  const ULONG remaining =
      references_.fetch_sub(1, std::memory_order_acq_rel) - 1;
  if (remaining == 0) {
    delete this;
  }
  return remaining;
}

HRESULT MediaStream::GetEvent(DWORD flags, IMFMediaEvent** event) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->GetEvent(flags, event);
}

HRESULT MediaStream::BeginGetEvent(IMFAsyncCallback* callback,
                                   IUnknown* state) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->BeginGetEvent(callback, state);
}

HRESULT MediaStream::EndGetEvent(IMFAsyncResult* result,
                                 IMFMediaEvent** event) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->EndGetEvent(result, event);
}

HRESULT MediaStream::QueueEvent(MediaEventType type, REFGUID extendedType,
                                HRESULT status, const PROPVARIANT* value) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->QueueEventParamVar(type, extendedType, status, value);
}

HRESULT MediaStream::GetMediaSource(IMFMediaSource** source) {
  if (source == nullptr) {
    return E_POINTER;
  }
  *source = nullptr;
  std::lock_guard lock(mutex_);
  if (shutdown_ || owner_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return owner_->QueryInterface(IID_PPV_ARGS(source));
}

HRESULT MediaStream::GetStreamDescriptor(
    IMFStreamDescriptor** descriptor) {
  if (descriptor == nullptr) {
    return E_POINTER;
  }
  *descriptor = nullptr;
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return MF_E_SHUTDOWN;
  }
  descriptor_->AddRef();
  *descriptor = descriptor_;
  return S_OK;
}

HRESULT MediaStream::RequestSample(IUnknown* token) {
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return MF_E_SHUTDOWN;
  }
  if (state_ != MF_STREAM_STATE_RUNNING) {
    return MF_E_INVALIDREQUEST;
  }

  IMFMediaBuffer* buffer = nullptr;
  IMF2DBuffer2* buffer2D = nullptr;
  IMFSample* sample = nullptr;
  DWORD frameBufferLength = static_cast<DWORD>(kFrameBytes);
  HRESULT hr = S_OK;
  if (allocator_ != nullptr) {
    hr = allocator_->AllocateSample(&sample);
    if (SUCCEEDED(hr) && sample == nullptr) {
      hr = E_UNEXPECTED;
    }
    if (SUCCEEDED(hr)) {
      hr = sample->GetBufferByIndex(0, &buffer);
    }
    if (SUCCEEDED(hr)) {
      hr = buffer->QueryInterface(IID_PPV_ARGS(&buffer2D));
    }
  } else {
    hr = MFCreateMemoryBuffer(static_cast<DWORD>(kFrameBytes), &buffer);
    if (SUCCEEDED(hr)) {
      hr = MFCreateSample(&sample);
    }
    if (SUCCEEDED(hr)) {
      hr = sample->AddBuffer(buffer);
    }
  }
  if (SUCCEEDED(hr)) {
    if (buffer2D != nullptr) {
      BYTE* data = nullptr;
      BYTE* bufferStart = nullptr;
      LONG pitch = 0;
      DWORD bufferLength = 0;
      hr = buffer2D->Lock2DSize(MF2DBuffer_LockFlags_Write, &data, &pitch,
                                &bufferStart, &bufferLength);
      if (SUCCEEDED(hr)) {
        if (pitch <= 0 || data != bufferStart ||
            !FillNv12PatternWithStride(bufferStart, bufferLength,
                                       static_cast<std::uint32_t>(pitch),
                                       frameIndex_)) {
          hr = E_UNEXPECTED;
        } else {
          frameBufferLength = static_cast<DWORD>(
              static_cast<std::size_t>(pitch) * kFrameHeight * 3 / 2);
        }
        const HRESULT unlockHr = buffer2D->Unlock2D();
        if (SUCCEEDED(hr)) {
          hr = unlockHr;
        }
      }
    } else {
      BYTE* data = nullptr;
      DWORD maxLength = 0;
      DWORD currentLength = 0;
      hr = buffer->Lock(&data, &maxLength, &currentLength);
      if (SUCCEEDED(hr)) {
        if (maxLength < kFrameBytes) {
          hr = E_UNEXPECTED;
        } else if (!FillNv12Pattern(data, maxLength, frameIndex_)) {
          hr = E_UNEXPECTED;
        }
        const HRESULT unlockHr = buffer->Unlock();
        if (SUCCEEDED(hr)) {
          hr = unlockHr;
        }
      }
    }
  }
  if (SUCCEEDED(hr)) {
    hr = buffer->SetCurrentLength(frameBufferLength);
  }
  if (SUCCEEDED(hr) && token != nullptr) {
    hr = sample->SetUnknown(MFSampleExtension_Token, token);
  }
  if (SUCCEEDED(hr)) {
    const LONGLONG now = MFGetSystemTime();
    const LONGLONG timestamp =
        (lastTimestamp_ == 0 || now > lastTimestamp_)
            ? now
            : lastTimestamp_ + kFrameDuration100ns;
    lastTimestamp_ = timestamp;
    hr = sample->SetSampleTime(timestamp);
  }
  if (SUCCEEDED(hr)) {
    hr = sample->SetSampleDuration(kFrameDuration100ns);
  }
  if (SUCCEEDED(hr)) {
    hr = events_->QueueEventParamUnk(MEMediaSample, GUID_NULL, S_OK, sample);
  }
  if (SUCCEEDED(hr)) {
    ++frameIndex_;
  }
  if (sample != nullptr) {
    sample->Release();
  }
  if (buffer2D != nullptr) {
    buffer2D->Release();
  }
  if (buffer != nullptr) {
    buffer->Release();
  }
  return hr;
}

HRESULT MediaStream::SetStreamState(MF_STREAM_STATE state) {
  if (state != MF_STREAM_STATE_STOPPED && state != MF_STREAM_STATE_RUNNING &&
      state != MF_STREAM_STATE_PAUSED) {
    return E_INVALIDARG;
  }
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return MF_E_SHUTDOWN;
  }
  state_ = state;
  return S_OK;
}

HRESULT MediaStream::GetStreamState(MF_STREAM_STATE* state) {
  if (state == nullptr) {
    return E_POINTER;
  }
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return MF_E_SHUTDOWN;
  }
  *state = state_;
  return S_OK;
}

HRESULT MediaStream::SetSampleAllocator(
    IMFVideoSampleAllocator* allocator) noexcept {
  if (allocator == nullptr) {
    return E_POINTER;
  }
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return MF_E_SHUTDOWN;
  }
  if (state_ == MF_STREAM_STATE_RUNNING) {
    return MF_E_INVALIDREQUEST;
  }
  allocator->AddRef();
  if (allocator_ != nullptr) {
    allocator_->Release();
  }
  allocator_ = allocator;
  return S_OK;
}

HRESULT MediaStream::Shutdown() noexcept {
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return S_OK;
  }
  shutdown_ = true;
  state_ = MF_STREAM_STATE_STOPPED;
  if (events_ != nullptr) {
    events_->Shutdown();
  }
  if (allocator_ != nullptr) {
    allocator_->Release();
    allocator_ = nullptr;
  }
  return S_OK;
}

bool MediaStream::IsShutdown() const noexcept {
  std::lock_guard lock(mutex_);
  return shutdown_;
}

}  // namespace localcamera
