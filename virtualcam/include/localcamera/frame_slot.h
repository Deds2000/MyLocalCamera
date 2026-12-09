#pragma once

#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <vector>

#include "localcamera/frame_channel.h"

namespace localcamera {

// Slot com o ultimo quadro recebido (troca de buffers, sem copia). O mutex so
// protege trocas de ponteiros: nunca e mantido durante E/S do pipe, entao o
// consumidor (RequestSample) jamais bloqueia no pipe.
class LatestFrameSlot {
 public:
  // Publica um quadro: troca `data` com o buffer interno (o chamador recebe
  // de volta um buffer reutilizavel).
  // `arrivalUs` = instante monotonico da chegada pelo pipe.
  void Publish(const FrameHeader& header, std::int64_t arrivalUs,
               std::vector<std::uint8_t>& data);

  // Se houver quadro novo desde a ultima retirada, troca-o para `out` e
  // devolve true. Nao bloqueia (alem da troca de ponteiros).
  bool TakeIfNew(Frame& out);

  std::uint64_t Generation() const;
  // Espera (ate timeoutMs) a geracao passar de `after`. Para testes.
  bool WaitForGenerationAfter(std::uint64_t after, std::uint32_t timeoutMs);

 private:
  mutable std::mutex mutex_;
  std::condition_variable cv_;
  Frame slot_;
  std::uint64_t generation_{};
  std::uint64_t taken_{};
};

}  // namespace localcamera
