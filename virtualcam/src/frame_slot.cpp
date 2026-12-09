#include "localcamera/frame_slot.h"

#include <chrono>
#include <utility>

namespace localcamera {

void LatestFrameSlot::Publish(const FrameHeader& header,
                              std::int64_t arrivalUs,
                              std::vector<std::uint8_t>& data) {
  {
    std::lock_guard lock(mutex_);
    slot_.data.swap(data);
    slot_.header = header;
    slot_.arrivalUs = arrivalUs;
    ++generation_;
  }
  cv_.notify_all();
}

bool LatestFrameSlot::TakeIfNew(Frame& out) {
  std::lock_guard lock(mutex_);
  if (generation_ == taken_) {
    return false;
  }
  out.data.swap(slot_.data);
  out.header = slot_.header;
  out.arrivalUs = slot_.arrivalUs;
  taken_ = generation_;
  return true;
}

std::uint64_t LatestFrameSlot::Generation() const {
  std::lock_guard lock(mutex_);
  return generation_;
}

bool LatestFrameSlot::WaitForGenerationAfter(std::uint64_t after,
                                             std::uint32_t timeoutMs) {
  std::unique_lock lock(mutex_);
  return cv_.wait_for(lock, std::chrono::milliseconds(timeoutMs),
                      [&] { return generation_ > after; });
}

}  // namespace localcamera
