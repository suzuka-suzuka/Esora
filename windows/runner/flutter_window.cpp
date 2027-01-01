#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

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
  SetupWindowChannel();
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
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetupWindowChannel() {
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "esora/window",
          &flutter::StandardMethodCodec::GetInstance());

  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HWND hwnd = GetHandle();
        if (!hwnd) {
          result->Success();
          return;
        }
        const std::string& method = call.method_name();
        if (method == "startDragging") {
          POINT pt{};
          GetCursorPos(&pt);
          result->Success();
          ReleaseCapture();
          PostMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION,
                      MAKELPARAM(pt.x, pt.y));
        } else if (method == "minimize") {
          ShowWindow(hwnd, SW_MINIMIZE);
          result->Success();
        } else if (method == "toggleMaximize") {
          result->Success();
          // Use the same path as the system menu, outside the channel callback.
          PostMessage(hwnd, WM_SYSCOMMAND,
                      IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE, 0);
        } else if (method == "close") {
          result->Success();
          PostMessage(hwnd, WM_CLOSE, 0, 0);
        } else if (method == "showSystemMenu") {
          result->Success();
          ShowSystemMenu();
        } else if (method == "getState") {
          last_maximized_ = IsZoomed(hwnd) != FALSE;
          last_focused_ = GetActiveWindow() == hwnd;
          flutter::EncodableMap state = {
              {flutter::EncodableValue("maximized"),
               flutter::EncodableValue(last_maximized_)},
              {flutter::EncodableValue("focused"),
               flutter::EncodableValue(last_focused_)},
          };
          result->Success(flutter::EncodableValue(std::move(state)));
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::NotifyWindowState() {
  if (!window_channel_) {
    return;
  }
  flutter::EncodableMap state = {
      {flutter::EncodableValue("maximized"),
       flutter::EncodableValue(last_maximized_)},
      {flutter::EncodableValue("focused"),
       flutter::EncodableValue(last_focused_)},
  };
  window_channel_->InvokeMethod(
      "stateChanged",
      std::make_unique<flutter::EncodableValue>(std::move(state)));
}

void FlutterWindow::ShowSystemMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  HMENU menu = GetSystemMenu(hwnd, FALSE);
  if (!menu) {
    return;
  }
  const bool maximized = IsZoomed(hwnd) != FALSE;
  EnableMenuItem(menu, SC_RESTORE,
                 MF_BYCOMMAND | (maximized ? MF_ENABLED : MF_GRAYED));
  EnableMenuItem(menu, SC_MOVE,
                 MF_BYCOMMAND | (maximized ? MF_GRAYED : MF_ENABLED));
  EnableMenuItem(menu, SC_SIZE,
                 MF_BYCOMMAND | (maximized ? MF_GRAYED : MF_ENABLED));
  EnableMenuItem(menu, SC_MINIMIZE, MF_BYCOMMAND | MF_ENABLED);
  EnableMenuItem(menu, SC_MAXIMIZE,
                 MF_BYCOMMAND | (maximized ? MF_GRAYED : MF_ENABLED));
  EnableMenuItem(menu, SC_CLOSE, MF_BYCOMMAND | MF_ENABLED);

  POINT pt{};
  GetCursorPos(&pt);
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y,
                            0, hwnd, nullptr);
  if (cmd != 0) {
    PostMessage(hwnd, WM_SYSCOMMAND, static_cast<WPARAM>(cmd), 0);
  }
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
    case WM_SYSCOMMAND: {
      // Let Windows handle placement, snap state and the restore rectangle.
      // Only cover the transition between normal and maximized, never minimize.
      const auto command = wparam & 0xfff0;
      if (command != (IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE) ||
          !flutter_controller_ || waiting_for_resize_frame_ ||
          !BeginResizePreview()) {
        break;
      }
      const LRESULT result =
          Win32Window::MessageHandler(hwnd, message, wparam, lparam);
      // Register after WM_SIZE has reached the view. A frame already in flight
      // when the button was pressed could still have the old dimensions.
      if (flutter_controller_) {
        waiting_for_resize_frame_ = true;
        flutter_controller_->engine()->SetNextFrameCallback([this]() {
          waiting_for_resize_frame_ = false;
          EndResizePreview();
        });
        flutter_controller_->ForceRedraw();
      }
      return result;
    }
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_ACTIVATE: {
      const bool focused = LOWORD(wparam) != WA_INACTIVE;
      if (focused != last_focused_) {
        last_focused_ = focused;
        NotifyWindowState();
      }
      break;
    }
    case WM_SIZE: {
      if (wparam != SIZE_MINIMIZED) {
        const bool maximized =
            (wparam == SIZE_MAXIMIZED) || (IsZoomed(hwnd) != FALSE);
        if (maximized != last_maximized_) {
          last_maximized_ = maximized;
          NotifyWindowState();
        }
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
