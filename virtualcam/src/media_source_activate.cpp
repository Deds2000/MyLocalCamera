#include "localcamera/media_source_activate.h"

#include "localcamera/media_source.h"
#include "localcamera/module_state.h"

#include <mfvirtualcamera.h>

#include <new>

namespace localcamera {

MediaSourceActivate::MediaSourceActivate() noexcept {
  g_liveObjects.fetch_add(1, std::memory_order_relaxed);
}

MediaSourceActivate::~MediaSourceActivate() {
  DetachObject();
  if (attributes_ != nullptr) {
    attributes_->Release();
  }
  g_liveObjects.fetch_sub(1, std::memory_order_relaxed);
}

HRESULT MediaSourceActivate::Create(REFIID iid, void** object) noexcept {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  auto* activate = new (std::nothrow) MediaSourceActivate();
  if (activate == nullptr) {
    return E_OUTOFMEMORY;
  }
  HRESULT hr = activate->Initialize();
  if (SUCCEEDED(hr)) {
    hr = activate->QueryInterface(iid, object);
  }
  activate->Release();
  return hr;
}

HRESULT MediaSourceActivate::Initialize() noexcept {
  HRESULT hr = MFCreateAttributes(&attributes_, 1);
  if (SUCCEEDED(hr)) {
    hr = attributes_->SetUINT32(MF_VIRTUALCAMERA_PROVIDE_ASSOCIATED_CAMERA_SOURCES,
                                TRUE);
  }
  return hr;
}

HRESULT MediaSourceActivate::QueryInterface(REFIID iid, void** object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  if (iid != IID_IUnknown && iid != IID_IMFActivate &&
      iid != IID_IMFAttributes) {
    return E_NOINTERFACE;
  }
  *object = static_cast<IMFActivate*>(this);
  AddRef();
  return S_OK;
}

ULONG MediaSourceActivate::AddRef() {
  return references_.fetch_add(1, std::memory_order_relaxed) + 1;
}

ULONG MediaSourceActivate::Release() {
  const ULONG remaining =
      references_.fetch_sub(1, std::memory_order_acq_rel) - 1;
  if (remaining == 0) {
    delete this;
  }
  return remaining;
}

HRESULT MediaSourceActivate::ActivateObject(REFIID iid, void** object) {
  if (object == nullptr) {
    return E_POINTER;
  }
  *object = nullptr;
  std::lock_guard lock(mutex_);
  if (source_ == nullptr) {
    void* source = nullptr;
    const HRESULT hr = CreateMediaSource(IID_IMFMediaSourceEx, &source);
    if (FAILED(hr)) {
      return hr;
    }
    source_ = static_cast<IMFMediaSourceEx*>(source);
  }
  return source_->QueryInterface(iid, object);
}

HRESULT MediaSourceActivate::ShutdownObject() {
  IMFMediaSourceEx* source = nullptr;
  {
    std::lock_guard lock(mutex_);
    source = source_;
    source_ = nullptr;
  }
  if (source == nullptr) {
    return S_OK;
  }
  const HRESULT hr = source->Shutdown();
  source->Release();
  return hr;
}

HRESULT MediaSourceActivate::DetachObject() {
  IMFMediaSourceEx* source = nullptr;
  {
    std::lock_guard lock(mutex_);
    source = source_;
    source_ = nullptr;
  }
  if (source != nullptr) {
    source->Release();
  }
  return S_OK;
}

HRESULT MediaSourceActivate::GetItem(REFGUID key, PROPVARIANT* value) {
  return attributes_->GetItem(key, value);
}

HRESULT MediaSourceActivate::GetItemType(REFGUID key, MF_ATTRIBUTE_TYPE* type) {
  return attributes_->GetItemType(key, type);
}

HRESULT MediaSourceActivate::CompareItem(REFGUID key, REFPROPVARIANT value,
                                         BOOL* result) {
  return attributes_->CompareItem(key, value, result);
}

HRESULT MediaSourceActivate::Compare(IMFAttributes* theirs,
                                     MF_ATTRIBUTES_MATCH_TYPE matchType,
                                     BOOL* result) {
  return attributes_->Compare(theirs, matchType, result);
}

HRESULT MediaSourceActivate::GetUINT32(REFGUID key, UINT32* value) {
  return attributes_->GetUINT32(key, value);
}

HRESULT MediaSourceActivate::GetUINT64(REFGUID key, UINT64* value) {
  return attributes_->GetUINT64(key, value);
}

HRESULT MediaSourceActivate::GetDouble(REFGUID key, double* value) {
  return attributes_->GetDouble(key, value);
}

HRESULT MediaSourceActivate::GetGUID(REFGUID key, GUID* value) {
  return attributes_->GetGUID(key, value);
}

HRESULT MediaSourceActivate::GetStringLength(REFGUID key, UINT32* length) {
  return attributes_->GetStringLength(key, length);
}

HRESULT MediaSourceActivate::GetString(REFGUID key, LPWSTR value,
                                       UINT32 bufferSize, UINT32* length) {
  return attributes_->GetString(key, value, bufferSize, length);
}

HRESULT MediaSourceActivate::GetAllocatedString(REFGUID key, LPWSTR* value,
                                                UINT32* length) {
  return attributes_->GetAllocatedString(key, value, length);
}

HRESULT MediaSourceActivate::GetBlobSize(REFGUID key, UINT32* size) {
  return attributes_->GetBlobSize(key, size);
}

HRESULT MediaSourceActivate::GetBlob(REFGUID key, UINT8* buffer,
                                     UINT32 bufferSize, UINT32* size) {
  return attributes_->GetBlob(key, buffer, bufferSize, size);
}

HRESULT MediaSourceActivate::GetAllocatedBlob(REFGUID key, UINT8** buffer,
                                              UINT32* size) {
  return attributes_->GetAllocatedBlob(key, buffer, size);
}

HRESULT MediaSourceActivate::GetUnknown(REFGUID key, REFIID iid,
                                        LPVOID* object) {
  return attributes_->GetUnknown(key, iid, object);
}

HRESULT MediaSourceActivate::SetItem(REFGUID key, REFPROPVARIANT value) {
  return attributes_->SetItem(key, value);
}

HRESULT MediaSourceActivate::DeleteItem(REFGUID key) {
  return attributes_->DeleteItem(key);
}

HRESULT MediaSourceActivate::DeleteAllItems() {
  return attributes_->DeleteAllItems();
}

HRESULT MediaSourceActivate::SetUINT32(REFGUID key, UINT32 value) {
  return attributes_->SetUINT32(key, value);
}

HRESULT MediaSourceActivate::SetUINT64(REFGUID key, UINT64 value) {
  return attributes_->SetUINT64(key, value);
}

HRESULT MediaSourceActivate::SetDouble(REFGUID key, double value) {
  return attributes_->SetDouble(key, value);
}

HRESULT MediaSourceActivate::SetGUID(REFGUID key, REFGUID value) {
  return attributes_->SetGUID(key, value);
}

HRESULT MediaSourceActivate::SetString(REFGUID key, LPCWSTR value) {
  return attributes_->SetString(key, value);
}

HRESULT MediaSourceActivate::SetBlob(REFGUID key, const UINT8* buffer,
                                     UINT32 size) {
  return attributes_->SetBlob(key, buffer, size);
}

HRESULT MediaSourceActivate::SetUnknown(REFGUID key, IUnknown* object) {
  return attributes_->SetUnknown(key, object);
}

HRESULT MediaSourceActivate::LockStore() {
  return attributes_->LockStore();
}

HRESULT MediaSourceActivate::UnlockStore() {
  return attributes_->UnlockStore();
}

HRESULT MediaSourceActivate::GetCount(UINT32* count) {
  return attributes_->GetCount(count);
}

HRESULT MediaSourceActivate::GetItemByIndex(UINT32 index, GUID* key,
                                            PROPVARIANT* value) {
  return attributes_->GetItemByIndex(index, key, value);
}

HRESULT MediaSourceActivate::CopyAllItems(IMFAttributes* destination) {
  return attributes_->CopyAllItems(destination);
}

HRESULT CreateMediaSourceActivate(REFIID iid, void** object) noexcept {
  return MediaSourceActivate::Create(iid, object);
}

}  // namespace localcamera
