// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// What Electron can't do on Windows: open the system's share panel with files in it, and put files on the clipboard.
#include <node_api.h>
#include <windows.h>
#include <shlobj.h>
#include <shobjidl_core.h>
#include <string>
#include <vector>
#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.h>

using namespace winrt::Windows::ApplicationModel::DataTransfer;
using winrt::Windows::Storage::IStorageItem;
using winrt::Windows::Storage::StorageFile;

static std::wstring text(napi_env env, napi_value v) {
  size_t n = 0;
  if (napi_get_value_string_utf16(env, v, nullptr, 0, &n) != napi_ok) throw winrt::hresult_invalid_argument(L"not text");
  std::wstring s(n, L'\0');
  napi_get_value_string_utf16(env, v, reinterpret_cast<char16_t*>(s.data()), n + 1, &n);
  return s;
}

static std::vector<std::wstring> list(napi_env env, napi_value v) {
  uint32_t n = 0;
  if (napi_get_array_length(env, v, &n) != napi_ok || !n) throw winrt::hresult_invalid_argument(L"no files");
  std::vector<std::wstring> out;
  for (uint32_t i = 0; i < n; i++) {
    napi_value e;
    napi_get_element(env, v, i, &e);
    out.push_back(text(env, e));
  }
  return out;
}

static napi_value guard(napi_env env, void (*f)(napi_env, napi_value*), napi_callback_info info) {
  napi_value args[3] = {};
  size_t n = 3;
  napi_get_cb_info(env, info, &n, args, nullptr, nullptr);
  try { f(env, args); } catch (winrt::hresult_error const& e) {
    napi_throw_error(env, nullptr, winrt::to_string(e.message()).c_str());
  } catch (std::exception const& e) { napi_throw_error(env, nullptr, e.what()); }
  return nullptr;
}

/// The panel asks for the files after it has opened, and gives time to look them up.
static winrt::fire_and_forget fill(DataRequest request, std::vector<std::wstring> files, std::wstring title) {
  auto later = request.GetDeferral();
  try {
    request.Data().Properties().Title(title);
    auto items = winrt::single_threaded_vector<IStorageItem>();
    for (auto const& f : files) items.Append(co_await StorageFile::GetFileFromPathAsync(f));
    request.Data().SetStorageItems(items);
  } catch (winrt::hresult_error const& e) { request.FailWithDisplayText(e.message()); }
  later.Complete();
}

static void share(napi_env env, napi_value* a) {
  static DataTransferManager manager{nullptr};
  static winrt::event_token token{};
  void* raw = nullptr;
  size_t n = 0;
  if (napi_get_buffer_info(env, a[0], &raw, &n) != napi_ok || n < sizeof(HWND)) throw winrt::hresult_invalid_argument(L"no window");
  HWND window = *static_cast<HWND*>(raw);
  auto files = list(env, a[1]);
  auto title = text(env, a[2]);
  auto way = winrt::get_activation_factory<DataTransferManager, IDataTransferManagerInterop>();
  if (manager) manager.DataRequested(token);
  winrt::check_hresult(way->GetForWindow(window, winrt::guid_of<DataTransferManager>(), winrt::put_abi(manager)));
  token = manager.DataRequested([files, title](auto&&, DataRequestedEventArgs const& e) { fill(e.Request(), files, title); });
  winrt::check_hresult(way->ShowShareUIForWindow(window));
}

/// The same thing Explorer puts there when files are copied.
static void copy(napi_env env, napi_value* a) {
  std::wstring names;
  for (auto const& f : list(env, a[0])) { names += f; names.push_back(L'\0'); }
  names.push_back(L'\0');
  size_t bytes = names.size() * sizeof(wchar_t);
  HGLOBAL drop = GlobalAlloc(GHND, sizeof(DROPFILES) + bytes), effect = GlobalAlloc(GHND, sizeof(DWORD));
  if (!drop || !effect) throw winrt::hresult_error(E_OUTOFMEMORY);
  auto* d = static_cast<DROPFILES*>(GlobalLock(drop));
  d->pFiles = sizeof(DROPFILES);
  d->fWide = TRUE;
  memcpy(d + 1, names.data(), bytes);
  GlobalUnlock(drop);
  *static_cast<DWORD*>(GlobalLock(effect)) = DROPEFFECT_COPY;
  GlobalUnlock(effect);
  // Somebody else may be looking at the clipboard this very moment.
  bool open = false;
  for (int i = 0; i < 10 && !(open = OpenClipboard(nullptr)); i++) Sleep(20);
  if (!open) { GlobalFree(drop); GlobalFree(effect); throw winrt::hresult_error(E_FAIL, L"The clipboard is busy."); }
  EmptyClipboard();
  bool ok = SetClipboardData(CF_HDROP, drop) != nullptr;
  if (!ok) GlobalFree(drop);
  if (!SetClipboardData(RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT), effect)) GlobalFree(effect);
  CloseClipboard();
  if (!ok) throw winrt::hresult_error(E_FAIL, L"The clipboard didn't take it.");
}

static napi_value can(napi_env env, napi_callback_info) {
  napi_value v;
  bool yes = false;
  try { yes = DataTransferManager::IsSupported(); } catch (...) {}
  napi_get_boolean(env, yes, &v);
  return v;
}

NAPI_MODULE_INIT() {
  napi_value f;
  napi_create_function(env, "canShare", NAPI_AUTO_LENGTH, can, nullptr, &f);
  napi_set_named_property(env, exports, "canShare", f);
  napi_create_function(env, "share", NAPI_AUTO_LENGTH, [](napi_env e, napi_callback_info i) { return guard(e, share, i); }, nullptr, &f);
  napi_set_named_property(env, exports, "share", f);
  napi_create_function(env, "copy", NAPI_AUTO_LENGTH, [](napi_env e, napi_callback_info i) { return guard(e, copy, i); }, nullptr, &f);
  napi_set_named_property(env, exports, "copy", f);
  return exports;
}
