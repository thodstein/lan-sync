#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <mmsystem.h>
#include <powrprof.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstring>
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

std::string WideToUtf8(const std::wstring &wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int size = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                       static_cast<int>(wide.size()), nullptr,
                                       0, nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string result(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      result.data(), size, nullptr, nullptr);
  return result;
}

// ---------------------------------------------------------------------------
// Clipboard 2.0 helpers (MethodChannel "lan_sync/clipboard").
//
// Лимиты совпадают с Dart-сервисом и Android-реализацией. Временные файлы
// изображений сохраняются в %TEMP%\lan_sync_clipboard_incoming (старше 24 ч
// удаляются при чтении/записи). Файлы CF_HDROP возвращаются исходными путями:
// LAN Clipboard читает их сразу при отправке (с проверкой размера и SHA-256).
// ---------------------------------------------------------------------------

constexpr size_t kMaxClipboardImageBytes = 16u * 1024u * 1024u;
constexpr size_t kMaxClipboardFiles = 20;
constexpr int64_t kMaxClipboardFileBytes = 100LL * 1024LL * 1024LL;
constexpr int64_t kMaxClipboardTotalBytes = 200LL * 1024LL * 1024LL;

std::wstring LowerAscii(std::wstring value) {
  for (auto &ch : value) {
    if (ch >= L'A' && ch <= L'Z') {
      ch = static_cast<wchar_t>(ch - L'A' + L'a');
    }
  }
  return value;
}

bool EndsWith(const std::wstring &value, const std::wstring &suffix) {
  return value.size() >= suffix.size() &&
         value.compare(value.size() - suffix.size(), suffix.size(), suffix) ==
             0;
}

std::wstring BaseNameOf(const std::wstring &path) {
  const size_t pos = path.find_last_of(L"\\/");
  return pos == std::wstring::npos ? path : path.substr(pos + 1);
}

std::wstring StableHashHex(const uint8_t *data, size_t size) {
  uint64_t hash = 1469598103934665603ULL;
  for (size_t i = 0; i < size; ++i) {
    hash ^= static_cast<uint64_t>(data[i]);
    hash *= 1099511628211ULL;
  }
  static const wchar_t kHex[] = L"0123456789abcdef";
  std::wstring out(16, L'0');
  for (int i = 15; i >= 0; --i) {
    out[static_cast<size_t>(i)] = kHex[hash & 0x0Fu];
    hash >>= 4;
  }
  return out;
}

bool GetFileSizeIfFile(const std::wstring &path, int64_t *size_out) {
  WIN32_FILE_ATTRIBUTE_DATA data{};
  if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &data)) {
    return false;
  }
  if ((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    return false;
  }
  ULARGE_INTEGER size;
  size.LowPart = data.nFileSizeLow;
  size.HighPart = data.nFileSizeHigh;
  if (size_out != nullptr) {
    *size_out = static_cast<int64_t>(size.QuadPart);
  }
  return true;
}

bool ReadWholeFile(const std::wstring &path, std::vector<uint8_t> *out,
                   int64_t max_bytes) {
  if (out == nullptr) {
    return false;
  }
  HANDLE file =
      CreateFileW(path.c_str(), GENERIC_READ,
                  FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                  nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  LARGE_INTEGER size = {};
  if (!GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > max_bytes) {
    CloseHandle(file);
    return false;
  }
  out->resize(static_cast<size_t>(size.QuadPart));
  size_t offset = 0;
  while (offset < out->size()) {
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(out->size() - offset, 1024u * 1024u));
    DWORD read = 0;
    if (!ReadFile(file, out->data() + offset, chunk, &read, nullptr) ||
        read == 0) {
      CloseHandle(file);
      out->clear();
      return false;
    }
    offset += read;
  }
  CloseHandle(file);
  return true;
}

bool WriteWholeFile(const std::wstring &path, const uint8_t *data, size_t size,
                    bool create_new) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                            nullptr, create_new ? CREATE_NEW : CREATE_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  size_t offset = 0;
  bool ok = true;
  while (offset < size) {
    const DWORD chunk =
        static_cast<DWORD>(std::min<size_t>(size - offset, 1024u * 1024u));
    DWORD written = 0;
    if (!WriteFile(file, data + offset, chunk, &written, nullptr) ||
        written == 0) {
      ok = false;
      break;
    }
    offset += written;
  }
  CloseHandle(file);
  if (!ok) {
    DeleteFileW(path.c_str());
  }
  return ok;
}

std::wstring EnsureClipboardIncomingDir() {
  std::wstring temp;
  const DWORD needed = GetTempPathW(0, nullptr);
  if (needed == 0) {
    return std::wstring();
  }
  temp.resize(needed);
  const DWORD length = GetTempPathW(needed, temp.data());
  if (length == 0 || length >= needed) {
    return std::wstring();
  }
  temp.resize(length);
  if (!temp.empty() && temp.back() != L'\\') {
    temp.push_back(L'\\');
  }
  const std::wstring dir = temp + L"lan_sync_clipboard_incoming";
  CreateDirectoryW(dir.c_str(), nullptr);
  return dir;
}

