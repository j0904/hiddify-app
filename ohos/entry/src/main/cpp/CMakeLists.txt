# libhiddify_napi.so = napi_init.cpp + the Go core
#
# The core is produced by scripts/ohos/build_core_ohos.sh, which needs the OHOS native SDK and
# hiddify-core/platform/ohos. It is not committed.
#
# Two forms of the core exist, and the difference matters on device:
#   libhiddifycore.so  (-buildmode=c-shared)   a DSO that can be dlopen'ed
#   libhiddifycore.a   (-buildmode=c-archive)  meant to be linked into an executable
# A Go c-archive inside a dlopen'ed .so dies with "initial-exec TLS resolves to dynamic
# definition", which is what HarmonyOS reports when the ArkTS module is loaded. So the .so is
# preferred, and the archive is only a fallback for hosts that link it statically.
#
# Without either, the module is built from stub.cpp: the app runs, and every call into the core
# fails with "hiddify-core has no HarmonyOS build yet". That keeps the UI milestone reachable
# without pretending the core works.
cmake_minimum_required(VERSION 3.5.0)
project(hiddify_napi)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})
set(CORE_SO ${NATIVERENDER_ROOT_PATH}/third_party/libhiddifycore.so)
set(CORE_ARCHIVE ${NATIVERENDER_ROOT_PATH}/third_party/libhiddifycore.a)
# Built with the OHOS clang from the sqlite amalgamation (see scripts/ohos/build_sqlite_ohos.sh).
# drift/sqlite3 loads it by name, so it has to sit next to the app's other libraries.
set(SQLITE_SO ${NATIVERENDER_ROOT_PATH}/third_party/libsqlite3.so)

include_directories(
    ${NATIVERENDER_ROOT_PATH}
    ${NATIVERENDER_ROOT_PATH}/third_party
)

if(EXISTS ${CORE_SO})
    add_library(hiddify_napi SHARED napi_init.cpp)

    target_link_libraries(hiddify_napi PUBLIC
        libace_napi.z.so
        libhilog_ndk.z.so
        ${CORE_SO}
        dl
        m
        pthread
    )
    # The core is loaded from the same directory as this module.
    set_target_properties(hiddify_napi PROPERTIES
        BUILD_RPATH "$ORIGIN"
        INSTALL_RPATH "$ORIGIN"
        LINK_FLAGS "-Wl,-rpath,'$ORIGIN'"
    )
    # hvigor packages the .so files that end up next to the target, so the core is copied there.
    add_custom_command(TARGET hiddify_napi POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CORE_SO} $<TARGET_FILE_DIR:hiddify_napi>/libhiddifycore.so)
elseif(EXISTS ${CORE_ARCHIVE})
    add_library(hiddify_napi SHARED napi_init.cpp)

    target_link_libraries(hiddify_napi PUBLIC
        libace_napi.z.so
        libhilog_ndk.z.so
        ${CORE_ARCHIVE}
        dl
        m
        pthread
    )
else()
    message(WARNING
        "no libhiddifycore.{so,a}: building the stub core. "
        "Run OHOS_SDK=<sdk> ./scripts/ohos/build_core_ohos.sh --napi "
        "(see docs/ohos/PORT.md §5).")
    add_library(hiddify_napi SHARED stub.cpp)

    target_link_libraries(hiddify_napi PUBLIC
        libace_napi.z.so
        libhilog_ndk.z.so
    )
endif()

if(EXISTS ${SQLITE_SO})
    add_custom_command(TARGET hiddify_napi POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different ${SQLITE_SO} $<TARGET_FILE_DIR:hiddify_napi>/libsqlite3.so)
else()
    message(WARNING "third_party/libsqlite3.so is missing: drift will fail to open its database. "
                    "Run ./scripts/ohos/build_sqlite_ohos.sh.")
endif()
