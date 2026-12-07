#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <iostream>
#include <shlobj.h>

void RegisterBeeBridgeReturnIfNeeded() {
  constexpr wchar_t scheme[] = L"readyagent-community";
  constexpr wchar_t user_key[] = L"Software\\Classes\\readyagent-community";
  constexpr wchar_t handler[] = L"shell\\open\\command";
  constexpr wchar_t owner[] = L"ReadyAgentPortableHandler";
  // An installed copy registers in HKLM. Drop only our temporary override on
  // the first launch after installation. Preserve unrelated user associations.
  DWORD marker = 0;
  DWORD size = sizeof(marker);
  const bool owned =
      RegGetValueW(HKEY_CURRENT_USER, user_key, owner, RRF_RT_REG_DWORD,
                   nullptr, &marker, &size) == ERROR_SUCCESS && marker == 1;
  if (RegGetValueW(HKEY_LOCAL_MACHINE,
                   L"Software\\Classes\\readyagent-community\\shell\\open\\command",
                   nullptr, RRF_RT_REG_SZ, nullptr, nullptr, nullptr) == ERROR_SUCCESS) {
    if (owned) {
      RegDeleteKeyW(HKEY_CURRENT_USER, L"Software\\Classes\\readyagent-community\\shell\\open\\command");
      RegDeleteKeyW(HKEY_CURRENT_USER, L"Software\\Classes\\readyagent-community\\shell\\open");
      RegDeleteKeyW(HKEY_CURRENT_USER, L"Software\\Classes\\readyagent-community\\shell");
      RegDeleteKeyW(HKEY_CURRENT_USER, user_key);
      SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
    }
    return;
  }
  if (!owned && RegGetValueW(HKEY_CLASSES_ROOT, scheme, L"URL Protocol",
                             RRF_RT_REG_SZ, nullptr, nullptr, nullptr) == ERROR_SUCCESS) return;

  wchar_t executable[32768];
  const DWORD length = GetModuleFileNameW(nullptr, executable, ARRAYSIZE(executable));
  if (!length || length >= ARRAYSIZE(executable)) return;
  const std::wstring command = L"\"" + std::wstring(executable, length) +
                               L"\" --return-from-beebridge";
  HKEY key;
  DWORD disposition;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, user_key, 0, nullptr, REG_OPTION_VOLATILE,
                      KEY_READ | KEY_WRITE, nullptr, &key, &disposition) != ERROR_SUCCESS) return;
  if (disposition == REG_CREATED_NEW_KEY || owned) {
    marker = 1;
    RegSetValueExW(key, owner, 0, REG_DWORD, reinterpret_cast<const BYTE*>(&marker), sizeof(marker));
    const wchar_t label[] = L"URL:ReadyAgent Community";
    HKEY leaf;
    // All children of a volatile key must also be volatile.
    if (RegCreateKeyExW(key, handler, 0, nullptr, REG_OPTION_VOLATILE, KEY_WRITE,
                        nullptr, &leaf, nullptr) == ERROR_SUCCESS) {
      const auto bytes = static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
      if (RegSetValueExW(leaf, nullptr, 0, REG_SZ,
                         reinterpret_cast<const BYTE*>(command.c_str()), bytes) == ERROR_SUCCESS) {
        RegSetValueExW(key, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(label), sizeof(label));
        RegSetValueExW(key, L"URL Protocol", 0, REG_SZ, reinterpret_cast<const BYTE*>(L""), sizeof(wchar_t));
        SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
      }
      RegCloseKey(leaf);
    }
  }
  RegCloseKey(key);
}

void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (freopen_s(&unused, "CONOUT$", "w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (freopen_s(&unused, "CONOUT$", "w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  unsigned int target_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      -1, nullptr, 0, nullptr, nullptr)
    -1; // remove the trailing null character
  int input_length = (int)wcslen(utf16_string);
  std::string utf8_string;
  if (target_length == 0 || target_length > utf8_string.max_size()) {
    return utf8_string;
  }
  utf8_string.resize(target_length);
  int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      input_length, utf8_string.data(), target_length, nullptr, nullptr);
  if (converted_length == 0) {
    return std::string();
  }
  return utf8_string;
}
