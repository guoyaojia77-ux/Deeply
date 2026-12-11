cmake_minimum_required(VERSION 3.22.1)
project(deeply_shield LANGUAGES CXX)

add_library(deeply_shield SHARED deeply_shield.cpp)

target_compile_features(deeply_shield PRIVATE cxx_std_17)
target_compile_options(deeply_shield PRIVATE
    -O2
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    -fno-rtti
    -fno-exceptions
    -ffunction-sections
    -fdata-sections
)
target_link_options(deeply_shield PRIVATE
    -Wl,--gc-sections
    -Wl,--strip-all
)
