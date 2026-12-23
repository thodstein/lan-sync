#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <mmsystem.h>
#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

// Потоковый PCM16-плеер для голосового звонка (WinMM waveOut).
//
// Чанки складываются в ограниченную очередь (не более 50, старые
// отбрасываются), отдельный рабочий поток проигрывает их последовательно и
// ждёт завершения каждого буфера. Stop() сбрасывает waveOut, дожидается
// потока и закрывает устройство. Реализация намеренно простая и безопасная:
// вызовы из MethodChannel не блокируются на время воспроизведения.
class PcmPlayer {
public:
  PcmPlayer() = default;
  ~PcmPlayer() { Stop(); }

  bool Start(int sample_rate, int channels) {
    Stop();
    const int rate =
        (sample_rate >= 8000 && sample_rate <= 48000) ? sample_rate : 16000;
    const int ch = (channels == 2) ? 2 : 1;
    WAVEFORMATEX format{};
    format.wFormatTag = WAVE_FORMAT_PCM;
    format.nChannels = static_cast<WORD>(ch);
    format.nSamplesPerSec = static_cast<DWORD>(rate);
    format.wBitsPerSample = 16;
    format.nBlockAlign =
        static_cast<WORD>(format.nChannels * format.wBitsPerSample / 8);
    format.nAvgBytesPerSec = format.nSamplesPerSec * format.nBlockAlign;
    format.cbSize = 0;
    HWAVEOUT handle = nullptr;
    const MMRESULT open_result =
        waveOutOpen(&handle, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL);
    if (open_result != MMSYSERR_NOERROR || handle == nullptr) {
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(wave_mutex_);
      wave_out_ = handle;
    }
    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      queue_.clear();
    }
    running_.store(true);
    worker_ = std::thread(&PcmPlayer::WorkerLoop, this);
    return true;
  }

  bool PushChunk(const std::vector<uint8_t> &bytes) {
    if (bytes.empty() || bytes.size() > 64 * 1024 || !running_.load()) {
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(wave_mutex_);
      if (wave_out_ == nullptr) {
        return false;
      }
    }
    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      while (queue_.size() >= kMaxQueue) {
        queue_.pop_front();
      }
      queue_.emplace_back(bytes);
    }
    queue_cv_.notify_one();
    return true;
  }

  void Stop() {
    running_.store(false);
    {
      std::lock_guard<std::mutex> lock(queue_mutex_);
      queue_.clear();
    }
    queue_cv_.notify_all();
    {
      std::lock_guard<std::mutex> lock(wave_mutex_);
      if (wave_out_ != nullptr) {
        waveOutReset(wave_out_);
      }
    }
    if (worker_.joinable()) {
      worker_.join();
    }
    {
      std::lock_guard<std::mutex> lock(wave_mutex_);
      if (wave_out_ != nullptr) {
        waveOutClose(wave_out_);
        wave_out_ = nullptr;
      }
    }
  }

private:
  static constexpr size_t kMaxQueue = 50;

  void WorkerLoop() {
    while (running_.load()) {
      std::vector<uint8_t> chunk;
      {
        std::unique_lock<std::mutex> lock(queue_mutex_);
        queue_cv_.wait(lock,
                       [this] { return !running_.load() || !queue_.empty(); });
        if (!running_.load()) {
          break;
        }
        chunk = std::move(queue_.front());
        queue_.pop_front();
      }
      if (chunk.empty()) {
        continue;
      }
      HWAVEOUT handle = nullptr;
      bool written = false;
      WAVEHDR header{};
      header.lpData = reinterpret_cast<LPSTR>(chunk.data());
      header.dwBufferLength = static_cast<DWORD>(chunk.size());
      {
        std::lock_guard<std::mutex> lock(wave_mutex_);
        handle = wave_out_;
        if (handle == nullptr) {
          break;
        }
        if (waveOutPrepareHeader(handle, &header, sizeof(header)) !=
            MMSYSERR_NOERROR) {
          continue;
        }
        written =
            waveOutWrite(handle, &header, sizeof(header)) == MMSYSERR_NOERROR;
      }
      if (written) {
        int guard = 0;
        while (!(header.dwFlags & WHDR_DONE) && guard < 400) {
          Sleep(5);
          ++guard;
        }
      }
      {
        std::lock_guard<std::mutex> lock(wave_mutex_);
        if (wave_out_ != nullptr) {
          waveOutUnprepareHeader(wave_out_, &header, sizeof(header));
        }
      }
    }
  }

  std::atomic<bool> running_{false};
  std::mutex queue_mutex_;
  std::condition_variable queue_cv_;
  std::deque<std::vector<uint8_t>> queue_;
  std::mutex wave_mutex_;
  HWAVEOUT wave_out_ = nullptr;
  std::thread worker_;
};

