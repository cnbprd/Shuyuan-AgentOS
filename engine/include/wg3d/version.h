#pragma once

// Public API version. This is intentionally independent from the release tag:
// a release can contain internal changes without changing the supported API,
// while an API-breaking change must bump the major version.
//
// Version policy:
//   major: removed/renamed public symbol, changed signature, changed semantics
//   minor: new public symbol or new optional field
//   patch: documentation/build/internal fixes only
//
// Pre-1.0: minor versions may still contain experimental changes, but any
// change to the supported surface in API_CONTRACT.md must be called out in the
// release notes.

#define WG3D_API_VERSION_MAJOR 0
#define WG3D_API_VERSION_MINOR 68
#define WG3D_API_VERSION_PATCH 0
#define WG3D_API_VERSION_STRING "0.68.0"

// Integer form for compile-time comparisons: major * 10000 + minor * 100 + patch.
#define WG3D_API_VERSION \
    (WG3D_API_VERSION_MAJOR * 10000 + WG3D_API_VERSION_MINOR * 100 + WG3D_API_VERSION_PATCH)

// Stability markers for headers and individual declarations. P0.1 defines the
// markers and documents the supported surface; header-by-header annotations
// follow in P0.2 without changing the ABI.
#define WG3D_STABLE
#define WG3D_EXPERIMENTAL
#define WG3D_INTERNAL

#if defined(__cplusplus)
namespace wg3d {
inline constexpr int kApiVersionMajor = WG3D_API_VERSION_MAJOR;
inline constexpr int kApiVersionMinor = WG3D_API_VERSION_MINOR;
inline constexpr int kApiVersionPatch = WG3D_API_VERSION_PATCH;
inline constexpr const char* kApiVersionString = WG3D_API_VERSION_STRING;
}  // namespace wg3d
#endif
