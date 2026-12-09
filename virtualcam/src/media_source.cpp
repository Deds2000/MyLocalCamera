#include "localcamera/media_source.h"

#include "localcamera/media_stream.h"
#include "localcamera/module_state.h"

#include <propvarutil.h>

namespace localcamera {
namespace {

HRESULT CreateNv12Type(IMFMediaType** mediaType) noexcept {
  if (mediaType == nullptr) {
    return E_POINTER;
  }
  *mediaType = nullptr;

  IMFMediaType* type = nullptr;
  HRESULT hr = MFCreateMediaType(&type);
  if (FAILED(hr)) {
    return hr;
  }

  hr = type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  if (SUCCEEDED(hr)) {
    hr = type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
  }
  if (SUCCEEDED(hr)) {
    hr = MFSetAttributeSize(type, MF_MT_FRAME_SIZE, kFrameWidth, kFrameHeight);
  }
  if (SUCCEEDED(hr)) {
    hr = MFSetAttributeRatio(type, MF_MT_FRAME_RATE, kFrameRate, 1);
  }
  if (SUCCEEDED(hr)) {
    hr = MFSetAttributeRatio(type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_DEFAULT_STRIDE, kFrameWidth);
  }
  if (FAILED(hr)) {
    type->Release();
    return hr;
  }
  *mediaType = type;
  return S_OK;
}

HRESULT CreateVideoDescriptor(IMFMediaType* type,
                              IMFStreamDescriptor** descriptor) noexcept {
  if (type == nullptr || descriptor == nullptr) {
    return E_POINTER;
  }
  *descriptor = nullptr;
  IMFMediaType* types[] = {type};
  IMFStreamDescriptor* streamDescriptor = nullptr;
  HRESULT hr = MFCreateStreamDescriptor(0, 1, types, &streamDescriptor);
  if (FAILED(hr)) {
    return hr;
  }

  // Tipo atual definido de saida (como no sample VirtualCamera da Microsoft):
  // a stream inicializa o alocador do Frame Server com ele no Start.
  IMFMediaTypeHandler* handler = nullptr;
  hr = streamDescriptor->GetMediaTypeHandler(&handler);
  if (SUCCEEDED(hr)) {
    hr = handler->SetCurrentMediaType(type);
    handler->Release();
  }
  if (FAILED(hr)) {
    streamDescriptor->Release();
    return hr;
  }

  hr = streamDescriptor->SetGUID(MF_DEVICESTREAM_STREAM_CATEGORY,
                                 PINNAME_VIDEO_CAPTURE);
  if (SUCCEEDED(hr)) {
    hr = streamDescriptor->SetUINT32(MF_DEVICESTREAM_STREAM_ID, 0);
  }
  if (SUCCEEDED(hr)) {
    hr = streamDescriptor->SetUINT32(
        MF_DEVICESTREAM_ATTRIBUTE_FRAMESOURCE_TYPES, MFFrameSourceTypes_Color);
  }
  if (SUCCEEDED(hr)) {
    hr = streamDescriptor->SetUINT32(MF_DEVICESTREAM_FRAMESERVER_SHARED, 1);
  }
  if (FAILED(hr)) {
    streamDescriptor->Release();
    return hr;
  }
  *descriptor = streamDescriptor;
  return S_OK;
}

template <typename T>
void ReleaseCom(T*& object) noexcept {
  if (object != nullptr) {
    object->Release();
    object = nullptr;
  }
}

}  // namespace

MediaSource::MediaSource() noexcept {
  g_liveObjects.fetch_add(1, std::memory_order_relaxed);
}

MediaSource::~MediaSource() {
  Shutdown();
  ReleaseCom(stream_);
  ReleaseCom(streamDescriptor_);
  ReleaseCom(mediaType_);
  ReleaseCom(streamAttributes_);
  ReleaseCom(attributes_);
  ReleaseCom(events_);
  g_liveObjects.fetch_sub(1, std::memory_order_relaxed);
}

HRESULT MediaSource::Initialize() noexcept {
  HRESULT hr = MFCreateEventQueue(&events_);
  if (SUCCEEDED(hr)) {
    hr = MFCreateAttributes(&attributes_, 0);
  }
  if (SUCCEEDED(hr)) {
    hr = MFCreateAttributes(&streamAttributes_, 4);
  }
  if (SUCCEEDED(hr)) {
    hr = streamAttributes_->SetGUID(MF_DEVICESTREAM_STREAM_CATEGORY,
                                    PINNAME_VIDEO_CAPTURE);
  }
  if (SUCCEEDED(hr)) {
    hr = streamAttributes_->SetUINT32(MF_DEVICESTREAM_STREAM_ID, 0);
  }
  if (SUCCEEDED(hr)) {
    hr = streamAttributes_->SetUINT32(
        MF_DEVICESTREAM_ATTRIBUTE_FRAMESOURCE_TYPES, MFFrameSourceTypes_Color);
  }
  if (SUCCEEDED(hr)) {
    hr = streamAttributes_->SetUINT32(MF_DEVICESTREAM_FRAMESERVER_SHARED, 1);
  }
  if (SUCCEEDED(hr)) {
    hr = CreateNv12Type(&mediaType_);
  }
  if (SUCCEEDED(hr)) {
    hr = CreateVideoDescriptor(mediaType_, &streamDescriptor_);
  }
  if (SUCCEEDED(hr)) {
    hr = MediaStream::Create(this, streamDescriptor_, &stream_);
  }
  return hr;
}

HRESULT MediaSource::QueryInterface(REFIID iid, void** object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  if (iid == IID_IUnknown || iid == __uuidof(IMFMediaEventGenerator) ||
      iid == __uuidof(IMFMediaSource) || iid == __uuidof(IMFMediaSourceEx)) {
    *object = static_cast<IMFMediaSourceEx*>(this);
  } else if (iid == __uuidof(IMFGetService)) {
    *object = static_cast<IMFGetService*>(this);
  } else if (iid == __uuidof(IKsControl)) {
    *object = static_cast<IKsControl*>(this);
  } else if (iid == __uuidof(IMFSampleAllocatorControl)) {
    *object = static_cast<IMFSampleAllocatorControl*>(this);
  } else {
    return E_NOINTERFACE;
  }
  AddRef();
  return S_OK;
}

ULONG MediaSource::AddRef() {
  return references_.fetch_add(1, std::memory_order_relaxed) + 1;
}

ULONG MediaSource::Release() {
  const ULONG remaining =
      references_.fetch_sub(1, std::memory_order_acq_rel) - 1;
  if (remaining == 0) {
    delete this;
  }
  return remaining;
}

HRESULT CreateMediaSource(REFIID iid, void** object) noexcept {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  auto* source = new (std::nothrow) MediaSource();
  if (source == nullptr) {
    return E_OUTOFMEMORY;
  }
  HRESULT hr = source->Initialize();
  if (SUCCEEDED(hr)) {
    hr = source->QueryInterface(iid, object);
  }
  source->Release();
  return hr;
}

}  // namespace localcamera
