#include "localcamera/media_source.h"
#include "localcamera/media_stream.h"
#include <propvarutil.h>

namespace localcamera {
HRESULT MediaSource::GetEvent(DWORD flags, IMFMediaEvent** event) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->GetEvent(flags, event);
}

HRESULT MediaSource::BeginGetEvent(IMFAsyncCallback* callback, IUnknown* state) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->BeginGetEvent(callback, state);
}

HRESULT MediaSource::EndGetEvent(IMFAsyncResult* result,
                                 IMFMediaEvent** event) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->EndGetEvent(result, event);
}

HRESULT MediaSource::QueueEvent(MediaEventType type, REFGUID extendedType,
                                HRESULT status, const PROPVARIANT* value) {
  if (events_ == nullptr) {
    return MF_E_SHUTDOWN;
  }
  return events_->QueueEventParamVar(type, extendedType, status, value);
}

HRESULT MediaSource::CheckActive() const noexcept {
  return shutdown_ ? MF_E_SHUTDOWN : S_OK;
}

HRESULT MediaSource::GetCharacteristics(DWORD* characteristics) {
  if (characteristics == nullptr) {
    return E_POINTER;
  }
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (SUCCEEDED(hr)) {
    *characteristics = MFMEDIASOURCE_IS_LIVE;
  }
  return hr;
}

HRESULT MediaSource::CreatePresentationDescriptor(
    IMFPresentationDescriptor** descriptor) {
  if (descriptor == nullptr) {
    return E_POINTER;
  }
  *descriptor = nullptr;
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (FAILED(hr)) {
    return hr;
  }
  return MFCreatePresentationDescriptor(1, &streamDescriptor_, descriptor);
}

HRESULT MediaSource::Start(IMFPresentationDescriptor* descriptor,
                           const GUID* timeFormat,
                           const PROPVARIANT* startPosition) {
  if (descriptor == nullptr || startPosition == nullptr) {
    return E_INVALIDARG;
  }
  if (timeFormat != nullptr && *timeFormat != GUID_NULL) {
    return MF_E_UNSUPPORTED_TIME_FORMAT;
  }
  if (startPosition->vt != VT_EMPTY &&
      !(startPosition->vt == VT_I8 && startPosition->hVal.QuadPart == 0)) {
    return MF_E_INVALIDREQUEST;
  }

  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (FAILED(hr)) {
    return hr;
  }
  if (started_) {
    return MF_E_INVALID_STATE_TRANSITION;
  }

  DWORD count = 0;
  hr = descriptor->GetStreamDescriptorCount(&count);
  if (FAILED(hr) || count != 1) {
    return FAILED(hr) ? hr : MF_E_INVALIDSTREAMNUMBER;
  }
  BOOL selected = FALSE;
  IMFStreamDescriptor* selectedDescriptor = nullptr;
  hr = descriptor->GetStreamDescriptorByIndex(0, &selected,
                                              &selectedDescriptor);
  if (FAILED(hr)) {
    return hr;
  }
  selectedDescriptor->Release();
  if (!selected) {
    return MF_E_INVALIDREQUEST;
  }

  PROPVARIANT startTime;
  PropVariantInit(&startTime);
  startTime.vt = VT_I8;
  startTime.hVal.QuadPart = MFGetSystemTime();
  hr = events_->QueueEventParamVar(MESourceStarted, GUID_NULL, S_OK, &startTime);
  PropVariantClear(&startTime);
  if (SUCCEEDED(hr)) {
    hr = events_->QueueEventParamUnk(MENewStream, GUID_NULL, S_OK, stream_);
  }
  if (SUCCEEDED(hr)) {
    hr = stream_->SetStreamState(MF_STREAM_STATE_RUNNING);
  }
  if (SUCCEEDED(hr)) {
    hr = stream_->QueueEvent(MEStreamStarted, GUID_NULL, S_OK, nullptr);
  }
  if (SUCCEEDED(hr)) {
    started_ = true;
  }
  return hr;
}

