#include "localcamera/peer_check.h"

#include <cwctype>

namespace localcamera {

PeerVerdict EvaluatePeer(const std::wstring& allowedSid,
                         const std::wstring& serverSid) noexcept {
  if (allowedSid.empty()) {
    return PeerVerdict::AcceptUnverified;
  }
  if (serverSid.size() != allowedSid.size()) {
    return PeerVerdict::Reject;
  }
  for (std::size_t i = 0; i < allowedSid.size(); ++i) {
    if (std::towupper(allowedSid[i]) != std::towupper(serverSid[i])) {
      return PeerVerdict::Reject;
    }
  }
  return PeerVerdict::Accept;
}

}  // namespace localcamera
