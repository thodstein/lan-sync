#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <windows.h>

#include <cwchar>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::string WideToUtf8(const std::wstring &wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                         static_cast<int>(wide.size()), nullptr,
                                         0, nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string result(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                        result.data(), size, nullptr, nullptr);
  return result;
}

bool StartsWithIgnoreCase(const std::wstring &value,
                          const std::wstring &prefix) {
  if (value.size() < prefix.size()) {
    return false;
  }
  for (size_t i = 0; i < prefix.size(); ++i) {
    wchar_t left = value[i];
    wchar_t right = prefix[i];
    if (left >= L'A' && left <= L'Z') {
      left = left - L'A' + L'a';
    }
    if (right >= L'A' && right <= L'Z') {
      right = right - L'A' + L'a';
    }
    if (left != right) {
      return false;
    }
  }
  return true;
}

void AppendUtf8Line(const std::wstring &directory, const wchar_t *file_name,
                    const std::string &payload) {
  if (payload.empty()) {
    return;
  }
  const std::wstring queue_path = directory + L"\\" + file_name;
  HANDLE file = ::CreateFileW(queue_path.c_str(), FILE_APPEND_DATA,
                              FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                              OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file != INVALID_HANDLE_VALUE) {
    DWORD written = 0;
    ::WriteFile(file, payload.data(), static_cast<DWORD>(payload.size()),
                &written, nullptr);
    ::CloseHandle(file);
  }
}

// Второй экземпляр приложения с `--send <путь>` складывает пути в файл-очередь,
// который опрашивает уже запущенный LAN Sync (контекстное меню Проводника).
// Ссылки lansync:// (протокол, Jump List, действия toast) складываются в
// pending_actions.txt и обрабатываются уже запущенным окном.
void EnqueuePendingSendPaths() {
  int argc = 0;
  LPWSTR *argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return;
  }
  std::vector<std::wstring> paths;
  std::vector<std::wstring> actions;
  for (int i = 1; i < argc; ++i) {
    if (::wcscmp(argv[i], L"--send") == 0 && i + 1 < argc) {
      paths.emplace_back(argv[++i]);
    } else if (::wcsncmp(argv[i], L"--send=", 7) == 0 && argv[i][7] != L'\0') {
      paths.emplace_back(argv[i] + 7);
    } else if (StartsWithIgnoreCase(argv[i], L"lansync:")) {
      actions.emplace_back(argv[i]);
    }
  }
  ::LocalFree(argv);
  if (paths.empty() && actions.empty()) {
    return;
  }
  wchar_t local_app_data[MAX_PATH];
  const DWORD length =
      ::GetEnvironmentVariableW(L"LOCALAPPDATA", local_app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return;
  }
  std::wstring directory = std::wstring(local_app_data) + L"\\LAN Sync";
  ::CreateDirectoryW(directory.c_str(), nullptr);
  std::string send_payload;
  for (auto &path : paths) {
    const std::string utf8 = WideToUtf8(path);
    if (!utf8.empty()) {
      send_payload += utf8;
      send_payload += "\n";
    }
  }
  AppendUtf8Line(directory, L"pending_sends.txt", send_payload);
  std::string action_payload;
  for (auto &action : actions) {
    std::string utf8 = WideToUtf8(action);
    for (auto &ch : utf8) {
      if (ch == '\r' || ch == '\n') {
        ch = ' ';
      }
    }
    if (!utf8.empty()) {
      action_payload += utf8;
      action_payload += "\n";
    }
  }
  AppendUtf8Line(directory, L"pending_actions.txt", action_payload);
}

} // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Single-instance: second launch restores/focuses the existing LAN Sync
  // window instead of conflicting over port 48720 and the SQLite database.
  HANDLE single_instance_mutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\LanSyncSingleInstanceMutex");
  if (single_instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    EnqueuePendingSendPaths();
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    if (existing != nullptr) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      } else if (!::IsWindowVisible(existing)) {
        ::ShowWindow(existing, SW_SHOWNORMAL);
      }
      ::SetForegroundWindow(existing);
    }
    return 0;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // AppUserModelID совпадает с ярлыком установщика LAN Sync — toast-уведомления
  // Windows показываются от имени приложения, а не PowerShell.
  ::SetCurrentProcessExplicitAppUserModelID(L"LANSync.App");

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"LAN Sync", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
