#pragma once

#include "localcamera/mf_headers.h"

namespace localcamera {

class MediaStream;

class MediaSource final : public IMFMediaSourceEx,
                          public IMFGetService,
                          public IKsControl,
                          public IMFSampleAllocatorControl {
 public:
  MediaSource() noexcept;

  HRESULT Initialize() noexcept;
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid,
                                           void** object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  HRESULT STDMETHODCALLTYPE GetEvent(DWORD flags,
                                     IMFMediaEvent** event) override;
  HRESULT STDMETHODCALLTYPE BeginGetEvent(IMFAsyncCallback* callback,
                                           IUnknown* state) override;
  HRESULT STDMETHODCALLTYPE EndGetEvent(IMFAsyncResult* result,
                                         IMFMediaEvent** event) override;
  HRESULT STDMETHODCALLTYPE QueueEvent(MediaEventType type,
                                        REFGUID extendedType,
                                        HRESULT status,
                                        const PROPVARIANT* value) override;
  HRESULT STDMETHODCALLTYPE GetCharacteristics(DWORD* characteristics) override;
  HRESULT STDMETHODCALLTYPE CreatePresentationDescriptor(
      IMFPresentationDescriptor** descriptor) override;
  HRESULT STDMETHODCALLTYPE Start(IMFPresentationDescriptor* descriptor,
                                   const GUID* timeFormat,
                                   const PROPVARIANT* startPosition) override;
  HRESULT STDMETHODCALLTYPE Stop() override;
  HRESULT STDMETHODCALLTYPE Pause() override;
  HRESULT STDMETHODCALLTYPE Shutdown() override;
  HRESULT STDMETHODCALLTYPE GetSourceAttributes(
      IMFAttributes** attributes) override;
  HRESULT STDMETHODCALLTYPE GetStreamAttributes(
      DWORD streamIdentifier, IMFAttributes** attributes) override;
  HRESULT STDMETHODCALLTYPE SetD3DManager(IUnknown* manager) override;
  HRESULT STDMETHODCALLTYPE GetService(REFGUID service, REFIID iid,
                                       LPVOID* object) override;
  HRESULT STDMETHODCALLTYPE KsProperty(PKSPROPERTY property,
                                        ULONG propertyLength,
                                        PVOID propertyData,
                                        ULONG dataLength,
                                        ULONG* bytesReturned) override;
  HRESULT STDMETHODCALLTYPE KsMethod(PKSMETHOD method,
                                      ULONG methodLength,
                                      PVOID methodData,
                                      ULONG dataLength,
                                      ULONG* bytesReturned) override;
  HRESULT STDMETHODCALLTYPE KsEvent(PKSEVENT event,
                                      ULONG eventLength,
                                      PVOID eventData,
                                      ULONG dataLength,
                                      ULONG* bytesReturned) override;
  HRESULT STDMETHODCALLTYPE SetDefaultAllocator(DWORD outputStreamId,
                                                  IUnknown* allocator) override;
  HRESULT STDMETHODCALLTYPE GetAllocatorUsage(
      DWORD outputStreamId, DWORD* inputStreamId,
      MFSampleAllocatorUsage* usage) override;

 private:
  ~MediaSource();
  HRESULT CheckActive() const noexcept;

  std::atomic<ULONG> references_{1};
  mutable std::mutex mutex_;
  IMFMediaEventQueue* events_{};
  IMFAttributes* attributes_{};
  IMFAttributes* streamAttributes_{};
  IMFMediaType* mediaType_{};
  IMFStreamDescriptor* streamDescriptor_{};
  MediaStream* stream_{};
  bool started_{};
  bool shutdown_{};
};

HRESULT CreateMediaSource(REFIID iid, void** object) noexcept;

}  // namespace localcamera