namespace {

// Converts a UTF-8 string to UTF-16 for Win32 API calls.
std::wstring Utf8ToWide(const std::string &utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      result.data(), size);
  return result;
}

} // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject &project)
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
  pcm_player_ = std::make_unique<PcmPlayer>();

  // Native channel "lan_sync/native" (same contract as Android
  // MainActivity.kt):
  //  - getFreeSpace {path}: available/total bytes via GetDiskFreeSpaceExW;
  //  - acquire/release/held MulticastLock: not needed on Windows (returns
  //  false);
  //  - setSecureFlag: no-op on Windows (returns false).
  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "lan_sync/native",
          &flutter::StandardMethodCodec::GetInstance());
  native_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "pcmPlayStart") {
          int sample_rate = 16000;
          int channels = 1;
          if (call.arguments() != nullptr) {
            const auto *args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              auto rate_it = args->find(flutter::EncodableValue("sampleRate"));
              if (rate_it != args->end()) {
                const auto *value = std::get_if<int32_t>(&rate_it->second);
                if (value != nullptr) {
                  sample_rate = *value;
                } else {
                  const auto *big = std::get_if<int64_t>(&rate_it->second);
                  if (big != nullptr) {
                    sample_rate = static_cast<int>(*big);
                  }
                }
              }
              auto ch_it = args->find(flutter::EncodableValue("channels"));
              if (ch_it != args->end()) {
                const auto *value = std::get_if<int32_t>(&ch_it->second);
                if (value != nullptr) {
                  channels = *value;
                } else {
                  const auto *big = std::get_if<int64_t>(&ch_it->second);
                  if (big != nullptr) {
                    channels = static_cast<int>(*big);
                  }
                }
              }
            }
          }
          const bool ok = pcm_player_ != nullptr &&
                          pcm_player_->Start(sample_rate, channels);
          result->Success(flutter::EncodableValue(ok));
          return;
        }
        if (call.method_name() == "pcmPlayChunk") {
          const std::vector<uint8_t> *bytes = nullptr;
          if (call.arguments() != nullptr) {
            const auto *args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              auto it = args->find(flutter::EncodableValue("bytes"));
              if (it != args->end()) {
                bytes = std::get_if<std::vector<uint8_t>>(&it->second);
              }
            }
          }
          const bool ok = bytes != nullptr && pcm_player_ != nullptr &&
                          pcm_player_->PushChunk(*bytes);
          result->Success(flutter::EncodableValue(ok));
          return;
        }
        if (call.method_name() == "pcmPlayStop") {
          if (pcm_player_ != nullptr) {
            pcm_player_->Stop();
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "callSetSpeaker") {
          // На Windows маршрут вывода управляется системой; звонок использует
          // устройство по умолчанию.
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "getFreeSpace") {
          std::wstring path;
          if (call.arguments() != nullptr) {
            const auto *args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              auto it = args->find(flutter::EncodableValue("path"));
              if (it != args->end()) {
                const auto *utf8 = std::get_if<std::string>(&it->second);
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
                flutter::EncodableValue(
                    static_cast<int64_t>(free_bytes.QuadPart));
            response[flutter::EncodableValue("totalBytes")] =
                flutter::EncodableValue(
                    static_cast<int64_t>(total_bytes.QuadPart));
            result->Success(flutter::EncodableValue(response));
          } else {
            result->Error("FREE_SPACE_ERROR", "GetDiskFreeSpaceExW failed");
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

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (pcm_player_) {
    pcm_player_->Stop();
    pcm_player_.reset();
  }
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
