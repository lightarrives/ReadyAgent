# flutter_inappwebview_windows 0.6.0 owns the compositor in DLL statics.
# Compile a build-local copy of its manager, leaving the pub cache untouched.
# Revisit on plugin upgrades (flutter_inappwebview issue 2733).
function(readyagent_webview_shutdown plugin)
  get_target_property(root ${plugin} SOURCE_DIR)
  get_target_property(sources ${plugin} SOURCES)
  set(manager "in_app_webview/in_app_webview_manager.cpp")
  set(input "${root}/${manager}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${input}")
  file(READ "${input}" manager_source)
  set(anchor "if (!rohelper_) {")
  string(FIND "${manager_source}" "${anchor}" position)
  if(position EQUAL -1 OR NOT manager IN_LIST sources)
    message(FATAL_ERROR "Review WebView shutdown support for the updated Windows plugin")
  endif()

  # Register inside the constructor so the callback can clear private static
  # members. It captures no manager: the last engine is already gone at exit.
  string(REPLACE "${anchor}" [=[if (!rohelper_) {
      readyagent_shutdown = []() noexcept {
        valid_ = false;
        compositor_ = nullptr;
        graphics_context_.reset();
        ShutdownDispatcher(dispatcher_queue_controller_.get());
        dispatcher_queue_controller_ = nullptr;
        rohelper_.reset();
      };]=] manager_source "${manager_source}")
  set(output "${CMAKE_CURRENT_BINARY_DIR}/readyagent_webview_manager.cpp")
  configure_file(webview_manager.cpp.in "${output}" @ONLY)
  list(REMOVE_ITEM sources "${manager}")
  set_property(TARGET ${plugin} PROPERTY SOURCES "${sources};${output}")
  target_include_directories(${plugin} PRIVATE "${root}/in_app_webview")
  target_compile_definitions(${BINARY_NAME} PRIVATE READYAGENT_WEBVIEW_SHUTDOWN)
endfunction()

readyagent_webview_shutdown(flutter_inappwebview_windows_plugin)
