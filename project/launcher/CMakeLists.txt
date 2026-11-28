# UnhollowedLauncher.exe: the settings window that starts the game through PLAY.bat (launcher.cpp).
# Plain Win32 + GDI, nothing to install. Built with the game and copied next to PLAY.bat, where it finds
# the game and keeps launcher.ini. Also builds on its own (a quick test of the window):
#   cmake -S project/launcher -B <dir> -G Ninja && ninja -C <dir>
cmake_minimum_required(VERSION 3.21)
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    project(UnhollowedLauncher LANGUAGES CXX)
endif()

add_executable(UnhollowedLauncher WIN32 launcher.cpp launcher.rc)
set_target_properties(UnhollowedLauncher PROPERTIES CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON)
target_compile_definitions(UnhollowedLauncher PRIVATE UNICODE _UNICODE _CRT_SECURE_NO_WARNINGS)
target_compile_options(UnhollowedLauncher PRIVATE /O2)
target_link_libraries(UnhollowedLauncher PRIVATE comctl32 uxtheme shell32 user32 gdi32)
# launcher.rc carries the manifest (modern controls, DPI awareness); no second one from the linker.
target_link_options(UnhollowedLauncher PRIVATE /MANIFEST:NO)

# Next to PLAY.bat, on every build. An open launcher locks its exe: then this says so and the build goes on.
set(UH_LAUNCHER_DEST "${CMAKE_CURRENT_SOURCE_DIR}/../.." CACHE PATH "Where the launcher is copied (next to PLAY.bat)")
add_custom_target(UnhollowedLauncher_copy ALL
    COMMAND "${CMAKE_COMMAND}" "-DSRC=$<TARGET_FILE:UnhollowedLauncher>" "-DDST=${UH_LAUNCHER_DEST}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/copy_to_root.cmake"
    DEPENDS UnhollowedLauncher
    VERBATIM)
