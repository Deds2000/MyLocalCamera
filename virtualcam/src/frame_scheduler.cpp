#include "localcamera/frame_scheduler.h"

#include <utility>

#include "localcamera/placeholder.h"

namespace localcamera {

FrameScheduler::FrameScheduler(LatestFrameSlot& slot, const IClock& clock,
                               SchedulerConfig config)
    : slot_(slot),
      clock_(clock),
      config_(config),
      placeholder_(MakePlaceholderNv12(config.width, config.height)) {}

ScheduledFrame FrameScheduler::Next() {
  const std::int64_t nowUs = clock_.NowUs();
  FrameKind kind;
  bool isNew = false;
  // Quadros de outra dimensao sao descartados (por projeto, por enquanto).
  if (slot_.TakeIfNew(incoming_) && incoming_.header.w == config_.width &&
      incoming_.header.h == config_.height) {
    std::swap(last_, incoming_);
    haveLast_ = true;
    isNew = true;
  }
  if (isNew) {
    kind = FrameKind::New;
  } else if (haveLast_ && nowUs - last_.arrivalUs <= config_.repeatLimitUs) {
    kind = FrameKind::Repeat;
  } else {
    kind = FrameKind::Placeholder;
  }

  // Timestamp monotonico (100 ns); nunca decresce nem repete.
  const std::int64_t now100 = nowUs * 10;
  const std::int64_t ts = (lastTimestamp_ == 0 || now100 > lastTimestamp_)
                              ? now100
                              : lastTimestamp_ + config_.frameDuration100ns;
  lastTimestamp_ = ts;

  ScheduledFrame out;
  out.kind = kind;
  out.timestamp100ns = ts;
  if (kind == FrameKind::Placeholder) {
    out.data = placeholder_.data();
    out.size = placeholder_.size();
  } else {
    out.data = last_.data.data();
    out.size = last_.data.size();
    out.seq = last_.header.seq;
  }
  return out;
}

}  // namespace localcamera
