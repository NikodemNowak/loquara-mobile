cmake_minimum_required(VERSION 3.22.1)
project(loquara_jni LANGUAGES C)

set(LOQUARA_CORE_DIR "${CMAKE_SOURCE_DIR}/../../../../../crates/loquara-core")
set(LOQUARA_CORE_LIB "${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libloquara_core.so")

add_library(loquara_core SHARED IMPORTED)
# Cargo builds the library without a SONAME. Without this flag the linker records the build
# machine's absolute path and the library cannot be loaded on a device.
set_target_properties(loquara_core PROPERTIES
    IMPORTED_LOCATION "${LOQUARA_CORE_LIB}"
    IMPORTED_NO_SONAME TRUE
)

add_library(loquara_jni SHARED loquara_jni.c)
target_include_directories(loquara_jni PRIVATE "${LOQUARA_CORE_DIR}/include")
target_compile_options(loquara_jni PRIVATE -Wall -Wextra -Wconversion -Wshadow -Wstrict-prototypes -Werror)
target_link_libraries(loquara_jni loquara_core log)
