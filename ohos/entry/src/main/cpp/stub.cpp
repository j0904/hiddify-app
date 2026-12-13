/*
 * Placeholder for libhiddify_napi.so while hiddify-core has no HarmonyOS binding.
 *
 * It exists so the app can be built and run on a device before the core is ported, and it fails
 * loudly: every entry point that needs the core returns an error naming the missing piece, which
 * the Dart side shows as a connection error. It never reports success.
 *
 * CMakeLists.txt links napi_init.cpp + libhiddifycore.a when the archive is present, and this file
 * otherwise. Delete this file once the real binding lands (docs/ohos/PORT.md §5).
 */

#include <napi/native_api.h>
#include <hilog/log.h>

#include <string>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0000
#define LOG_TAG "HiddifyNapiStub"

namespace {

constexpr const char* kNotBuilt =
    "hiddify-core has no HarmonyOS build yet: build libhiddifycore.a with "
    "scripts/ohos/build_core_ohos.sh (needs hiddify-core/platform/ohos)";

napi_value MakeString(napi_env env, const char* text) {
  napi_value result = nullptr;
  napi_create_string_utf8(env, text, NAPI_AUTO_LENGTH, &result);
  return result;
}

napi_value Setup(napi_env env, napi_callback_info info) {
  OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "setup called on the stub core");
  return MakeString(env, kNotBuilt);
}

napi_value Start(napi_env env, napi_callback_info info) {
  return MakeString(env, kNotBuilt);
}

napi_value Stop(napi_env env, napi_callback_info info) {
  return nullptr;
}

napi_value GetServerPublicKey(napi_env env, napi_callback_info info) {
  return MakeString(env, "");
}

napi_value SetTunFd(napi_env env, napi_callback_info info) {
  return nullptr;
}

napi_value SetDefaultInterface(napi_env env, napi_callback_info info) {
  return nullptr;
}

napi_value SetHost(napi_env env, napi_callback_info info) {
  return nullptr;
}

napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor properties[] = {
      {"setup", nullptr, Setup, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"getServerPublicKey", nullptr, GetServerPublicKey, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setTunFd", nullptr, SetTunFd, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setDefaultInterface", nullptr, SetDefaultInterface, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"setHost", nullptr, SetHost, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(properties) / sizeof(properties[0]), properties);
  return exports;
}

napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "hiddify_napi",
    .nm_priv = nullptr,
    .reserved = {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterHiddifyNapiStubModule(void) {
  napi_module_register(&g_module);
}
