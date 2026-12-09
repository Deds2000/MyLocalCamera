#include "localcamera/frame_channel.h"

#include <cstring>

namespace localcamera {
namespace {

// Le inteiros little-endian independentemente do endian do host.
std::uint64_t ReadLe(const std::uint8_t* p, int bytes) noexcept {
  std::uint64_t value = 0;
  for (int i = bytes - 1; i >= 0; --i) {
    value = (value << 8) | p[i];
  }
  return value;
}

void WriteLe(std::uint8_t* p, std::uint64_t value, int bytes) noexcept {
  for (int i = 0; i < bytes; ++i) {
    p[i] = static_cast<std::uint8_t>(value >> (8 * i));
  }
}

}  // namespace

HeaderStatus ParseFrameHeader(const std::uint8_t* data, std::size_t length,
                              FrameHeader* out) noexcept {
  if (data == nullptr || length < kFrameHeaderBytes) {
    return HeaderStatus::Truncated;
  }
  FrameHeader h;
  h.w = static_cast<std::uint32_t>(ReadLe(data, 4));
  h.h = static_cast<std::uint32_t>(ReadLe(data + 4, 4));
  h.format = static_cast<std::uint32_t>(ReadLe(data + 8, 4));
  h.seq = ReadLe(data + 12, 8);
  h.ptsUs = ReadLe(data + 20, 8);
  if (h.format != kFormatNv12) {
    return HeaderStatus::BadFormat;
  }
  if ((h.w % 2) != 0 || (h.h % 2) != 0 || h.w < kMinChannelDim ||
      h.h < kMinChannelDim || h.w > kMaxChannelWidth ||
      h.h > kMaxChannelHeight) {
    return HeaderStatus::BadDimensions;
  }
  if (out != nullptr) {
    *out = h;
  }
  return HeaderStatus::Ok;
}

void EncodeFrameHeader(const FrameHeader& header,
                       std::uint8_t out[kFrameHeaderBytes]) noexcept {
  WriteLe(out, header.w, 4);
  WriteLe(out + 4, header.h, 4);
  WriteLe(out + 8, header.format, 4);
  WriteLe(out + 12, header.seq, 8);
  WriteLe(out + 20, header.ptsUs, 8);
}

}  // namespace localcamera
