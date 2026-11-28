cmake_minimum_required(VERSION 3.16)
project(QtubePlayer LANGUAGES CXX)

set(QTUBE_MPV_LIBRARY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/mpv/libqtube_mpv.so")
if(NOT EXISTS "${QTUBE_MPV_LIBRARY}")
  message(FATAL_ERROR "Run ./tools/fetch-mpv.sh from the Qtube project root before building.")
endif()

add_library(qtube_player SHARED mpv_bridge.cpp)
target_compile_features(qtube_player PRIVATE cxx_std_17)
target_link_libraries(qtube_player PRIVATE ace_napi.z hilog_ndk.z dl)

add_library(qtube_mpv_shim SHARED mpv_ohcodec_shim.cpp)
add_dependencies(qtube_player qtube_mpv_shim)
add_custom_command(TARGET qtube_player POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${QTUBE_MPV_LIBRARY}"
    "$<TARGET_FILE_DIR:qtube_player>/libqtube_mpv.so")
