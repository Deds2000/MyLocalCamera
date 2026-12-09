#pragma once

#include "localcamera/mf_headers.h"

namespace localcamera {

class MediaSource;

class MediaStream final : public IMFMediaStream2 {
 public:
  static HRESULT Create(MediaSource* owner, IMFStreamDescriptor* descriptor,
                        MediaStream** stream) noexcept;
  MediaStream(MediaSource* owner, IMFStreamDescriptor* descriptor) noexcept;

  HRESULT Initialize() noexcept;
  void DetachOwner() noexcept;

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
  HRESULT STDMETHODCALLTYPE GetMediaSource(IMFMediaSource** source) override;
  HRESULT STDMETHODCALLTYPE GetStreamDescriptor(
      IMFStreamDescriptor** descriptor) override;
  HRESULT STDMETHODCALLTYPE RequestSample(IUnknown* token) override;
  HRESULT STDMETHODCALLTYPE SetStreamState(MF_STREAM_STATE state) override;
  HRESULT STDMETHODCALLTYPE GetStreamState(MF_STREAM_STATE* state) override;

  HRESULT SetSampleAllocator(IMFVideoSampleAllocator* allocator) noexcept;
  HRESULT Shutdown() noexcept;
  bool IsShutdown() const noexcept;

 private:
  ~MediaStream();

  std::atomic<ULONG> references_{1};
  mutable std::mutex mutex_;
  MediaSource* owner_{};
  IMFStreamDescriptor* descriptor_{};
  IMFMediaEventQueue* events_{};
  IMFVideoSampleAllocator* allocator_{};
  MF_STREAM_STATE state_{MF_STREAM_STATE_STOPPED};
  std::uint64_t frameIndex_{};
  LONGLONG lastTimestamp_{};
  bool shutdown_{};
};

}  // namespace localcamera
