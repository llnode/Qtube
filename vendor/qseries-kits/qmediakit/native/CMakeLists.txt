cmake_minimum_required(VERSION 3.16)
project(qmediakit_native LANGUAGES CXX)

add_library(qmediakit_headers INTERFACE)
target_include_directories(qmediakit_headers INTERFACE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_compile_features(qmediakit_headers INTERFACE cxx_std_17)

add_library(qmediakit_mpv_shim STATIC
    src/mpv_ohcodec_shim.cpp
)
target_compile_features(qmediakit_mpv_shim PRIVATE cxx_std_17)
