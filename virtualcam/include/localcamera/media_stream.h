#pragma once

#include <cstdint>
#include <deque>
#include <memory>
#include <thread>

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
  // Alocador fornecido pelo Frame Server (IMFSampleAllocatorControl): precisa de
  // InitializeSampleAllocator antes de AllocateSample (senao MF_E_NOT_INITIALIZED).
  HRESULT InitializeAllocatorLocked() noexcept;
  void UninitializeAllocatorLocked() noexcept;
  // Entrega cadenciada (media_stream_pacer.cpp): RequestSample so enfileira o
  // token; a thread de entrega monta a amostra no horario da grade de 30 fps.
  HRESULT DeliverSampleLocked(IUnknown* token) noexcept;
  HRESULT SetStreamStateLocked(MF_STREAM_STATE state) noexcept;
  HRESULT ShutdownLocked() noexcept;
  HRESULT StartPacerLocked() noexcept;
  void StopPacer() noexcept;  // chamar SEM mutex_
  void PacerLoop(std::uint64_t generation) noexcept;

  std::atomic<ULONG> references_{1};
  mutable std::mutex mutex_;
  MediaSource* owner_{};
  IMFStreamDescriptor* descriptor_{};
  IMFMediaEventQueue* events_{};
  IMFVideoSampleAllocator* allocator_{};
  bool allocatorReady_{};
  MF_STREAM_STATE state_{MF_STREAM_STATE_STOPPED};
  std::uint64_t frameIndex_{};
  LONGLONG lastTimestamp_{};
  bool shutdown_{};
  // Canal de quadros (ordem importa: pipe_ usa slot_ e para antes dele).
  LatestFrameSlot slot_;
  SteadyClock clock_;
  std::unique_ptr<FrameScheduler> scheduler_;
  std::unique_ptr<PipeClient> pipe_;
  // Entrega cadenciada: tokens pendentes, thread e evento de despertar.
  std::deque<IUnknown*> pendingTokens_;
  std::thread pacer_;
  HANDLE pacerWake_{};
  std::uint64_t pacerGeneration_{};
  bool hasNextDue_{};
  std::int64_t nextDue100ns_{};
};

}  // namespace localcamera
