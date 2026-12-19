include(GNUInstallDirs)
include(CMakePackageConfigHelpers)

add_library(regilite INTERFACE)
add_library(regilite::regilite ALIAS regilite)

target_include_directories(regilite INTERFACE
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/src>
    $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>
)
target_compile_features(regilite INTERFACE cxx_std_23)

set(regilite_cmake_install_dir "${CMAKE_INSTALL_LIBDIR}/cmake/regilite")
install(TARGETS regilite
    EXPORT regiliteTargets
)

configure_package_config_file(
    cmake/regiliteConfig.cmake.in
    "${CMAKE_CURRENT_BINARY_DIR}/regiliteConfig.cmake"
    INSTALL_DESTINATION "${regilite_cmake_install_dir}"
)

export(EXPORT regiliteTargets
    FILE "${CMAKE_CURRENT_BINARY_DIR}/regiliteTargets.cmake"
    NAMESPACE regilite::
)

install(DIRECTORY src/
    DESTINATION "${CMAKE_INSTALL_INCLUDEDIR}"
    FILES_MATCHING PATTERN "*.hpp"
)
install(EXPORT regiliteTargets
    FILE regiliteTargets.cmake
    NAMESPACE regilite::
    DESTINATION "${regilite_cmake_install_dir}"
)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/regiliteConfig.cmake"
    DESTINATION "${regilite_cmake_install_dir}"
)

if(REGILITE_BUILD_TESTS)
    find_package(CppUTest REQUIRED)
    add_subdirectory(tests)
endif()