#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "clipboard_image_channel.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Synthesizes WM_KEYUP for VK_LWIN / VK_RWIN when Windows Clipboard History
  // (Win+V) or another system flyout steals focus before the physical key-up
  // reaches the Flutter child view, preventing stuck Meta modifier state.
  void ReleaseStuckWinKeys() noexcept;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native Win32 clipboard image channel ("sirweb/clipboard_image").
  std::unique_ptr<ClipboardImageChannel> clipboard_image_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
