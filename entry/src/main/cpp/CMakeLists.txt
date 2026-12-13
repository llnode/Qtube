cmake_minimum_required(VERSION 3.16)
project(QtubePlayer LANGUAGES CXX)

set(QTUBE_MPV_LIBRARY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/mpv/libqtube_mpv.so")
if(NOT EXISTS "${QTUBE_MPV_LIBRARY}")
  message(FATAL_ERROR "Run ./tools/fetch-mpv.sh from the Qtube project root before building.")
endif()

add_library(qtube_player SHARED mpv_bridge.cpp)
target_compile_features(qtube_player PRIVATE cxx_std_17)
target_link_libraries(qtube_player PRIVATE ace_napi.z hilog_ndk.z native_media_codecbase dl)

add_library(qtube_mpv_shim SHARED mpv_ohcodec_shim.cpp)
add_dependencies(qtube_player qtube_mpv_shim)
add_custom_command(TARGET qtube_player POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${QTUBE_MPV_LIBRARY}"
    "$<TARGET_FILE_DIR:qtube_player>/libqtube_mpv.so")

add_library(qtube_live_solver SHARED third_party/live_solver/cipher_jsvm_napi.cpp)
target_compile_features(qtube_live_solver PRIVATE cxx_std_17)
find_library(QTUBE_DEVICE_SECURITY libdevice_security_mode.z.so)
if(QTUBE_DEVICE_SECURITY)
  target_link_libraries(qtube_live_solver PRIVATE ace_napi.z hilog_ndk.z jsvm ${QTUBE_DEVICE_SECURITY})
else()
  target_link_libraries(qtube_live_solver PRIVATE ace_napi.z hilog_ndk.z jsvm)
  target_compile_definitions(qtube_live_solver PRIVATE YOURPIPE_NO_DEVICE_SECURITY_MODE=1)
endif()

# Native SSH2 client (libssh2 + mbedTLS + zlib) for direct phone->VPS guided deployment & auto-upgrade
set(QTUBE_SSH2_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/ssh2")
add_library(qtube_ssh SHARED ssh_client.cpp)
target_compile_features(qtube_ssh PRIVATE cxx_std_17)
target_include_directories(qtube_ssh PRIVATE "${QTUBE_SSH2_DIR}/include")
target_link_options(qtube_ssh PRIVATE "-Wl,--gc-sections")
target_link_libraries(qtube_ssh PRIVATE
  "${QTUBE_SSH2_DIR}/lib/libssh2.a"
  "${QTUBE_SSH2_DIR}/lib/libmbedcrypto.a"
  "${QTUBE_SSH2_DIR}/lib/libeverest.a"
  "${QTUBE_SSH2_DIR}/lib/libp256m.a"
  z
  ace_napi.z
  hilog_ndk.z)
