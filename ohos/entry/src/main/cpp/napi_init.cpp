/*
 * NAPI module: the only bridge between ArkTS and the Go core.
 *
 * Built by scripts/ohos/build_core_ohos.sh --napi, or by the HAP build through CMakeLists.txt,
 * which links third_party/libhiddifycore.a (a Go c-archive, see docs/ohos/PORT.md §5).
 *
 * C ABI exported by the Go side (hiddify-core/platform/ohos):
 *
 *   char* HiddifySetup(char* json);                  "" on success, error text otherwise
 *   char* HiddifyStart(char* path, char* name);      same
 *   void  HiddifyStop(void);
 *   char* HiddifyGetServerPublicKey(void);           PEM
 *   void  HiddifySetTunFd(int fd);                   the fd the extension created
 *   void  HiddifySetHost(void (*protect)(int), void (*log)(const char*));
 *   void  HiddifyFree(char* s);                      frees every string above
 *
 * Two directions of call, two thread models:
 *   JS -> Go: plain synchronous calls (the JS thread blocks, which is what the Dart side expects).
 *   Go -> JS: protect()/log() arrive on Go threads, so they are marshalled onto the JS thread with
 *             a threadsafe function. Never call JS directly from a Go goroutine.
 */

#include <napi/native_api.h>
#include <hilog/log.h>

#include <cstdlib>
#include <cstring>
#include <string>

#include "libhiddifycore.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0000
#define LOG_TAG "HiddifyNapi"

namespace {

napi_threadsafe_function g_protect_tsfn = nullptr;
napi_threadsafe_function g_log_tsfn = nullptr;

std::string ReadString(napi_env env, napi_value value) {
  size_t length = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) {
    return std::string();
  }
  std::string out(length, '\0');
  size_t written = 0;
  napi_get_value_string_utf8(env, value, &out[0], length + 1, &written);
  out.resize(written);
  return out;
}

napi_value MakeString(napi_env env, const char* text) {
  napi_value result = nullptr;
  napi_create_string_utf8(env, text == nullptr ? "" : text, NAPI_AUTO_LENGTH, &result);
  return result;
}

/** Takes ownership of a Go-allocated string, returns it to JS and frees it. */
napi_value TakeOwnedString(napi_env env, char* owned) {
  napi_value result = MakeString(env, owned);
  if (owned != nullptr) {
    HiddifyFree(owned);
  }
  return result;
}

// --- Go -> JS ----------------------------------------------------------------------------

struct LogMessage {
  char* text;
};

void ProtectOnJsThread(napi_env env, napi_value js_cb, void* context, void* data) {
  if (env == nullptr || js_cb == nullptr || data == nullptr) {
    return;
  }
  int fd = *static_cast<int*>(data);
  std::free(data);
  napi_value arg = nullptr;
  napi_create_int32(env, fd, &arg);
  napi_value undefined = nullptr;
  napi_get_undefined(env, &undefined);
  napi_call_function(env, undefined, js_cb, 1, &arg, nullptr);
}

void LogOnJsThread(napi_env env, napi_value js_cb, void* context, void* data) {
  if (env == nullptr || js_cb == nullptr || data == nullptr) {
    return;
  }
  LogMessage* message = static_cast<LogMessage*>(data);
  napi_value arg = MakeString(env, message->text);
  std::free(message->text);
  std::free(message);
  napi_value undefined = nullptr;
  napi_get_undefined(env, &undefined);
  napi_call_function(env, undefined, js_cb, 1, &arg, nullptr);
}

/** Called on a Go goroutine: sockets the core opens itself must bypass the tunnel. */
void HostProtect(int fd) {
  if (g_protect_tsfn == nullptr) {
    return;
  }
  int* payload = static_cast<int*>(std::malloc(sizeof(int)));
  if (payload == nullptr) {
    return;
  }
  *payload = fd;
  // Blocking: the core is about to connect() this fd, and an unprotected socket is routed back
  // into the tunnel it just created. Waiting until ArkTS has issued the protect is the difference
  // between a working proxy and "connection reset by peer".
  if (napi_call_threadsafe_function(g_protect_tsfn, payload, napi_tsfn_blocking) != napi_ok) {
    std::free(payload);
  }
}

