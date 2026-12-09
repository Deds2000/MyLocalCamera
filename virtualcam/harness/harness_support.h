#pragma once

#include <ole2.h>
#include <ks.h>
#include <ksproxy.h>
#include <mfidl.h>

#include <cstdio>

namespace localcamera::harness {

inline constexpr wchar_t kFriendlyName[] = L"LocalCamera-F4-T01-Sandbox";
inline constexpr wchar_t kSourceId[] = L"{B9F21301-DF91-4F89-AA49-94484F37218E}";
inline constexpr unsigned int kFramesToRead = 3;
inline constexpr DWORD kVideoStreamIndex = 0;

template <typename T>
class ComPtr final {
 public:
  ComPtr() = default;
  ~ComPtr() { reset(); }
  ComPtr(const ComPtr&) = delete;
  ComPtr& operator=(const ComPtr&) = delete;

  T* get() const noexcept { return value_; }
  T** put() noexcept {
    reset();
    return &value_;
  }
  T* operator->() const noexcept { return value_; }
  explicit operator bool() const noexcept { return value_ != nullptr; }

  void reset(T* value = nullptr) noexcept {
    if (value_ != nullptr) {
      value_->Release();
    }
    value_ = value;
  }

 private:
  T* value_{};
};

bool Check(HRESULT hr, const wchar_t* operation);
void PrintHresult(const wchar_t* operation, HRESULT hr);
bool EnumerateCamera(const wchar_t* symbolicLink, bool expectPresent);
bool ValidateFrame(IMFSample* sample, IMFMediaType* mediaType,
                   unsigned int sampleNumber);
bool VerifyRegisteredActivation();
bool VerifyAbsent();
bool RemoveExistingCamera();
int RunCameraTest();

}  // namespace localcamera::harness
