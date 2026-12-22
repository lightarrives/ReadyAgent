#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

#ifdef READYAGENT_WEBVIEW_SHUTDOWN
extern "C" __declspec(dllimport) void ReadyAgentShutdownWebView() noexcept;
#endif

namespace {
// Construct before the Flutter window so the engine and all views are
// destroyed before the shared compositor, including on startup failure.
struct PlatformLifetime {
  const HRESULT com = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  ~PlatformLifetime() {
#ifdef READYAGENT_WEBVIEW_SHUTDOWN
    ReadyAgentShutdownWebView();
#endif
    if (SUCCEEDED(com)) ::CoUninitialize();
  }
};
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  constexpr wchar_t kMainWindowMarker[] = L"ReadyAgent.Community.MainWindow";
  auto command_line_arguments = GetCommandLineArguments();
  if (command_line_arguments.size() == 1 &&
      command_line_arguments.front() == "--return-from-beebridge") {
    HWND window = nullptr;
    while ((window = ::FindWindowExW(nullptr, window,
                                    L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr))) {
      if (::GetPropW(window, kMainWindowMarker)) {
        ::ShowWindow(window, ::IsIconic(window) ? SW_RESTORE : SW_SHOW);
        ::SetForegroundWindow(window);
        return EXIT_SUCCESS;
      }
    }
    command_line_arguments.clear();
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  PlatformLifetime platform;

  flutter::DartProject project(L"data");
  // WebView2 preview textures can crash the Windows Impeller renderer.
  // Keep the GPU-backed Skia path until the upstream compatibility is verified.
#ifdef READYAGENT_FLUTTER_HAS_IMPELLER_SWITCH
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
#endif

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"ReadyAgent", origin, size)) {
    return EXIT_FAILURE;
  }
  ::SetPropW(window.GetHandle(), kMainWindowMarker, window.GetHandle());
  RegisterBeeBridgeReturnIfNeeded();
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  return EXIT_SUCCESS;
}