/** Called on a Go goroutine: one core log line. */
void HostLog(const char* line) {
  if (g_log_tsfn == nullptr) {
    return;
  }
  LogMessage* message = static_cast<LogMessage*>(std::malloc(sizeof(LogMessage)));
  if (message == nullptr) {
    return;
  }
  message->text = strdup(line == nullptr ? "" : line);
  if (message->text == nullptr) {
    std::free(message);
    return;
  }
  if (napi_call_threadsafe_function(g_log_tsfn, message, napi_tsfn_nonblocking) != napi_ok) {
    std::free(message->text);
    std::free(message);
  }
}

napi_value CreateThreadsafeFunction(napi_env env, napi_value js_cb, const char* name,
                                    napi_threadsafe_function_call_js call_js) {
  napi_value resource_name = MakeString(env, name);
  napi_threadsafe_function tsfn = nullptr;
  napi_status status = napi_create_threadsafe_function(env, js_cb, nullptr, resource_name, 0, 1,
                                                       nullptr, nullptr, nullptr, call_js, &tsfn);
  if (status != napi_ok) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "cannot create %{public}s tsfn", name);
    return nullptr;
  }
  napi_value wrapper = nullptr;
  napi_create_external(env, tsfn, nullptr, nullptr, &wrapper);
  return wrapper;
}

// --- the module surface ------------------------------------------------------------------

napi_value Setup(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  if (argc < 1) {
    return MakeString(env, "setup: missing options");
  }
  std::string json = ReadString(env, argv[0]);
  char* error = HiddifySetup(const_cast<char*>(json.c_str()));
  return TakeOwnedString(env, error);
}

napi_value Start(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  if (argc < 2) {
    return MakeString(env, "start: missing config path");
  }
  std::string path = ReadString(env, argv[0]);
  std::string name = ReadString(env, argv[1]);
  char* error = HiddifyStart(const_cast<char*>(path.c_str()), const_cast<char*>(name.c_str()));
  return TakeOwnedString(env, error);
}

napi_value Stop(napi_env env, napi_callback_info info) {
  HiddifyStop();
  return nullptr;
}

napi_value GetServerPublicKey(napi_env env, napi_callback_info info) {
  return TakeOwnedString(env, HiddifyGetServerPublicKey());
}

napi_value SetDefaultInterface(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  std::string name;
  std::string addresses;
  if (argc >= 1) {
    name = ReadString(env, argv[0]);
  }
  if (argc >= 2) {
    addresses = ReadString(env, argv[1]);
  }
  HiddifySetDefaultInterface(const_cast<char*>(name.c_str()), const_cast<char*>(addresses.c_str()));
  return nullptr;
}

napi_value SetTunFd(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  int32_t fd = -1;
  if (argc >= 1) {
    napi_get_value_int32(env, argv[0], &fd);
  }
  HiddifySetTunFd(fd);
  return nullptr;
}

napi_value SetHost(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = {nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  napi_valuetype type = napi_undefined;
  if (argc >= 1) {
    napi_typeof(env, argv[0], &type);
  }
  if (type != napi_function) {
    napi_throw_type_error(env, nullptr, "setHost: protect must be a function");
    return nullptr;
  }
  napi_value wrapper = CreateThreadsafeFunction(env, argv[0], "hiddify_protect", ProtectOnJsThread);
  if (wrapper != nullptr) {
    napi_threadsafe_function tsfn = nullptr;
    napi_get_value_external(env, wrapper, reinterpret_cast<void**>(&tsfn));
    g_protect_tsfn = tsfn;
  }

  type = napi_undefined;
  if (argc >= 2) {
    napi_typeof(env, argv[1], &type);
  }
  if (type == napi_function) {
    napi_value logWrapper = CreateThreadsafeFunction(env, argv[1], "hiddify_log", LogOnJsThread);
    if (logWrapper != nullptr) {
      napi_threadsafe_function tsfn = nullptr;
      napi_get_value_external(env, logWrapper, reinterpret_cast<void**>(&tsfn));
      g_log_tsfn = tsfn;
    }
  }

  HiddifySetHost(HostProtect, HostLog);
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

extern "C" __attribute__((constructor)) void RegisterHiddifyNapiModule(void) {
  napi_module_register(&g_module);
}
