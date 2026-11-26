# cmake -DSRC=<built launcher> -DDST=<folder with PLAY.bat> -P copy_to_root.cmake
file(COPY_FILE "${SRC}" "${DST}/UnhollowedLauncher.exe" RESULT r ONLY_IF_DIFFERENT)
if(r)
    message(WARNING "UnhollowedLauncher.exe was not copied next to PLAY.bat (${r}); close the launcher and build again.")
endif()
