// Entrega cadenciada das amostras da camera virtual (F4-T03).
// O Frame Server pede amostras (RequestSample) mais rapido que 30 fps; uma
// camera real so entrega no ritmo do sensor. Aqui o pedido so enfileira o
// token e uma thread propria entrega cada amostra no horario da grade de
// 333 333 x 100 ns, esperando com timer de alta resolucao (sem alterar a
// resolucao de timer do processo do Frame Server).
#include <chrono>
#include <new>
#include <system_error>

#include "localcamera/media_stream.h"

namespace localcamera {

HRESULT MediaStream::RequestSample(IUnknown* token) {
  {
    std::lock_guard lock(mutex_);
    if (shutdown_) {
      return MF_E_SHUTDOWN;
    }
    if (state_ != MF_STREAM_STATE_RUNNING) {
      return MF_E_INVALIDREQUEST;
    }
    try {
      pendingTokens_.push_back(token);
    } catch (...) {
      return E_OUTOFMEMORY;
    }
    if (token != nullptr) {
      token->AddRef();
    }
    SetEvent(pacerWake_);
  }
  return S_OK;
}

HRESULT MediaStream::StartPacerLocked() noexcept {
  if (pacer_.joinable()) {
    return S_OK;
  }
  if (pacerWake_ == nullptr) {
    pacerWake_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);  // auto-reset
    if (pacerWake_ == nullptr) {
      return HRESULT_FROM_WIN32(GetLastError());
    }
  }
  // Nova geracao: uma thread antiga ainda encerrando nao continua o laco.
  const std::uint64_t generation = ++pacerGeneration_;
  hasNextDue_ = false;
  try {
    pacer_ = std::thread([this, generation] { PacerLoop(generation); });
  } catch (const std::system_error&) {
    return E_FAIL;
  } catch (...) {
    return E_OUTOFMEMORY;
  }
  return S_OK;
}

void MediaStream::StopPacer() noexcept {
  std::thread worker;
  std::deque<IUnknown*> dropped;
  {
    std::lock_guard lock(mutex_);
    ++pacerGeneration_;
    worker = std::move(pacer_);
    dropped.swap(pendingTokens_);
    hasNextDue_ = false;
    if (pacerWake_ != nullptr) {
      SetEvent(pacerWake_);
    }
  }
  if (worker.joinable()) {
    if (worker.get_id() == std::this_thread::get_id()) {
      worker.detach();  // chamado de dentro da propria entrega: sem auto-join
    } else {
      worker.join();
    }
  }
  for (IUnknown* token : dropped) {
    if (token != nullptr) {
      token->Release();
    }
  }
}

void MediaStream::PacerLoop(std::uint64_t generation) noexcept {
  // Objetos MF do Frame Server (alocador, fila de eventos) sao usados daqui:
  // thread no MTA, como as work queues do sample VirtualCamera.
  const HRESULT comHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr,
                                        CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                        TIMER_ALL_ACCESS);
  if (timer == nullptr) {  // Windows sem timer de alta resolucao
    timer = CreateWaitableTimerExW(nullptr, nullptr, 0, TIMER_ALL_ACCESS);
  }
  for (;;) {
    bool armed = false;
    DWORD timeoutMs = 1000;  // ocioso: rechecagem periodica
    {
      std::lock_guard lock(mutex_);
      if (pacerGeneration_ != generation || shutdown_) {
        break;
      }
      if (!pendingTokens_.empty() && state_ == MF_STREAM_STATE_RUNNING) {
        const std::int64_t now = clock_.NowUs() * 10;
        if (!hasNextDue_ || now >= nextDue100ns_) {
          IUnknown* token = pendingTokens_.front();
          pendingTokens_.pop_front();
          const HRESULT hr = DeliverSampleLocked(token);
          if (token != nullptr) {
            token->Release();
          }
          if (FAILED(hr) && events_ != nullptr) {
            events_->QueueEventParamVar(MEError, GUID_NULL, hr, nullptr);
          }
          nextDue100ns_ = NextDeliveryDue(hasNextDue_, nextDue100ns_,
                                          clock_.NowUs() * 10,
                                          kFrameDuration100ns);
          hasNextDue_ = true;
          continue;
        }
        LARGE_INTEGER relative{};
        relative.QuadPart = -(nextDue100ns_ - now);  // negativo = relativo
        armed = timer != nullptr &&
                SetWaitableTimerEx(timer, &relative, 0, nullptr, nullptr,
                                   nullptr, 0) != FALSE;
        if (!armed) {  // sem timer: espera em ms (menos precisa)
          timeoutMs = static_cast<DWORD>((nextDue100ns_ - now + 9'999) / 10'000);
        }
      }
    }
    HANDLE handles[2] = {pacerWake_, timer};
    WaitForMultipleObjects(armed ? 2 : 1, handles, FALSE,
                           armed ? INFINITE : timeoutMs);
  }
  if (timer != nullptr) {
    CloseHandle(timer);
  }
  if (SUCCEEDED(comHr)) {
    CoUninitialize();
  }
}

}  // namespace localcamera