void CleanupOldClipboardTempFiles(const std::wstring &dir) {
  FILETIME now_ft{};
  GetSystemTimeAsFileTime(&now_ft);
  ULARGE_INTEGER now;
  now.LowPart = now_ft.dwLowDateTime;
  now.HighPart = now_ft.dwHighDateTime;
  constexpr ULONGLONG kMaxAge = 24ULL * 60ULL * 60ULL * 10000000ULL;
  WIN32_FIND_DATAW data{};
  HANDLE find = FindFirstFileW((dir + L"\\*").c_str(), &data);
  if (find == INVALID_HANDLE_VALUE) {
    return;
  }
  do {
    if ((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      continue;
    }
    ULARGE_INTEGER written;
    written.LowPart = data.ftLastWriteTime.dwLowDateTime;
    written.HighPart = data.ftLastWriteTime.dwHighDateTime;
    if (now.QuadPart > written.QuadPart &&
        now.QuadPart - written.QuadPart > kMaxAge) {
      const std::wstring path = dir + L"\\" + data.cFileName;
      DeleteFileW(path.c_str());
    }
  } while (FindNextFileW(find, &data));
  FindClose(find);
}

bool OpenClipboardWithRetry(HWND hwnd) {
  for (int attempt = 0; attempt < 8; ++attempt) {
    if (OpenClipboard(hwnd)) {
      return true;
    }
    Sleep(10);
  }
  return false;
}

bool WriteSingleClipboardFormat(HWND hwnd, UINT format, const void *data,
                                size_t size) {
  if (data == nullptr || size == 0) {
    return false;
  }
  if (!OpenClipboardWithRetry(hwnd)) {
    return false;
  }
  if (!EmptyClipboard()) {
    CloseClipboard();
    return false;
  }
  HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
  if (memory == nullptr) {
    CloseClipboard();
    return false;
  }
  void *target = GlobalLock(memory);
  if (target == nullptr) {
    GlobalFree(memory);
    CloseClipboard();
    return false;
  }
  memcpy(target, data, size);
  GlobalUnlock(memory);
  if (SetClipboardData(format, memory) == nullptr) {
    GlobalFree(memory);
    CloseClipboard();
    return false;
  }
  CloseClipboard();
  return true;
}

bool WriteClipboardText(HWND hwnd, const std::wstring &text) {
  const size_t bytes = (text.size() + 1) * sizeof(wchar_t);
  return WriteSingleClipboardFormat(hwnd, CF_UNICODETEXT, text.c_str(), bytes);
}

bool ReadClipboardText(HWND hwnd, std::string *utf8_out) {
  if (utf8_out == nullptr || !IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    return false;
  }
  if (!OpenClipboardWithRetry(hwnd)) {
    return false;
  }
  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (handle == nullptr) {
    CloseClipboard();
    return false;
  }
  const wchar_t *text = static_cast<const wchar_t *>(GlobalLock(handle));
  if (text == nullptr) {
    CloseClipboard();
    return false;
  }
  std::wstring wide(text);
  GlobalUnlock(handle);
  CloseClipboard();
  if (wide.empty()) {
    return false;
  }
  *utf8_out = WideToUtf8(wide);
  return !utf8_out->empty();
}

bool ReadClipboardFiles(HWND hwnd, flutter::EncodableList *files_out) {
  if (files_out == nullptr || !IsClipboardFormatAvailable(CF_HDROP)) {
    return false;
  }
  if (!OpenClipboardWithRetry(hwnd)) {
    return false;
  }
  HANDLE handle = GetClipboardData(CF_HDROP);
  if (handle == nullptr) {
    CloseClipboard();
    return false;
  }
  HDROP drop = static_cast<HDROP>(handle);
  const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  bool any = false;
  int64_t total = 0;
  for (UINT index = 0; index < count && files_out->size() < kMaxClipboardFiles;
       ++index) {
    const UINT length = DragQueryFileW(drop, index, nullptr, 0);
    if (length == 0) {
      continue;
    }
    std::wstring path(static_cast<size_t>(length) + 1, L'\0');
    const UINT copied = DragQueryFileW(drop, index, path.data(),
                                       static_cast<UINT>(path.size()));
    if (copied == 0) {
      continue;
    }
    path.resize(copied);
    int64_t size = 0;
    if (!GetFileSizeIfFile(path, &size)) {
      continue;
    }
    if (size > kMaxClipboardFileBytes) {
      continue;
    }
    if (total + size > kMaxClipboardTotalBytes) {
      break;
    }
    total += size;
    const std::wstring name = BaseNameOf(path);
    flutter::EncodableMap entry;
    entry[flutter::EncodableValue("path")] =
        flutter::EncodableValue(WideToUtf8(path));
    entry[flutter::EncodableValue("name")] =
        flutter::EncodableValue(WideToUtf8(name));
    entry[flutter::EncodableValue("size")] =
        flutter::EncodableValue(static_cast<int64_t>(size));
    files_out->push_back(flutter::EncodableValue(entry));
    any = true;
  }
  CloseClipboard();
  return any;
}

bool ReadClipboardImage(HWND hwnd, flutter::EncodableMap *image_out) {
  if (image_out == nullptr) {
    return false;
  }
  std::vector<uint8_t> bytes;
  std::wstring extension;
  std::wstring mime;
  int64_t width = 0;
  int64_t height = 0;
  if (!OpenClipboardWithRetry(hwnd)) {
    return false;
  }
  bool got = false;
  const UINT png_format = RegisterClipboardFormatW(L"PNG");
  if (png_format != 0 && IsClipboardFormatAvailable(png_format)) {
    HANDLE handle = GetClipboardData(png_format);
    if (handle != nullptr) {
      const SIZE_T size = GlobalSize(handle);
      if (size > 0 && size <= kMaxClipboardImageBytes) {
        const void *data = GlobalLock(handle);
        if (data != nullptr) {
          bytes.assign(static_cast<const uint8_t *>(data),
                       static_cast<const uint8_t *>(data) + size);
          GlobalUnlock(handle);
          extension = L"png";
          mime = L"image/png";
          got = true;
        }
      }
    }
  }
  if (!got && (IsClipboardFormatAvailable(CF_DIBV5) ||
               IsClipboardFormatAvailable(CF_DIB))) {
    const UINT format =
        IsClipboardFormatAvailable(CF_DIBV5) ? CF_DIBV5 : CF_DIB;
    HANDLE handle = GetClipboardData(format);
    if (handle != nullptr) {
      const SIZE_T size = GlobalSize(handle);
      if (size >= sizeof(BITMAPINFOHEADER) && size <= kMaxClipboardImageBytes) {
        const void *data = GlobalLock(handle);
        if (data != nullptr) {
          const uint8_t *dib = static_cast<const uint8_t *>(data);
          const auto *header = reinterpret_cast<const BITMAPINFOHEADER *>(dib);
          const DWORD header_size = header->biSize;
          if (header_size >= sizeof(BITMAPINFOHEADER) && header_size <= size) {
            const DWORD bit_count = header->biBitCount;
            const DWORD compression = header->biCompression;
            const DWORD colors_used = header->biClrUsed;
            uint64_t pixel_offset = 14ULL + header_size;
            if (bit_count <= 8 && compression == BI_RGB) {
              const uint64_t colors =
                  colors_used != 0 ? colors_used : (1ULL << bit_count);
              pixel_offset += colors * 4ULL;
            } else if (compression == BI_BITFIELDS &&
                       header_size == sizeof(BITMAPINFOHEADER)) {
              pixel_offset += 12ULL;
            }
            if (pixel_offset <= size) {
              BITMAPFILEHEADER file_header{};
              file_header.bfType = 0x4D42;
              file_header.bfSize = static_cast<DWORD>(14 + size);
              file_header.bfReserved1 = 0;
              file_header.bfReserved2 = 0;
              file_header.bfOffBits = static_cast<DWORD>(pixel_offset);
              bytes.resize(14 + size);
              memcpy(bytes.data(), &file_header, 14);
              memcpy(bytes.data() + 14, dib, size);
              width = header->biWidth < 0
                          ? -static_cast<int64_t>(header->biWidth)
                          : static_cast<int64_t>(header->biWidth);
              height = header->biHeight < 0
                           ? -static_cast<int64_t>(header->biHeight)
                           : static_cast<int64_t>(header->biHeight);
              extension = L"bmp";
              mime = L"image/bmp";
              got = true;
            }
          }
          GlobalUnlock(handle);
        }
      }
    }
  }
  CloseClipboard();
  if (!got) {
    return false;
  }
  const std::wstring dir = EnsureClipboardIncomingDir();
  if (dir.empty()) {
    return false;
  }
  CleanupOldClipboardTempFiles(dir);
  // Имя файла стабильно для одинакового содержимого: повторные чтения того
  // же изображения (например, watcher автоотправки) переиспользуют файл.
  const std::wstring path = dir + L"\\" +
                            StableHashHex(bytes.data(), bytes.size()) + L"." +
                            extension;
  int64_t existing_size = 0;
  if (!GetFileSizeIfFile(path, &existing_size) ||
      existing_size != static_cast<int64_t>(bytes.size())) {
    if (!WriteWholeFile(path, bytes.data(), bytes.size(), false)) {
      return false;
    }
  }
  (*image_out)[flutter::EncodableValue("path")] =
      flutter::EncodableValue(WideToUtf8(path));
  (*image_out)[flutter::EncodableValue("mime")] =
      flutter::EncodableValue(WideToUtf8(mime));
  (*image_out)[flutter::EncodableValue("size")] =
      flutter::EncodableValue(static_cast<int64_t>(bytes.size()));
  if (width > 0) {
    (*image_out)[flutter::EncodableValue("width")] =
        flutter::EncodableValue(width);
  }
  if (height > 0) {
    (*image_out)[flutter::EncodableValue("height")] =
        flutter::EncodableValue(height);
  }
  return true;
}

bool WriteClipboardImage(HWND hwnd, const std::wstring &path,
                         const std::wstring &mime_in, std::wstring *error_out) {
  const std::wstring mime = LowerAscii(mime_in);
  const std::wstring name = LowerAscii(BaseNameOf(path));
  const bool is_png = mime == L"image/png" || EndsWith(name, L".png");
  const bool is_bmp = mime == L"image/bmp" || mime == L"image/x-ms-bmp" ||
                      EndsWith(name, L".bmp");
  if (!is_png && !is_bmp) {
    if (error_out != nullptr) {
      *error_out = L"Формат изображения не поддерживается на Windows (доступны "
                   L"BMP и PNG)";
    }
    return false;
  }
  std::vector<uint8_t> bytes;
  if (!ReadWholeFile(path, &bytes,
                     static_cast<int64_t>(kMaxClipboardImageBytes))) {
    if (error_out != nullptr) {
      *error_out = L"Файл изображения не найден, пуст или больше 16 МБ";
    }
    return false;
  }
  if (is_png) {
    if (bytes.size() < 8 || bytes[0] != 0x89 || bytes[1] != 0x50 ||
        bytes[2] != 0x4E || bytes[3] != 0x47) {
      if (error_out != nullptr) {
        *error_out = L"Некорректный PNG-файл";
      }
      return false;
    }
    const UINT format = RegisterClipboardFormatW(L"PNG");
    if (format == 0 ||
        !WriteSingleClipboardFormat(hwnd, format, bytes.data(), bytes.size())) {
      if (error_out != nullptr) {
        *error_out = L"Не удалось записать изображение в буфер обмена";
      }
      return false;
    }
    return true;
  }
  if (bytes.size() < 14 + sizeof(BITMAPINFOHEADER) || bytes[0] != 'B' ||
      bytes[1] != 'M') {
    if (error_out != nullptr) {
      *error_out = L"Некорректный BMP-файл";
    }
    return false;
  }
  const uint8_t *dib = bytes.data() + 14;
  const size_t dib_size = bytes.size() - 14;
  const auto *header = reinterpret_cast<const BITMAPINFOHEADER *>(dib);
  if (header->biSize < sizeof(BITMAPINFOHEADER) || header->biSize > dib_size) {
    if (error_out != nullptr) {
      *error_out = L"Некорректный BMP-файл";
    }
    return false;
  }
  if (!WriteSingleClipboardFormat(hwnd, CF_DIB, dib, dib_size)) {
    if (error_out != nullptr) {
      *error_out = L"Не удалось записать изображение в буфер обмена";
    }
    return false;
  }
  return true;
}

bool WriteClipboardFiles(HWND hwnd, const std::vector<std::wstring> &paths,
                         std::wstring *error_out) {
  if (paths.empty() || paths.size() > kMaxClipboardFiles) {
    if (error_out != nullptr) {
      *error_out = L"Можно передать от 1 до 20 файлов";
    }
    return false;
  }
  int64_t total = 0;
  for (const auto &path : paths) {
    int64_t size = 0;
    if (!GetFileSizeIfFile(path, &size)) {
      if (error_out != nullptr) {
        *error_out = L"Один из выбранных файлов не найден";
      }
      return false;
    }
    if (size > kMaxClipboardFileBytes) {
      if (error_out != nullptr) {
        *error_out = L"Файл больше 100 МБ";
      }
      return false;
    }
    total += size;
    if (total > kMaxClipboardTotalBytes) {
      if (error_out != nullptr) {
        *error_out = L"Суммарный размер файлов больше 200 МБ";
      }
      return false;
    }
  }
  size_t chars = 1;
  for (const auto &path : paths) {
    chars += path.size() + 1;
  }
  const size_t total_bytes = sizeof(DROPFILES) + chars * sizeof(wchar_t);
  std::vector<uint8_t> buffer(total_bytes, 0);
  auto *drop = reinterpret_cast<DROPFILES *>(buffer.data());
  drop->pFiles = static_cast<DWORD>(sizeof(DROPFILES));
  drop->pt.x = 0;
  drop->pt.y = 0;
  drop->fNC = FALSE;
  drop->fWide = TRUE;
  wchar_t *cursor =
      reinterpret_cast<wchar_t *>(buffer.data() + sizeof(DROPFILES));
  for (const auto &path : paths) {
    memcpy(cursor, path.c_str(), (path.size() + 1) * sizeof(wchar_t));
    cursor += path.size() + 1;
  }
  if (!WriteSingleClipboardFormat(hwnd, CF_HDROP, buffer.data(),
                                  buffer.size())) {
    if (error_out != nullptr) {
      *error_out = L"Не удалось записать файлы в буфер обмена";
    }
    return false;
  }
  return true;
}

bool ClearClipboard(HWND hwnd) {
  if (!OpenClipboardWithRetry(hwnd)) {
    return false;
  }
  const BOOL ok = EmptyClipboard();
  CloseClipboard();
  return ok != FALSE;
}

// ---------------------------------------------------------------------------
// Power management helpers (MethodChannel "lan_sync/native").
//
// Только Win32 API (без дополнительных зависимостей):
//  - GetSystemPowerStatus / GetLastInputInfo / SetThreadExecutionState;
//  - PowerDeterminePlatformRoleEx (fallback — PowerDeterminePlatformRole);
//  - SetSuspendState / InitiateSystemShutdownExW (проверка привилегии
//    SE_SHUTDOWN_NAME и обязательный confirmed=true);
//  - таймер пробуждения на CreateWaitableTimerExW/SetWaitableTimer
//    (fResume=TRUE; RTCWAKE в схеме питания не изменяется — статус честный).
// ---------------------------------------------------------------------------

constexpr DWORD kShutdownReasonPlanned = 0x80000000u;
constexpr int64_t kMaxWakeDelaySeconds = 7LL * 24LL * 60LL * 60LL;

std::mutex g_wake_timer_mutex;
HANDLE g_wake_timer = nullptr;

bool EnableShutdownPrivilege() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(),
                        TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token)) {
    return false;
  }
  LUID luid{};
  if (!LookupPrivilegeValueW(nullptr, SE_SHUTDOWN_NAME, &luid)) {
    CloseHandle(token);
    return false;
  }
  TOKEN_PRIVILEGES privileges{};
  privileges.PrivilegeCount = 1;
  privileges.Privileges[0].Luid = luid;
  privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
  SetLastError(ERROR_SUCCESS);
  const BOOL adjusted = AdjustTokenPrivileges(
      token, FALSE, &privileges, sizeof(privileges), nullptr, nullptr);
  const DWORD error = GetLastError();
  CloseHandle(token);
  return adjusted != FALSE && error == ERROR_SUCCESS;
}

