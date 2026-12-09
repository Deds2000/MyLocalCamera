#include "harness_support.h"

#include <mfapi.h>
#include <objbase.h>

#include <cwchar>

using namespace localcamera::harness;

int wmain(int argc, wchar_t** argv) {
  const bool verifyAbsent =
      argc == 2 && _wcsicmp(argv[1], L"--verify-absent") == 0;
  const bool removeExisting =
      argc == 2 && _wcsicmp(argv[1], L"--remove-existing") == 0;
  if (argc > 2 || (argc == 2 && !verifyAbsent && !removeExisting)) {
    std::fwprintf(stderr,
                  L"Usage: localcamera_virtualcam_harness "
                  L"[--verify-absent|--remove-existing]\n");
    return 2;
  }

  HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (!Check(hr, L"CoInitializeEx")) {
    return 1;
  }
  hr = MFStartup(MF_VERSION, MFSTARTUP_FULL);
  if (!Check(hr, L"MFStartup")) {
    CoUninitialize();
    return 1;
  }

  const int result =
      verifyAbsent ? (VerifyAbsent() ? 0 : 1)
                   : (removeExisting ? (RemoveExistingCamera() ? 0 : 1)
                                     : RunCameraTest());
  const HRESULT shutdownHr = MFShutdown();
  PrintHresult(L"MFShutdown", shutdownHr);
  CoUninitialize();
  return result;
}