HRESULT MediaSource::Stop() {
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (FAILED(hr)) {
    return hr;
  }
  if (!started_) {
    return MF_E_INVALID_STATE_TRANSITION;
  }
  hr = stream_->SetStreamState(MF_STREAM_STATE_STOPPED);
  if (SUCCEEDED(hr)) {
    hr = stream_->QueueEvent(MEStreamStopped, GUID_NULL, S_OK, nullptr);
  }
  if (SUCCEEDED(hr)) {
    hr = events_->QueueEventParamVar(MESourceStopped, GUID_NULL, S_OK, nullptr);
  }
  if (SUCCEEDED(hr)) {
    started_ = false;
  }
  return hr;
}

HRESULT MediaSource::Pause() {
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  return FAILED(hr) ? hr : MF_E_INVALID_STATE_TRANSITION;
}

HRESULT MediaSource::Shutdown() {
  std::lock_guard lock(mutex_);
  if (shutdown_) {
    return S_OK;
  }
  shutdown_ = true;
  started_ = false;
  if (stream_ != nullptr) {
    stream_->Shutdown();
    stream_->DetachOwner();
  }
  if (events_ != nullptr) {
    events_->Shutdown();
  }
  return S_OK;
}

HRESULT MediaSource::GetSourceAttributes(IMFAttributes** attributes) {
  if (attributes == nullptr) {
    return E_POINTER;
  }
  *attributes = nullptr;
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (SUCCEEDED(hr)) {
    attributes_->AddRef();
    *attributes = attributes_;
  }
  return hr;
}

HRESULT MediaSource::GetStreamAttributes(DWORD streamIdentifier,
                                        IMFAttributes** attributes) {
  if (attributes == nullptr) {
    return E_POINTER;
  }
  *attributes = nullptr;
  if (streamIdentifier != 0) {
    return MF_E_INVALIDSTREAMNUMBER;
  }
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  if (FAILED(hr)) {
    return hr;
  }
  streamAttributes_->AddRef();
  *attributes = streamAttributes_;
  return S_OK;
}

HRESULT MediaSource::SetD3DManager(IUnknown* manager) {
  UNREFERENCED_PARAMETER(manager);
  std::lock_guard lock(mutex_);
  return CheckActive();
}

HRESULT MediaSource::GetService(REFGUID service, REFIID iid, LPVOID* object) {
  UNREFERENCED_PARAMETER(service);
  UNREFERENCED_PARAMETER(iid);
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  std::lock_guard lock(mutex_);
  HRESULT hr = CheckActive();
  return FAILED(hr) ? hr : MF_E_UNSUPPORTED_SERVICE;
}

HRESULT MediaSource::KsProperty(PKSPROPERTY property, ULONG propertyLength,
                                PVOID propertyData, ULONG dataLength,
                                ULONG* bytesReturned) {
  UNREFERENCED_PARAMETER(property);
  UNREFERENCED_PARAMETER(propertyLength);
  UNREFERENCED_PARAMETER(propertyData);
  UNREFERENCED_PARAMETER(dataLength);
  if (bytesReturned != nullptr) {
    *bytesReturned = 0;
  }
  return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}

HRESULT MediaSource::KsMethod(PKSMETHOD method, ULONG methodLength,
                              PVOID methodData, ULONG dataLength,
                              ULONG* bytesReturned) {
  UNREFERENCED_PARAMETER(method);
  UNREFERENCED_PARAMETER(methodLength);
  UNREFERENCED_PARAMETER(methodData);
  UNREFERENCED_PARAMETER(dataLength);
  if (bytesReturned != nullptr) {
    *bytesReturned = 0;
  }
  return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}

HRESULT MediaSource::KsEvent(PKSEVENT event, ULONG eventLength,
                             PVOID eventData, ULONG dataLength,
                             ULONG* bytesReturned) {
  UNREFERENCED_PARAMETER(event);
  UNREFERENCED_PARAMETER(eventLength);
  UNREFERENCED_PARAMETER(eventData);
  UNREFERENCED_PARAMETER(dataLength);
  if (bytesReturned != nullptr) {
    *bytesReturned = 0;
  }
  return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}
}  // namespace localcamera