bool CloseWakeTimer() {
  std::lock_guard<std::mutex> lock(g_wake_timer_mutex);
  if (g_wake_timer == nullptr) {
    return false;
  }
  CancelWaitableTimer(g_wake_timer);
  CloseHandle(g_wake_timer);
  g_wake_timer = nullptr;
  return true;
}

void CleanupPowerState() {
  CloseWakeTimer();
  (void)SetThreadExecutionState(ES_CONTINUOUS);
}

const char *PlatformRoleName(POWER_PLATFORM_ROLE role) {
  switch (role) {
  case PlatformRoleDesktop:
    return "desktop";
  case PlatformRoleMobile:
    return "mobile";
  case PlatformRoleWorkstation:
    return "workstation";
  case PlatformRoleEnterpriseServer:
    return "enterprise_server";
  case PlatformRoleSOHOServer:
    return "soho_server";
  case PlatformRoleAppliancePC:
    return "appliance_pc";
  case PlatformRolePerformanceServer:
    return "performance_server";
  case PlatformRoleSlate:
    return "slate";
  case PlatformRoleUnspecified:
  default:
    return "unspecified";
  }
}

const flutter::EncodableMap *
GetArgsMap(const flutter::MethodCall<flutter::EncodableValue> &call) {
  if (call.arguments() == nullptr) {
    return nullptr;
  }
  return std::get_if<flutter::EncodableMap>(call.arguments());
}

