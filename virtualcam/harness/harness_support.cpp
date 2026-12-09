#include "harness_support.h"

#include "localcamera/frame_pattern.h"

#include <ole2.h>
#include <ks.h>
#include <mfapi.h>
#include <mfvirtualcamera.h>

#include <cwchar>

namespace localcamera::harness {

bool Check(HRESULT hr, const wchar_t* operation) {
  if (FAILED(hr)) {
    std::fwprintf(stderr, L"FAIL %s: 0x%08X\n", operation,
                  static_cast<unsigned int>(hr));
    return false;
  }
  std::wprintf(L"PASS %s\n", operation);
  return true;
}

void PrintHresult(const wchar_t* operation, HRESULT hr) {
  std::wprintf(L"%s: 0x%08X\n", operation,
               static_cast<unsigned int>(hr));
}

bool EnumerateCamera(const wchar_t* symbolicLink, bool expectPresent) {
  ComPtr<IMFAttributes> attributes;
  HRESULT hr = MFCreateAttributes(attributes.put(), 2);
  if (FAILED(hr)) {
    return Check(hr, L"MFCreateAttributes for camera enumeration");
  }
  hr = attributes->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
                           MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
  if (SUCCEEDED(hr)) {
    hr = attributes->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_CATEGORY,
                             KSCATEGORY_VIDEO_CAMERA);
  }
  if (FAILED(hr)) {
    return Check(hr, L"set camera enumeration attributes");
  }

  IMFActivate** rawActivates = nullptr;
  UINT32 count = 0;
  hr = MFEnumDeviceSources(attributes.get(), &rawActivates, &count);
  if (FAILED(hr)) {
    return Check(hr, L"MFEnumDeviceSources");
  }

  bool found = false;
  for (UINT32 i = 0; i < count; ++i) {
    WCHAR* currentLink = nullptr;
    UINT32 length = 0;
    const HRESULT linkHr = rawActivates[i]->GetAllocatedString(
        MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK, &currentLink,
        &length);
    if (SUCCEEDED(linkHr) && currentLink != nullptr && symbolicLink != nullptr &&
        _wcsicmp(currentLink, symbolicLink) == 0) {
      found = true;
    }
    CoTaskMemFree(currentLink);
    rawActivates[i]->Release();
  }
  CoTaskMemFree(rawActivates);

  const bool passed = found == expectPresent;
  std::wprintf(L"%s camera enumeration: expected %s, found %s\n",
               passed ? L"PASS" : L"FAIL",
               expectPresent ? L"present" : L"absent",
               found ? L"present" : L"absent");
  return passed;
}

