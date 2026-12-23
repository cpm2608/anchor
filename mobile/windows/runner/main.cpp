#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstdio>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

static bool ForwardOidcCallback(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (arg.rfind("anchor://", 0) == 0) {
      wchar_t temp_dir[MAX_PATH];
      DWORD len = ::GetTempPathW(MAX_PATH, temp_dir);
      if (len == 0 || len >= MAX_PATH) {
        return true;
      }
      std::wstring target = std::wstring(temp_dir) + L"anchor_oidc_callback.url";
      std::wstring staging = target + L".tmp";
      FILE* f = nullptr;
      if (_wfopen_s(&f, staging.c_str(), L"wb") == 0 && f != nullptr) {
        std::fwrite(arg.data(), 1, arg.size(), f);
        std::fclose(f);
        ::MoveFileExW(staging.c_str(), target.c_str(),
                      MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
      }
      return true;
    }
  }
  return false;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  if (ForwardOidcCallback(command_line_arguments)) {
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"anchor", origin, size)) {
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
