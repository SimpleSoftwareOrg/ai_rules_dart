cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "pkg_config_probe_plugin")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "pkg_config_probe_plugin_plugin")

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0 glib-2.0 gio-2.0)
pkg_check_modules(PROBE_DEPS REQUIRED IMPORTED_TARGET
  gtk+-unix-print-3.0
  libpulse>=0.18.4
  epoxy
  libsecret-1>=0.18.4
  custom_probe_pkg >= 1.0
)

pkg_check_modules(APPINDICATOR IMPORTED_TARGET ayatana-appindicator3-0.1)
if(APPINDICATOR_FOUND)
  target_compile_definitions(${PLUGIN_NAME} PRIVATE HAVE_AYATANA)
else()
  pkg_check_modules(APPINDICATOR IMPORTED_TARGET appindicator3-0.1)
endif()

add_library(${PLUGIN_NAME} SHARED
  "pkg_config_probe_plugin.cc"
)

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  PkgConfig::GTK
  PkgConfig::PROBE_DEPS
  PkgConfig::APPINDICATOR
)
