#pragma once

#include <chrono>
#include <cstdint>

namespace localcamera {

// Relogio monotonico injetavel. Nunca usa o relogio civil (system_clock):
// ajustes de data/hora do Windows nao podem afetar o agendamento.
class IClock {
 public:
  virtual ~IClock() = default;
  // Microssegundos desde uma origem arbitraria; nunca decresce.
  virtual std::int64_t NowUs() const noexcept = 0;
};

// steady_clock do MSVC usa QueryPerformanceCounter.
class SteadyClock final : public IClock {
 public:
  std::int64_t NowUs() const noexcept override {
    return std::chrono::duration_cast<std::chrono::microseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
  }
};

}  // namespace localcamera
