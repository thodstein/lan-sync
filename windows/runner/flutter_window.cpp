#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Converts a UTF-8 string to UTF-16 for Win32 API calls.
std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int size = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                       static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      result.data(), size);
  return result;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  // Native channel "lan_sync/native" (same contract as Android MainActivity.kt):
  //  - getFreeSpace {path}: available/total bytes via GetDiskFreeSpaceExW;
  //  - acquire/release/held MulticastLock: not needed on Windows (returns false);
  //  - setSecureFlag: no-op on Windows (returns false).
  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "lan_sync/native",
          &flutter::StandardMethodCodec::GetInstance());
  native_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "getFreeSpace") {
          std::wstring path;
          if (call.arguments() != nullptr) {
            const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              auto it = args->find(flutter::EncodableValue("path"));
              if (it != args->end()) {
                const auto* utf8 = std::get_if<std::string>(&it->second);
                if (utf8 != nullptr) {
                  path = Utf8ToWide(*utf8);
                }
              }
            }
          }
          if (!path.empty()) {
            const DWORD attributes = GetFileAttributesW(path.c_str());
            if (attributes == INVALID_FILE_ATTRIBUTES ||
                (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
              // If a file or a non-existing path was passed, fall back to its
              // drive root / current directory below.
              if (path.size() >= 3 && path[1] == L':') {
                path = path.substr(0, 3);
              } else {
                path.clear();
              }
            }
          }
          if (path.empty()) {
            wchar_t buffer[MAX_PATH];
            const DWORD length = GetCurrentDirectoryW(MAX_PATH, buffer);
            if (length > 0 && length < MAX_PATH) {
              path.assign(buffer, length);
            }
          }
          ULARGE_INTEGER free_bytes = {};
          ULARGE_INTEGER total_bytes = {};
          ULARGE_INTEGER total_free_bytes = {};
          BOOL ok = FALSE;
          if (!path.empty()) {
            ok = GetDiskFreeSpaceExW(path.c_str(), &free_bytes, &total_bytes,
                                     &total_free_bytes);
          }
          if (!ok) {
            ok = GetDiskFreeSpaceExW(nullptr, &free_bytes, &total_bytes,
                                     &total_free_bytes);
          }
          if (ok) {
            flutter::EncodableMap response;
            response[flutter::EncodableValue("freeBytes")] =
                flutter::EncodableValue(static_cast<int64_t>(free_bytes.QuadPart));
            response[flutter::EncodableValue("totalBytes")] =
                flutter::EncodableValue(static_cast<int64_t>(total_bytes.QuadPart));
            result->Success(flutter::EncodableValue(response));
          } else {
            result->Error("FREE_SPACE_ERROR",
                          "GetDiskFreeSpaceExW failed");
          }
          return;
        }
        if (call.method_name() == "acquireMulticastLock" ||
            call.method_name() == "releaseMulticastLock" ||
            call.method_name() == "isMulticastLockHeld" ||
            call.method_name() == "setSecureFlag" ||
            call.method_name() == "isSecureFlagEnabled") {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        result->NotImplemented();
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