bool GetIntArg(const flutter::EncodableMap *args, const char *key,
               int64_t *out) {
  if (args == nullptr || out == nullptr) {
    return false;
  }
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return false;
  }
  if (const auto *value32 = std::get_if<int32_t>(&it->second)) {
    *out = static_cast<int64_t>(*value32);
    return true;
  }
  if (const auto *value64 = std::get_if<int64_t>(&it->second)) {
    *out = *value64;
    return true;
  }
  return false;
}

bool GetBoolArg(const flutter::EncodableMap *args, const char *key,
                bool fallback) {
  if (args == nullptr) {
    return fallback;
  }
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return fallback;
  }
  if (const auto *value = std::get_if<bool>(&it->second)) {
    return *value;
  }
  return fallback;
}

std::string GetStringArg(const flutter::EncodableMap *args, const char *key) {
  if (args == nullptr) {
    return std::string();
  }
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return std::string();
  }
  if (const auto *value = std::get_if<std::string>(&it->second)) {
    return *value;
  }
  return std::string();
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
        const flutter::EncodableMap *args = GetArgsMap(call);
        if (call.method_name() == "powerGetStatus") {
          SYSTEM_POWER_STATUS status{};
          if (!GetSystemPowerStatus(&status)) {
            result->Error("POWER_STATUS_ERROR",
                          "GetSystemPowerStatus failed (" +
                              std::to_string(GetLastError()) + ")");
            return;
          }
          auto life_seconds = [](DWORD value) -> int64_t {
            return value == 0xFFFFFFFFu ? -1 : static_cast<int64_t>(value);
          };
          const bool flag_unknown = status.BatteryFlag == 255;
          flutter::EncodableMap response;
          response[flutter::EncodableValue("available")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("acLineStatus")] =
              flutter::EncodableValue(
                  static_cast<int32_t>(status.ACLineStatus));
          response[flutter::EncodableValue("acOnline")] =
              flutter::EncodableValue(status.ACLineStatus == 1);
          response[flutter::EncodableValue("onBattery")] =
              flutter::EncodableValue(status.ACLineStatus == 0);
          response[flutter::EncodableValue("batteryFlag")] =
              flutter::EncodableValue(static_cast<int32_t>(status.BatteryFlag));
          response[flutter::EncodableValue("batteryPresent")] =
              flutter::EncodableValue(!flag_unknown &&
                                      (status.BatteryFlag & 128) == 0);
          response[flutter::EncodableValue("charging")] =
              flutter::EncodableValue(!flag_unknown &&
                                      (status.BatteryFlag & 8) != 0);
          response[flutter::EncodableValue("low")] = flutter::EncodableValue(
              !flag_unknown && (status.BatteryFlag & 2) != 0);
          response[flutter::EncodableValue("critical")] =
              flutter::EncodableValue(!flag_unknown &&
                                      (status.BatteryFlag & 4) != 0);
          response[flutter::EncodableValue("batteryPercent")] =
              flutter::EncodableValue(
                  status.BatteryLifePercent == 255
                      ? -1
                      : static_cast<int32_t>(status.BatteryLifePercent));
          response[flutter::EncodableValue("batteryLifeSeconds")] =
              flutter::EncodableValue(life_seconds(status.BatteryLifeTime));
          response[flutter::EncodableValue("batteryFullLifeSeconds")] =
              flutter::EncodableValue(life_seconds(status.BatteryFullLifeTime));
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerGetLastInputMs") {
          LASTINPUTINFO info{};
          info.cbSize = sizeof(info);
          if (!GetLastInputInfo(&info)) {
            result->Error("LAST_INPUT_ERROR",
                          "GetLastInputInfo failed (" +
                              std::to_string(GetLastError()) + ")");
            return;
          }
          // GetLastInputInfo.dwTime использует 32-битный счётчик тиков
          // (тот же базис, что и младшие 32 бита GetTickCount64).
          const ULONGLONG now64 = GetTickCount64();
          const DWORD now = static_cast<DWORD>(now64 & 0xFFFFFFFFULL);
          const DWORD idle = now - info.dwTime;
          flutter::EncodableMap response;
          response[flutter::EncodableValue("available")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("idleMs")] =
              flutter::EncodableValue(static_cast<int64_t>(idle));
          response[flutter::EncodableValue("tickCountMs")] =
              flutter::EncodableValue(static_cast<int64_t>(now));
          response[flutter::EncodableValue("lastInputTick")] =
              flutter::EncodableValue(static_cast<int64_t>(info.dwTime));
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerSetThreadExecutionState") {
          int64_t raw_flags = static_cast<int64_t>(ES_CONTINUOUS) |
                              static_cast<int64_t>(ES_SYSTEM_REQUIRED);
          GetIntArg(args, "flags", &raw_flags);
          const uint64_t allowed = static_cast<uint64_t>(ES_CONTINUOUS) |
                                   static_cast<uint64_t>(ES_SYSTEM_REQUIRED) |
                                   static_cast<uint64_t>(ES_DISPLAY_REQUIRED) |
                                   static_cast<uint64_t>(ES_AWAYMODE_REQUIRED);
          if (raw_flags < 0 ||
              (static_cast<uint64_t>(raw_flags) & ~allowed) != 0) {
            result->Error("INVALID_ARGUMENT",
                          "Unsupported execution state flags");
            return;
          }
          DWORD flags = static_cast<DWORD>(static_cast<uint64_t>(raw_flags));
          if (flags == 0) {
            flags = ES_CONTINUOUS;
          }
          if ((flags & ES_AWAYMODE_REQUIRED) != 0 &&
              (flags & ES_CONTINUOUS) == 0) {
            result->Error("INVALID_ARGUMENT",
                          "ES_AWAYMODE_REQUIRED requires ES_CONTINUOUS");
            return;
          }
          SetLastError(ERROR_SUCCESS);
          const EXECUTION_STATE previous =
              SetThreadExecutionState(static_cast<EXECUTION_STATE>(flags));
          if (previous == 0) {
            result->Error("EXECUTION_STATE_ERROR",
                          "SetThreadExecutionState failed (" +
                              std::to_string(GetLastError()) + ")");
            return;
          }
          flutter::EncodableMap response;
          response[flutter::EncodableValue("applied")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("flags")] =
              flutter::EncodableValue(static_cast<int64_t>(flags));
          response[flutter::EncodableValue("previousState")] =
              flutter::EncodableValue(static_cast<int64_t>(previous));
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerGetPlatformRole") {
          POWER_PLATFORM_ROLE role = PlatformRoleUnspecified;
          const char *source = "unknown";
#if defined(NTDDI_VERSION) && defined(NTDDI_WIN8) &&                           \
    (NTDDI_VERSION >= NTDDI_WIN8)
          role = PowerDeterminePlatformRoleEx(POWER_PLATFORM_ROLE_V2);
          source = "ex_v2";
          if (role == PlatformRoleUnspecified) {
            role = PowerDeterminePlatformRole();
            source = "v1_fallback";
          }
#else
          role = PowerDeterminePlatformRole();
          source = "v1";
#endif
          flutter::EncodableMap response;
          response[flutter::EncodableValue("available")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("role")] =
              flutter::EncodableValue(std::string(PlatformRoleName(role)));
          response[flutter::EncodableValue("roleCode")] =
              flutter::EncodableValue(static_cast<int32_t>(role));
          response[flutter::EncodableValue("source")] =
              flutter::EncodableValue(std::string(source));
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerTransition") {
          const std::string state = GetStringArg(args, "state");
          if (state != "hibernate" && state != "sleep" && state != "shutdown") {
            result->Error("INVALID_ARGUMENT",
                          "state must be hibernate, sleep or shutdown");
            return;
          }
          if (!GetBoolArg(args, "confirmed", false)) {
            result->Error("CONFIRMATION_REQUIRED",
                          "Power transition requires confirmed=true");
            return;
          }
          int64_t timeout_seconds = 0;
          GetIntArg(args, "timeoutSeconds", &timeout_seconds);
          if (timeout_seconds < 0 || timeout_seconds > 300) {
            result->Error("INVALID_ARGUMENT",
                          "timeoutSeconds must be between 0 and 300");
            return;
          }
          const bool privilege_ok = EnableShutdownPrivilege();
          if (state == "shutdown") {
            SetLastError(ERROR_SUCCESS);
            const BOOL ok = InitiateSystemShutdownExW(
                nullptr, nullptr, static_cast<DWORD>(timeout_seconds), TRUE,
                FALSE, kShutdownReasonPlanned);
            if (!ok) {
              const DWORD error = GetLastError();
              result->Error(error == ERROR_PRIVILEGE_NOT_HELD
                                ? "PRIVILEGE_REQUIRED"
                                : "TRANSITION_FAILED",
                            "InitiateSystemShutdownExW failed (" +
                                std::to_string(error) + ")");
              return;
            }
          } else {
            const BOOLEAN hibernate = state == "hibernate" ? TRUE : FALSE;
            SetLastError(ERROR_SUCCESS);
            const BOOLEAN ok = SetSuspendState(hibernate, FALSE, FALSE);
            if (ok == FALSE) {
              const DWORD error = GetLastError();
              result->Error(
                  error == ERROR_PRIVILEGE_NOT_HELD ? "PRIVILEGE_REQUIRED"
                                                    : "TRANSITION_FAILED",
                  "SetSuspendState failed (" + std::to_string(error) + ")");
              return;
            }
          }
          flutter::EncodableMap response;
          response[flutter::EncodableValue("initiated")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("state")] =
              flutter::EncodableValue(state);
          response[flutter::EncodableValue("privilegeEnabled")] =
              flutter::EncodableValue(privilege_ok);
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerApplyWakeTimer") {
          if (GetBoolArg(args, "cancel", false)) {
            const bool had_timer = CloseWakeTimer();
            flutter::EncodableMap response;
            response[flutter::EncodableValue("scheduled")] =
                flutter::EncodableValue(false);
            response[flutter::EncodableValue("cancelled")] =
                flutter::EncodableValue(true);
            response[flutter::EncodableValue("hadActiveTimer")] =
                flutter::EncodableValue(had_timer);
            result->Success(flutter::EncodableValue(response));
            return;
          }
          int64_t delay_seconds = 0;
          if (!GetIntArg(args, "delaySeconds", &delay_seconds) ||
              delay_seconds < 1 || delay_seconds > kMaxWakeDelaySeconds) {
            result->Error("INVALID_ARGUMENT",
                          "delaySeconds must be between 1 and 604800");
            return;
          }
          HANDLE timer =
              CreateWaitableTimerExW(nullptr, nullptr, 0, TIMER_ALL_ACCESS);
          if (timer == nullptr) {
            timer = CreateWaitableTimerW(nullptr, FALSE, nullptr);
          }
          if (timer == nullptr) {
            result->Error("WAKE_TIMER_ERROR",
                          "CreateWaitableTimer failed (" +
                              std::to_string(GetLastError()) + ")");
            return;
          }
          // Для fResume=TRUE желательна привилегия SE_SHUTDOWN_NAME; ошибка
          // включения не фатальна — SetWaitableTimer вернёт точный статус.
          (void)EnableShutdownPrivilege();
          LARGE_INTEGER due_time{};
          due_time.QuadPart =
              -static_cast<LONGLONG>(delay_seconds) * 10000000LL;
          if (!SetWaitableTimer(timer, &due_time, 0, nullptr, nullptr, TRUE)) {
            const DWORD error = GetLastError();
            CloseHandle(timer);
            result->Error("WAKE_TIMER_ERROR", "SetWaitableTimer failed (" +
                                                  std::to_string(error) + ")");
            return;
          }
          {
            std::lock_guard<std::mutex> lock(g_wake_timer_mutex);
            if (g_wake_timer != nullptr) {
              CancelWaitableTimer(g_wake_timer);
              CloseHandle(g_wake_timer);
            }
            g_wake_timer = timer;
          }
          flutter::EncodableMap response;
          response[flutter::EncodableValue("scheduled")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("delaySeconds")] =
              flutter::EncodableValue(delay_seconds);
          response[flutter::EncodableValue("active")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("method")] =
              flutter::EncodableValue(std::string("waitable_timer"));
          response[flutter::EncodableValue("rtcWakeConfigured")] =
              flutter::EncodableValue(false);
          response[flutter::EncodableValue("note")] =
              flutter::EncodableValue(std::string(
                  "SetWaitableTimer(fResume=TRUE); RTCWAKE в схеме питания не "
                  "изменяется"));
          result->Success(flutter::EncodableValue(response));
          return;
        }
        if (call.method_name() == "powerCancelWakeTimer") {
          const bool had_timer = CloseWakeTimer();
          flutter::EncodableMap response;
          response[flutter::EncodableValue("cancelled")] =
              flutter::EncodableValue(true);
          response[flutter::EncodableValue("hadActiveTimer")] =
              flutter::EncodableValue(had_timer);
          result->Success(flutter::EncodableValue(response));
          return;
        }
        result->NotImplemented();
      });

  // Native channel "lan_sync/clipboard" (same contract as Android
  // MainActivity.kt): rich clipboard for text, images (BMP/PNG) and files.
  clipboard_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "lan_sync/clipboard",
          &flutter::StandardMethodCodec::GetInstance());
  clipboard_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const HWND hwnd = GetHandle();
        const auto *args =
            call.arguments() != nullptr
                ? std::get_if<flutter::EncodableMap>(call.arguments())
                : nullptr;
        auto arg_string = [args](const char *key) -> std::string {
          if (args == nullptr) {
            return std::string();
          }
          auto it = args->find(flutter::EncodableValue(key));
          if (it == args->end()) {
            return std::string();
          }
          const auto *value = std::get_if<std::string>(&it->second);
          return value != nullptr ? *value : std::string();
        };
        if (call.method_name() == "readClipboard") {
          flutter::EncodableList files;
          if (ReadClipboardFiles(hwnd, &files)) {
            flutter::EncodableMap response;
            response[flutter::EncodableValue("kind")] =
                flutter::EncodableValue("files");
            response[flutter::EncodableValue("files")] =
                flutter::EncodableValue(files);
            result->Success(flutter::EncodableValue(response));
            return;
          }
          flutter::EncodableMap image;
          if (ReadClipboardImage(hwnd, &image)) {
            flutter::EncodableMap response;
            response[flutter::EncodableValue("kind")] =
                flutter::EncodableValue("image");
            response[flutter::EncodableValue("image")] =
                flutter::EncodableValue(image);
            result->Success(flutter::EncodableValue(response));
            return;
          }
          std::string text;
          if (ReadClipboardText(hwnd, &text)) {
            flutter::EncodableMap response;
            response[flutter::EncodableValue("kind")] =
                flutter::EncodableValue("text");
            response[flutter::EncodableValue("text")] =
                flutter::EncodableValue(text);
            result->Success(flutter::EncodableValue(response));
            return;
          }
          result->Success(flutter::EncodableValue());
          return;
        }
        if (call.method_name() == "writeClipboardText") {
          const std::wstring text = Utf8ToWide(arg_string("text"));
          if (WriteClipboardText(hwnd, text)) {
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Error("CLIPBOARD_ERROR",
                          "Не удалось записать текст в буфер обмена");
          }
          return;
        }
        if (call.method_name() == "writeClipboardImage") {
          const std::wstring path = Utf8ToWide(arg_string("path"));
          if (path.empty()) {
            result->Error("INVALID_ARGUMENT", "Не передан путь к изображению");
            return;
          }
          const std::wstring mime = Utf8ToWide(arg_string("mime"));
          std::wstring error;
          if (WriteClipboardImage(hwnd, path, mime, &error)) {
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Error(
                "CLIPBOARD_ERROR",
                WideToUtf8(
                    error.empty()
                        ? L"Не удалось записать изображение в буфер обмена"
                        : error));
          }
          return;
        }
        if (call.method_name() == "writeClipboardFiles") {
          std::vector<std::wstring> paths;
          if (args != nullptr) {
            auto it = args->find(flutter::EncodableValue("paths"));
            if (it != args->end()) {
              const auto *list =
                  std::get_if<flutter::EncodableList>(&it->second);
              if (list != nullptr) {
                for (const auto &item : *list) {
                  const auto *value = std::get_if<std::string>(&item);
                  if (value != nullptr && !value->empty()) {
                    paths.push_back(Utf8ToWide(*value));
                  }
                }
              }
            }
          }
          if (paths.empty()) {
            result->Error("INVALID_ARGUMENT", "Не переданы файлы");
            return;
          }
          std::wstring error;
          if (WriteClipboardFiles(hwnd, paths, &error)) {
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Error(
                "CLIPBOARD_ERROR",
                WideToUtf8(error.empty()
                               ? L"Не удалось записать файлы в буфер обмена"
                               : error));
          }
          return;
        }
        if (call.method_name() == "clearClipboard") {
          result->Success(flutter::EncodableValue(ClearClipboard(hwnd)));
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
  CleanupPowerState();
  if (native_channel_) {
    native_channel_->SetMethodCallHandler(nullptr);
    native_channel_.reset();
  }
  if (clipboard_channel_) {
    clipboard_channel_->SetMethodCallHandler(nullptr);
    clipboard_channel_.reset();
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
