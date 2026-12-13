# WhaleGirl 3D Engine — Additional Permission for Shuyuan-AgentOS (v3)

> 本文件是 Shuyuan-AgentOS 仓库保存的项目级授权副本，**v3（2026-12-13）**，取代此前的 v2/v1 副本。正文与引擎仓库 `LICENSE-GRANT-Shuyuan-AgentOS.md` 一致；如有出入，以引擎仓库版本为准。
> 要点：v3 允许在**私有 Adapter Repository** 中修改引擎源码，但本项目**公开仓库**只放公共头、编译产物、自研桥接声明与修改清单，不放引擎源码、patch 集或 diff。
> 本项目的 Apache-2.0 不适用于 WhaleGirl3DEngine。引擎许可证原文见 `THIRD_PARTY_WHALEGIRL3DENGINE-LICENSE.txt`，第三方组件声明见 `THIRD_PARTY_WHALEGIRL3DENGINE-THIRD_PARTY_NOTICES.txt`。

Copyright (c) 2026 cnbprd. All rights reserved.

This Additional Permission is the separate written permission referenced by the
`LICENSE` of the WhaleGirl3DEngine repository. It applies only to the project
identified below and does not change the license for any other person or
project.

**Version 3, effective 2026-12-13.** It supersedes the versions dated 2026-12-13
(v2) and 2026-12-12 (v1). Releases and binaries distributed under the earlier
versions remain governed by the terms supplied with them; the rights below apply
to work started on or after the effective date.

v3 changes only the contributor and repository boundary: it names a **private
Adapter Repository** as a permitted home for Engine Source modifications, brings
its named contributors inside the definition of Project Contributors, and states
what the Project's public repository may and may not carry. Nothing in v2 is
narrowed except the two clarifications in §4.6 and §7, which make explicit what
was already implied.

## 1. Parties

- **Licensor:** cnbprd, copyright holder of WhaleGirl3DEngine.
- **Grantee:** the Shuyuan-AgentOS project, maintained at
  <https://github.com/cnbprd/Shuyuan-AgentOS>, acting through its maintainers.
- **Project Contributors:** the Grantee's maintainers, employees, and
  individual contractors who write code for the Project under a written
  confidentiality obligation, **plus named contributors of the Adapter
  Repository** (§2). Community contributors who have not been granted source
  access are not Project Contributors.
- **Effective date:** 2026-12-13.

## 2. Definitions

- **Engine** means the WhaleGirl3DEngine repository and its compiled artifacts.
- **Engine Source** means the implementation source of the Engine, including
  `src/`, `tools/`, `tests/`, build scripts, internal headers, shaders, and any
  non-public implementation files.
- **SDK** means the public headers under `include/wg3d/` and the compiled
  libraries or binaries built from the Engine, together with the license and
  notice files supplied with them.
- **Project** means Shuyuan-AgentOS, including its source repository, release
  packages, documentation, and on-device system images.
- **Adapter Repository** means a private repository operated by the Grantee
  whose access is limited to Project Contributors and which holds Engine Source
  modifications, patch sets, and build recipes for the Project. It is part of
  the Project for the purposes of Section 3, but it is not a Distribution
  Channel: nothing in it may be published.
- **Modified Artifacts** means compiled libraries, executables, system
  services, and OS images that the Grantee builds from Engine Source that the
  Grantee has modified for the Project.
- **Authorized Platforms** means OpenHarmony (including LoongArch64 and
  arm64/x86_64 targets), Windows x86_64, and Linux x86_64/arm64.
- **Distribution Channels** means the Project's public repository, release
  packages, application stores, device images, preinstalled builds on devices
  shipped with the Project, and documentation bundles.

## 2.1 Authorized purpose

The permission in Section 3 is granted solely to enable the Project to build,
render, animate, and distribute its own virtual character(s), avatars, desktop
companions, and related Project content inside Shuyuan-AgentOS, including
character previews, UI, system services, demos, and release packages.

This includes the integration work needed to run the Engine as the Project's
presentation layer on OpenHarmony: native window and EGL surface wiring, GLES
shader translation, a NAPI bridge to ArkTS, frame-loop and VSync driving,
context-loss recovery, and low-end fallbacks.

The Project may use its own character models, textures, motions, and other
assets with the Engine. Ownership of those Project assets remains with the
Project; this Additional Permission does not transfer ownership of the Engine
or of the Project's character assets.

This permission does not allow the Project to use the Engine as a
general-purpose 3D engine or SDK for third parties, or to build a competing
engine or SDK.

## 3. Grant

Subject to this Additional Permission, the Licensor grants the Grantee a
non-exclusive, worldwide, royalty-free permission to:

1. reproduce and use the SDK for building and running the Project;
2. link the SDK into the Project and distribute the resulting compiled
   binaries as part of the Project;