bool ValidateFrame(IMFSample* sample, IMFMediaType* mediaType,
                   unsigned int sampleNumber) {
  GUID subtype = GUID_NULL;
  UINT32 width = 0;
  UINT32 height = 0;
  UINT32 stride = 0;
  HRESULT hr = mediaType->GetGUID(MF_MT_SUBTYPE, &subtype);
  if (SUCCEEDED(hr)) {
    hr = MFGetAttributeSize(mediaType, MF_MT_FRAME_SIZE, &width, &height);
  }
  if (SUCCEEDED(hr)) {
    hr = mediaType->GetUINT32(MF_MT_DEFAULT_STRIDE, &stride);
  }
  if (FAILED(hr)) {
    return Check(hr, L"read negotiated media type");
  }
  if (subtype != MFVideoFormat_NV12 || width != localcamera::kFrameWidth ||
      height != localcamera::kFrameHeight ||
      stride != localcamera::kFrameWidth) {
    std::fwprintf(stderr, L"FAIL unexpected media type: %ux%u stride=%u\n",
                  width, height, stride);
    return false;
  }

  LONGLONG timestamp = 0;
  LONGLONG duration = 0;
  hr = sample->GetSampleTime(&timestamp);
  if (SUCCEEDED(hr)) {
    hr = sample->GetSampleDuration(&duration);
  }
  if (FAILED(hr)) {
    return Check(hr, L"read sample timestamp/duration");
  }
  if (timestamp <= 0 || duration != localcamera::kFrameDuration100ns) {
    std::fwprintf(stderr, L"FAIL invalid sample timing: time=%lld duration=%lld\n",
                  timestamp, duration);
    return false;
  }

  ComPtr<IMFMediaBuffer> buffer;
  hr = sample->GetBufferByIndex(0, buffer.put());
  if (FAILED(hr)) {
    return Check(hr, L"get sample buffer");
  }
  ComPtr<IMF2DBuffer2> buffer2D;
  const HRESULT query2dHr = buffer->QueryInterface(IID_PPV_ARGS(buffer2D.put()));
  BYTE* lumaRows = nullptr;
  BYTE* chroma = nullptr;
  DWORD current = 0;
  DWORD maximum = 0;
  bool locked2D = false;
  bool locked = false;
  std::size_t rowStride = stride;
  std::size_t expectedBytes =
      static_cast<std::size_t>(stride) * localcamera::kFrameHeight * 3 / 2;
  if (SUCCEEDED(query2dHr)) {
    LONG pitch = 0;
    BYTE* bufferStart = nullptr;
    DWORD bufferLength = 0;
    hr = buffer->GetCurrentLength(&current);
    if (SUCCEEDED(hr)) {
      hr = buffer2D->Lock2DSize(MF2DBuffer_LockFlags_Read, &lumaRows, &pitch,
                                &bufferStart, &bufferLength);
    }
    if (FAILED(hr)) {
      return Check(hr, L"lock 2D sample buffer");
    }
    locked2D = true;
    if (pitch < static_cast<LONG>(localcamera::kFrameWidth) || (pitch % 2) != 0) {
      buffer2D->Unlock2D();
      return false;
    }
    rowStride = static_cast<std::size_t>(pitch);
    expectedBytes = rowStride * localcamera::kFrameHeight * 3 / 2;
    if (current < expectedBytes || bufferLength < expectedBytes) {
      buffer2D->Unlock2D();
      return false;
    }
    chroma = bufferStart + rowStride * localcamera::kFrameHeight;
  } else {
    hr = sample->ConvertToContiguousBuffer(buffer.put());
    if (FAILED(hr)) {
      return Check(hr, L"convert sample to contiguous buffer");
    }
    hr = buffer->Lock(&lumaRows, &maximum, &current);
    if (FAILED(hr)) {
      return Check(hr, L"lock sample buffer");
    }
    locked = true;
    if (current < expectedBytes || maximum < current) {
      buffer->Unlock();
      return false;
    }
    chroma = lumaRows + expectedBytes * 2 / 3;
  }

  bool valid = true;
  unsigned int scanLines = 0;
  for (std::uint32_t y = 0; y + 1 < localcamera::kFrameHeight; ++y) {
      const BYTE first = lumaRows[static_cast<std::size_t>(y) * rowStride];
      const BYTE expected = static_cast<BYTE>(
          16 + (219ULL * y) / (localcamera::kFrameHeight - 1));
      if (first == 235 && first != expected) {
        ++scanLines;
      } else if (first != expected) {
        valid = false;
        break;
      }
      const auto* row = lumaRows + static_cast<std::size_t>(y) * rowStride;
      if (row[1] != first || row[localcamera::kFrameWidth - 1] != first) {
        valid = false;
        break;
      }
  }
  valid = valid && scanLines == 1 && chroma[0] == 240 && chroma[1] == 110;

  HRESULT unlockHr = S_OK;
  if (locked2D) {
    unlockHr = buffer2D->Unlock2D();
  } else if (locked) {
    unlockHr = buffer->Unlock();
  }
  if (FAILED(unlockHr)) {
    valid = false;
  }
  if (!valid) {
    std::fwprintf(stderr, L"FAIL sample %u did not contain the expected NV12 pattern (length=%u, scanlines=%u)\n",
                  sampleNumber, current, scanLines);
    return false;
  }

  std::wprintf(L"PASS sample %u: NV12 1920x1080 stride=%zu, blue chroma, gradient/scanline, timestamp=%lld\n",
               sampleNumber, rowStride, timestamp);
  return true;
}

bool VerifyAbsent() {
  ComPtr<IMFAttributes> attributes;
  HRESULT hr = MFCreateAttributes(attributes.put(), 2);
  if (FAILED(hr)) {
    return Check(hr, L"MFCreateAttributes for cleanup verification");
  }
  hr = attributes->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,
                           MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
  if (SUCCEEDED(hr)) {
    hr = attributes->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_CATEGORY,
                             KSCATEGORY_VIDEO_CAMERA);
  }
  if (FAILED(hr)) {
    return Check(hr, L"set cleanup enumeration attributes");
  }

  IMFActivate** rawActivates = nullptr;
  UINT32 count = 0;
  hr = MFEnumDeviceSources(attributes.get(), &rawActivates, &count);
  if (FAILED(hr)) {
    return Check(hr, L"MFEnumDeviceSources after cleanup");
  }
  bool found = false;
  for (UINT32 i = 0; i < count; ++i) {
    WCHAR* friendlyName = nullptr;
    UINT32 length = 0;
    const HRESULT nameHr = rawActivates[i]->GetAllocatedString(
        MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME, &friendlyName, &length);
    if (SUCCEEDED(nameHr) && friendlyName != nullptr &&
        _wcsicmp(friendlyName, kFriendlyName) == 0) {
      found = true;
    }
    CoTaskMemFree(friendlyName);
    rawActivates[i]->Release();
  }
  CoTaskMemFree(rawActivates);
  std::wprintf(L"%s cleanup verification: camera %s\n",
               found ? L"FAIL" : L"PASS",
               found ? L"still enumerated" : L"absent");
  return !found;
}

bool RemoveExistingCamera() {
  ComPtr<IMFVirtualCamera> camera;
  HRESULT hr = MFCreateVirtualCamera(
      MFVirtualCameraType_SoftwareCameraSource, MFVirtualCameraLifetime_System,
      MFVirtualCameraAccess_CurrentUser, kFriendlyName, kSourceId, nullptr, 0,
      camera.put());
  if (!Check(hr, L"MFCreateVirtualCamera for recovery cleanup")) {
    return false;
  }
  const HRESULT removeHr = camera->Remove();
  PrintHresult(L"IMFVirtualCamera::Remove recovery", removeHr);
  const HRESULT shutdownHr = camera->Shutdown();
  PrintHresult(L"IMFVirtualCamera::Shutdown recovery", shutdownHr);
  return SUCCEEDED(removeHr) && SUCCEEDED(shutdownHr);
}

}  // namespace localcamera::harness
