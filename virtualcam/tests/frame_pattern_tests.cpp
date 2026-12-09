#include "localcamera/frame_pattern.h"

#include <cstdint>
#include <iostream>
#include <vector>

namespace {

bool Expect(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
  }
  return condition;
}

}  // namespace

int main() {
  bool passed = true;
  std::vector<std::uint8_t> frame(localcamera::kFrameBytes, 0);
  passed &= Expect(localcamera::kFrameBytes == 3'110'400,
                   "NV12 1920x1080 byte count is incorrect");
  passed &= Expect(localcamera::FillNv12Pattern(
                       frame.data(), frame.size(), 0),
                   "pattern rejected a correctly sized frame");
  passed &= Expect(frame[0] == 235, "initial scan line is missing");
  passed &= Expect(frame[localcamera::kFrameWidth] == 16,
                   "vertical gradient start is incorrect");
  passed &= Expect(frame[localcamera::kLumaBytes] == 240 &&
                       frame[localcamera::kLumaBytes + 1] == 110,
                   "NV12 chroma is incorrect");

  passed &= Expect(localcamera::FillNv12Pattern(
                       frame.data(), frame.size(), localcamera::kFrameRate),
                   "pattern rejected the next one-second frame");
  passed &= Expect(frame[0] != 235 &&
                       frame[localcamera::kFrameWidth] == 235,
                   "scan line did not advance by one row per second");
  passed &= Expect(!localcamera::FillNv12Pattern(
                       frame.data(), frame.size() - 1, 0),
                   "pattern accepted a truncated buffer");
  passed &= Expect(!localcamera::FillNv12Pattern(nullptr, frame.size(), 0),
                   "pattern accepted a null buffer");

  constexpr std::uint32_t paddedStride = localcamera::kFrameWidth + 64;
  const auto paddedSize =
      static_cast<std::size_t>(paddedStride) * localcamera::kFrameHeight * 3 / 2;
  std::vector<std::uint8_t> paddedFrame(paddedSize, 0xCD);
  passed &= Expect(localcamera::FillNv12PatternWithStride(
                       paddedFrame.data(), paddedFrame.size(), paddedStride, 0),
                   "pattern rejected a correctly sized padded frame");
  passed &= Expect(paddedFrame[paddedStride] == 16,
                   "padded frame did not preserve the luma row stride");
  passed &= Expect(paddedFrame[static_cast<std::size_t>(paddedStride) *
                                   localcamera::kFrameHeight] == 240,
                   "padded frame chroma plane offset is incorrect");
  passed &= Expect(paddedFrame[localcamera::kFrameWidth] == 0xCD,
                   "padded luma bytes were unexpectedly overwritten");
  return passed ? 0 : 1;
}