3. distribute the SDK, including its public headers and compiled libraries,
   only as an integrated part of the Project, provided that no Engine Source is
   included and all notices are preserved;
4. **access, reproduce, and modify Engine Source** for Project integration on
   the Authorized Platforms, and create derivative works of the Engine for that
   purpose;
5. **build and distribute Modified Artifacts** — including libraries,
   executables, system services and device images — only as an integrated part
   of the Project through the Distribution Channels, provided that no Engine
   Source is distributed and all notices are preserved;
6. **sublicense the rights in items 1–5 to Project Contributors**, under
   written terms no broader than this Additional Permission and only for work on
   the Project. A contributor's rights end when that person stops working on the
   Project;
7. receive read access to the Engine's private repository for named Project
   Contributors on request, subject to the Licensor's account-level access
   control. Access to the repository does not by itself grant distribution
   rights beyond Section 3.

Distribution of compiled Project binaries to end users is permitted as part of
the Project. End users receive no rights to the Engine Source and no rights
beyond those supplied with the Project's binary distribution.

## 4. Conditions

The Grantee must:

1. keep the Engine's copyright notice, `LICENSE`, and this Additional
   Permission with any distributed SDK, Modified Artifact, or Project package
   that contains Engine code;
2. state clearly in the Project's `NOTICE` and third-party notices that the
   Engine is proprietary, is not covered by the Project's Apache-2.0 license,
   and is used under this project-specific permission;
3. ensure that the Project's Apache-2.0 license is not applied to the Engine,
   the SDK, any Engine Source, or any Modified Artifact;
4. mark modifications to Engine Source in the source itself (a short
   `Modified by Shuyuan-AgentOS, <date>` note at the changed site or file
   header) and keep a public-facing list of which Engine modules were modified;
5. not remove or obscure any proprietary, copyright, or license notice;
6. keep the Project's public repository to this boundary: SDK public headers,
   compiled artifacts (including Modified Artifacts), the Project's own bridge
   and interface declarations, and the modification list may be committed
   there; Engine Source, patch sets, and diffs may not. The modification list
   names modules and describes behavior; it does not quote code.

## 5. Restrictions

The Grantee may not:

1. distribute the Engine or SDK on a standalone basis, or as a general-purpose
   engine/SDK for third parties;
2. distribute Engine Source, modified Engine Source, or internal Engine files
   to anyone outside the Project Contributors;
3. sublicense, assign, rent, lease, or transfer the Engine or SDK except as
   expressly permitted in Section 3;
4. relicense the Engine, SDK, or any Modified Artifact under Apache-2.0, MIT, or
   any other license;
5. use the Licensor's names, logos, or trademarks except as required for
   factual attribution;
6. remove or alter copyright, license, or proprietary notices;
7. distribute Modified Artifacts outside the Project, or as a separate product
   whose primary value is the Engine itself.

## 6. Ownership

The Engine and all rights in it remain the Licensor's. Modifications made by
the Project are derivative works of the Engine and remain subject to this
Additional Permission; this document does not transfer ownership of the Engine
or of the Project's modifications. The Project's own characters, art, UI, and
system code remain the Project's property.

## 7. No source publication

No right is granted to publish Engine Source or modified Engine Source, except
to Project Contributors under Section 3.6 for Project work. Engine Source,
patch sets and diffs stay in the Adapter Repository or the Licensor's
repository. The Engine remains proprietary and confidential except for the
rights expressly granted here.

This has one practical consequence the Grantee should plan for: a patch to
Engine Source is itself Engine Source. Contributors without source access
therefore cannot author such patches, and a public read-only mirror of the
source is not created by this permission. Their input takes the form of issue
reports, reproducers, behavioral requirements and test cases against the SDK —
all of which are welcome — and a Project Contributor with source access turns
that input into a change.

## 8. Term and termination

This Additional Permission is effective on the Effective date and continues
until terminated. The Licensor may terminate it if the Grantee materially
breaches its terms and does not cure the breach within 30 days after written
notice. On termination, the Grantee must stop new distribution of the Engine,
SDK, or Modified Artifacts; compiled Project releases already distributed to
end users may remain in use under the terms supplied with those releases.

## 9. Disclaimer

THE ENGINE AND SDK ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE, AND NONINFRINGEMENT. IN NO EVENT SHALL THE
LICENSOR BE LIABLE FOR ANY CLAIM, DAMAGES, OR OTHER LIABILITY ARISING FROM THE
USE OF THE ENGINE OR SDK.

## 10. Miscellaneous

This Additional Permission is the entire permission for the Project and does
not create rights for any other project. It does not change the licenses of
third-party components included in the Engine; see the Engine's
`THIRD_PARTY_NOTICES.txt`. It grants no patent license and no trademark license
beyond factual attribution. This document records a project-scoped permission
and is not a substitute for independent legal advice.

Issued by the copyright holder:

**cnbprd**  
2026-12-13