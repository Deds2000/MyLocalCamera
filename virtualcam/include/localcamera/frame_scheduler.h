#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

#include "localcamera/clock.h"
#include "localcamera/frame_channel.h"
#include "localcamera/frame_slot.h"

namespace localcamera {

enum class FrameKind { New, Repeat, Placeholder };

struct SchedulerConfig {
  std::uint32_t width = 1920;
  std::uint32_t height = 1080;
  std::int64_t repeatLimitUs = 1'000'000;      // repete o ultimo ate 1 s
  std::int64_t frameDuration100ns = 333'333;   // 30 fps
};

struct ScheduledFrame {
  FrameKind kind{};
  const std::uint8_t* data{};   // NV12 compacto width*height*3/2
  std::size_t size{};
  std::int64_t timestamp100ns{};  // estritamente crescente
  std::uint64_t seq{};
};

// Regra (F4-T03): quadro novo -> usa; sem novo -> repete o ultimo por ate
// repeatLimitUs desde sua chegada; depois disso (ou se nunca houve quadro)
// -> placeholder. Nunca bloqueia: so le o slot e o relogio monotonico.
// A janela de repeticao conta a partir da CHEGADA do quadro (carimbada no
// Publish), nao do consumo em Next().
// Quadros com dimensao diferente da configurada (1920x1080) sao descartados
// por projeto, por enquanto: nao ha reescalonamento (F4-T03).
// Uso por um unico thread (o do RequestSample).
class FrameScheduler {
 public:
  FrameScheduler(LatestFrameSlot& slot, const IClock& clock,
                 SchedulerConfig config = {});
  ScheduledFrame Next();

 private:
  LatestFrameSlot& slot_;
  const IClock& clock_;
  SchedulerConfig config_;
  std::vector<std::uint8_t> placeholder_;
  Frame incoming_;
  Frame last_;
  bool haveLast_{false};
  std::int64_t lastTimestamp_{0};
};

// Proximo horario de entrega de amostra (100 ns), em grade absoluta: atraso
// do despertar nao se acumula no periodo (30 fps exatos). Sem horario anterior,
// ou se a entrega atrasou mais de um periodo (parada), reancora no envio para
// nao disparar rajada.
inline std::int64_t NextDeliveryDue(bool hasDue, std::int64_t due,
                                    std::int64_t sentAt,
                                    std::int64_t period) noexcept {
  if (hasDue && sentAt - due <= period) {
    return due + period;
  }
  return sentAt + period;
}

}  // namespace localcamera
