// Link contract smoke test for the public wg3d SDK drop.
//
// This proves two things independently of the engine build system:
//   1. the public header compiles in a consumer translation unit;
//   2. the shipped libwg3d.so loads at runtime and exports the C ABI v1
//      entry points with the expected version identity.
//
// It is deliberately a runtime dlopen test, not a link-time test: the public
// repository carries the compiled artifact, and consumers resolve it by path.

#include <dlfcn.h>

#include <cstdio>
#include <cstring>

#include "wg3d/c_api.h"
#include "wg3d/version.h"

namespace {

template <typename T>
T Resolve(void* handle, const char* name) {
    void* symbol = dlsym(handle, name);
    if (symbol == nullptr) {
        std::fprintf(stderr, "missing symbol: %s\n", name);
    }
    return reinterpret_cast<T>(symbol);
}

}  // namespace

int main(int argc, char** argv) {
    const char* library = argc > 1 ? argv[1] : "./libwg3d.so";
    void* handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        std::fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }

    using VersionString = const char* (*)();
    using VersionInt = int32_t (*)();
    using DescCreate = wg3d_scene_desc* (*)();
    using DescDestroy = void (*)(wg3d_scene_desc*);
    using DescCount = int32_t (*)(const wg3d_scene_desc*);
    using DescAdd = int32_t (*)(wg3d_scene_desc*, const wg3d_scene_object*);
    using DescGet = int32_t (*)(const wg3d_scene_desc*, int32_t, wg3d_scene_object*);

    VersionString versionString = Resolve<VersionString>(handle, "wg3d_c_api_version_string");
    VersionInt versionInt = Resolve<VersionInt>(handle, "wg3d_c_api_version_int");
    VersionInt abiVersion = Resolve<VersionInt>(handle, "wg3d_c_abi_version");
    DescCreate descCreate = Resolve<DescCreate>(handle, "wg3d_scene_desc_create");
    DescDestroy descDestroy = Resolve<DescDestroy>(handle, "wg3d_scene_desc_destroy");
    DescCount descCount = Resolve<DescCount>(handle, "wg3d_scene_desc_object_count");
    DescAdd descAdd = Resolve<DescAdd>(handle, "wg3d_scene_desc_add_object");
    DescGet descGet = Resolve<DescGet>(handle, "wg3d_scene_desc_get_object");

    if (versionString == nullptr || versionInt == nullptr || abiVersion == nullptr ||
        descCreate == nullptr || descDestroy == nullptr || descCount == nullptr ||
        descAdd == nullptr || descGet == nullptr) {
        dlclose(handle);
        return 2;
    }

    const char* reported = versionString();
    if (reported == nullptr || std::strcmp(reported, WG3D_API_VERSION_STRING) != 0) {
        std::fprintf(stderr, "version mismatch: lib=%s header=%s\n",
                     reported == nullptr ? "(null)" : reported,
                     WG3D_API_VERSION_STRING);
        dlclose(handle);
        return 3;
    }
    if (versionInt() != WG3D_API_VERSION) {
        std::fprintf(stderr, "version int mismatch: lib=%d header=%d\n",
                     versionInt(), WG3D_API_VERSION);
        dlclose(handle);
        return 4;
    }
    if (abiVersion() != WG3D_C_ABI_VERSION) {
        std::fprintf(stderr, "C ABI mismatch: lib=%d header=%d\n",
                     abiVersion(), WG3D_C_ABI_VERSION);
        dlclose(handle);
        return 5;
    }

    wg3d_scene_desc* desc = descCreate();
    if (desc == nullptr || descCount(desc) != 0) {
        std::fprintf(stderr, "scene desc create/count failed\n");
        if (desc != nullptr) {
            descDestroy(desc);
        }
        dlclose(handle);
        return 6;
    }

    wg3d_scene_object object{};
    object.name = "link-smoke";
    object.scale = 1.0f;
    object.color[0] = 0.25f;
    object.color[1] = 0.5f;
    object.color[2] = 0.75f;
    object.color[3] = 1.0f;
    if (descAdd(desc, &object) != 1 || descCount(desc) != 1) {
        std::fprintf(stderr, "scene desc add failed\n");
        descDestroy(desc);
        dlclose(handle);
        return 7;
    }

    wg3d_scene_object readback{};
    if (descGet(desc, 0, &readback) != 1 || readback.name == nullptr ||
        std::strcmp(readback.name, "link-smoke") != 0) {
        std::fprintf(stderr, "scene desc readback failed\n");
        descDestroy(desc);
        dlclose(handle);
        return 8;
    }

    descDestroy(desc);
    dlclose(handle);

    std::printf("SUCCESS\n");
    std::printf("  library: %s\n", library);
    std::printf("  wg3d C API: %s (%d), C ABI: %d\n", reported, versionInt(), abiVersion());
    return 0;
}
