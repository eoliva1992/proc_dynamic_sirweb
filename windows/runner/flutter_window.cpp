#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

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
  clipboard_image_channel_ = ClipboardImageChannel::Register(
      flutter_controller_->engine()->messenger());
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
  clipboard_image_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::ReleaseStuckWinKeys() noexcept {
  if (!flutter_controller_ || !flutter_controller_->view()) {
    return;
  }
  const HWND flutter_hwnd = flutter_controller_->view()->GetNativeWindow();
  if (!flutter_hwnd) {
    return;
  }

  auto release_if_up = [&](UINT vk) {
    // Only synthesize a release if the physical key is currently up. Sending
    // WM_KEYUP to FLUTTERVIEW when Flutter already considers the key up is a
    // benign no-op in Flutter's Win32 KeyEventHandler, whereas sending it when
    // VK_LWIN/VK_RWIN was stranded down by Win+V clears the stuck Meta state.
    if ((GetAsyncKeyState(static_cast<int>(vk)) & 0x8000) != 0) {
      return;
    }
    const UINT scan = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
    const LPARAM keyup_lparam =
        1 | (static_cast<LPARAM>(scan & 0xFF) << 16) |
        (static_cast<LPARAM>(KF_EXTENDED | KF_REPEAT | KF_UP) << 16);
    SendMessageW(flutter_hwnd, WM_KEYUP, vk, keyup_lparam);
  };

  release_if_up(VK_LWIN);
  release_if_up(VK_RWIN);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_ACTIVATE || message == WM_SETFOCUS ||
      message == WM_KILLFOCUS) {
    ReleaseStuckWinKeys();
  }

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
