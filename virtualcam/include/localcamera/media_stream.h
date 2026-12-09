#pragma once

#include <memory>

#include "localcamera/clock.h"
#include "localcamera/frame_scheduler.h"
#include "localcamera/frame_slot.h"
#include "localcamera/mf_headers.h"
#include "localcamera/pipe_client.h"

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
  // Canal de quadros (ordem importa: pipe_ usa slot_ e para antes dele).
  LatestFrameSlot slot_;
  SteadyClock clock_;
  std::unique_ptr<FrameScheduler> scheduler_;
  std::unique_ptr<PipeClient> pipe_;
};

}  // namespace localcamera
