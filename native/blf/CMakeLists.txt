cmake_minimum_required(VERSION 3.16)
project(omarchy_blf C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

find_package(PkgConfig REQUIRED)
pkg_check_modules(LIBXML2 REQUIRED IMPORTED_TARGET libxml-2.0)
pkg_check_modules(LIBRE REQUIRED IMPORTED_TARGET libre)
pkg_check_modules(LIBBARESIP REQUIRED IMPORTED_TARGET libbaresip)

add_library(omarchy_blf MODULE
    blf.c
    dialog_info.c
)

set_target_properties(omarchy_blf PROPERTIES
    PREFIX ""
    SUFFIX ".so"
)

target_compile_options(omarchy_blf PRIVATE
    -Wall -Wextra -Werror=implicit-function-declaration
    -fstack-protector-strong
)
target_link_options(omarchy_blf PRIVATE -Wl,-z,relro,-z,now)
target_link_libraries(omarchy_blf PRIVATE
    PkgConfig::LIBBARESIP
    PkgConfig::LIBRE
    PkgConfig::LIBXML2
)

include(GNUInstallDirs)
if(NOT DEFINED BARESIP_MODULE_DIR)
    set(BARESIP_MODULE_DIR "${CMAKE_INSTALL_LIBDIR}/baresip/modules")
endif()

install(TARGETS omarchy_blf
    LIBRARY DESTINATION "${BARESIP_MODULE_DIR}"
)

include(CTest)
if(BUILD_TESTING)
    add_executable(dialog_info_test
        tests/dialog_info_test.c
        dialog_info.c
    )
    target_include_directories(dialog_info_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
    target_compile_options(dialog_info_test PRIVATE
        -Wall -Wextra -Werror=implicit-function-declaration
        -fstack-protector-strong
        -UNDEBUG
    )
    target_link_options(dialog_info_test PRIVATE -Wl,-z,relro,-z,now)
    target_link_libraries(dialog_info_test PRIVATE PkgConfig::LIBXML2)
    add_test(NAME dialog_info_test COMMAND dialog_info_test)
endif()
