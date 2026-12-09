#pragma once

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

#include "localcamera/frame_channel.h"
#include "localcamera/frame_slot.h"

namespace localcamera {

struct PipeClientOptions {
  std::uint32_t backoffMinMs = 50;
  std::uint32_t backoffMaxMs = 1000;
  // Prazo para receber o restante de uma mensagem ja iniciada.
  std::uint32_t partialReadTimeoutMs = 2000;
};

// Cliente do named pipe com thread de leitura dedicada (F4-T02, ADR 0003).
// Conecta com backoff, le mensagens com leituras limitadas e validadas,
// publica no LatestFrameSlot e reconecta apos desconexao ou dado invalido.
// Nenhuma chamada publica bloqueia no pipe; Stop() acorda a thread.
class PipeClient {
 public:
  PipeClient(std::wstring pipeName, LatestFrameSlot& slot,
             PipeClientOptions options = {});
  ~PipeClient();
  PipeClient(const PipeClient&) = delete;
  PipeClient& operator=(const PipeClient&) = delete;

  // Retorna false se a thread nao pode ser criada (nunca lanca excecao).
  bool Start() noexcept;
  void Stop();

  std::uint64_t Connections() const noexcept { return connections_.load(); }
  std::uint64_t FramesAccepted() const noexcept { return accepted_.load(); }
  std::uint64_t Rejected() const noexcept { return rejected_.load(); }
  // Maior buffer de payload ja reservado (prova de memoria limitada).
  // Conexoes aceitas sem verificar o SID do servidor (modo dev).
  std::uint64_t Unverified() const noexcept { return unverified_.load(); }
  // Conexoes recusadas por SID do servidor diferente do permitido.
  std::uint64_t PeerRejected() const noexcept { return peerRejected_.load(); }
  std::size_t MaxStagingBytes() const noexcept { return maxStaging_.load(); }

 private:
  enum class ReadResult { Ok, Closed, Timeout, Stopped };
  void Run();
  void Session(void* pipe);
  // Prazo absoluto por mensagem: armado ao chegar o primeiro byte do
  // cabecalho e valido ate o fim do payload (nao reinicia por pedaco).
  struct Deadline {
    bool armed = false;
    std::uint64_t atMs = 0;
  };
  ReadResult ReadExact(void* pipe, std::uint8_t* buffer, std::size_t length,
                       Deadline& deadline);
  bool PeerAllowed(void* pipe);
  bool WaitStop(std::uint32_t ms);

  std::wstring name_;
  LatestFrameSlot& slot_;
  PipeClientOptions options_;
  std::thread thread_;
  void* stopEvent_{};
  void* readEvent_{};
  std::vector<std::uint8_t> staging_;
  std::atomic<std::uint64_t> connections_{0};
  std::atomic<std::uint64_t> accepted_{0};
  std::atomic<std::uint64_t> rejected_{0};
  std::atomic<std::uint64_t> unverified_{0};
  std::atomic<std::uint64_t> peerRejected_{0};
  std::atomic<std::size_t> maxStaging_{0};
};

}  // namespace localcamera
