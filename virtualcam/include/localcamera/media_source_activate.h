#pragma once

#include "localcamera/mf_headers.h"

namespace localcamera {

class MediaSourceActivate final : public IMFActivate {
 public:
  MediaSourceActivate() noexcept;

  static HRESULT Create(REFIID iid, void** object) noexcept;

  HRESULT Initialize() noexcept;
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  HRESULT STDMETHODCALLTYPE ActivateObject(REFIID iid, void** object) override;
  HRESULT STDMETHODCALLTYPE ShutdownObject() override;
  HRESULT STDMETHODCALLTYPE DetachObject() override;

  HRESULT STDMETHODCALLTYPE GetItem(REFGUID key, PROPVARIANT* value) override;
  HRESULT STDMETHODCALLTYPE GetItemType(REFGUID key,
                                         MF_ATTRIBUTE_TYPE* type) override;
  HRESULT STDMETHODCALLTYPE CompareItem(REFGUID key, REFPROPVARIANT value,
                                        BOOL* result) override;
  HRESULT STDMETHODCALLTYPE Compare(IMFAttributes* theirs,
                                    MF_ATTRIBUTES_MATCH_TYPE matchType,
                                    BOOL* result) override;
  HRESULT STDMETHODCALLTYPE GetUINT32(REFGUID key, UINT32* value) override;
  HRESULT STDMETHODCALLTYPE GetUINT64(REFGUID key, UINT64* value) override;
  HRESULT STDMETHODCALLTYPE GetDouble(REFGUID key, double* value) override;
  HRESULT STDMETHODCALLTYPE GetGUID(REFGUID key, GUID* value) override;
  HRESULT STDMETHODCALLTYPE GetStringLength(REFGUID key,
                                            UINT32* length) override;
  HRESULT STDMETHODCALLTYPE GetString(REFGUID key, LPWSTR value,
                                      UINT32 bufferSize,
                                      UINT32* length) override;
  HRESULT STDMETHODCALLTYPE GetAllocatedString(REFGUID key, LPWSTR* value,
                                                UINT32* length) override;
  HRESULT STDMETHODCALLTYPE GetBlobSize(REFGUID key, UINT32* size) override;
  HRESULT STDMETHODCALLTYPE GetBlob(REFGUID key, UINT8* buffer,
                                    UINT32 bufferSize,
                                    UINT32* size) override;
  HRESULT STDMETHODCALLTYPE GetAllocatedBlob(REFGUID key, UINT8** buffer,
                                             UINT32* size) override;
  HRESULT STDMETHODCALLTYPE GetUnknown(REFGUID key, REFIID iid,
                                        LPVOID* object) override;
  HRESULT STDMETHODCALLTYPE SetItem(REFGUID key, REFPROPVARIANT value) override;
  HRESULT STDMETHODCALLTYPE DeleteItem(REFGUID key) override;
  HRESULT STDMETHODCALLTYPE DeleteAllItems() override;
  HRESULT STDMETHODCALLTYPE SetUINT32(REFGUID key, UINT32 value) override;
  HRESULT STDMETHODCALLTYPE SetUINT64(REFGUID key, UINT64 value) override;
  HRESULT STDMETHODCALLTYPE SetDouble(REFGUID key, double value) override;
  HRESULT STDMETHODCALLTYPE SetGUID(REFGUID key, REFGUID value) override;
  HRESULT STDMETHODCALLTYPE SetString(REFGUID key, LPCWSTR value) override;
  HRESULT STDMETHODCALLTYPE SetBlob(REFGUID key, const UINT8* buffer,
                                    UINT32 size) override;
  HRESULT STDMETHODCALLTYPE SetUnknown(REFGUID key,
                                        IUnknown* object) override;
  HRESULT STDMETHODCALLTYPE LockStore() override;
  HRESULT STDMETHODCALLTYPE UnlockStore() override;
  HRESULT STDMETHODCALLTYPE GetCount(UINT32* count) override;
  HRESULT STDMETHODCALLTYPE GetItemByIndex(UINT32 index, GUID* key,
                                           PROPVARIANT* value) override;
  HRESULT STDMETHODCALLTYPE CopyAllItems(IMFAttributes* destination) override;

 private:
  ~MediaSourceActivate();

  std::atomic<ULONG> references_{1};
  std::mutex mutex_;
  IMFAttributes* attributes_{};
  IMFMediaSourceEx* source_{};
};

HRESULT CreateMediaSourceActivate(REFIID iid, void** object) noexcept;

}  // namespace localcamera
