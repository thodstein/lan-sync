#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

class PcmPlayer;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject &project);
  virtual ~FlutterWindow();

protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // MethodChannel "lan_sync/native": free disk space (GetDiskFreeSpaceExW).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      native_channel_;

  // MethodChannel "lan_sync/clipboard": текст, изображения (BMP/PNG) и файлы
  // (CF_HDROP) системного буфера обмена.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      clipboard_channel_;

  // Потоковый PCM16-плеер голосового звонка (WinMM waveOut).
  std::unique_ptr<PcmPlayer> pcm_player_;
};

#endif // RUNNER_FLUTTER_WINDOW_H_
