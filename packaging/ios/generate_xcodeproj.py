#!/usr/bin/env python3
"""Deterministic, zero-dependency Xcode project generator for RemoteDesk iOS."""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import struct
import sys
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path

REQUIRED_FRAMEWORKS = [
    "Metal",
    "MetalKit",
    "VideoToolbox",
    "AudioToolbox",
    "AVFoundation",
    "CoreMedia",
    "CoreVideo",
    "CoreAudio",
    "UIKit",
    "SwiftUI",
    "Network",
    "Security",
    "CryptoKit",
    "SystemConfiguration",
]

REQUIRED_SYSTEM_LIBS = ["-lc++", "-lresolv", "-lz"]

APPICON_FILENAME = "AppIcon-1024.png"
APPICON_SIZE = 1024


def oid(key: str) -> str:
    """Return a deterministic 24-character uppercase hex Xcode object identifier."""
    return hashlib.sha1(key.encode("utf-8")).hexdigest()[:24].upper()


def pbx_quote(value: str) -> str:
    """Quote a pbxproj scalar string when it contains characters outside [A-Za-z0-9._/]."""
    if value and re.fullmatch(r"[A-Za-z0-9._/]+", value):
        return value
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def resolve_default_version(repo_root: Path) -> str:
    csproj = repo_root / "src" / "RemoteDesk" / "RemoteDesk.csproj"
    if csproj.is_file():
        text = csproj.read_text(encoding="utf-8", errors="replace")
        match = re.search(r"<Version>\s*([^<\s]+)\s*</Version>", text)
        if match:
            return match.group(1).lstrip("v")
    return "2.2.2"


def build_asset_catalog_json() -> tuple[str, str, str]:
    root_contents = json.dumps(
        {"info": {"author": "xcode", "version": 1}},
        indent=2,
    ) + "\n"

    # Single-size universal iOS 1024x1024 AppIcon (Xcode 14+ / iOS 16+ standard).
    # actool generates all device resolutions cleanly from the full-bleed opaque RGB master.
    appicon_contents = json.dumps(
        {
            "images": [
                {
                    "filename": APPICON_FILENAME,
                    "idiom": "universal",
                    "platform": "ios",
                    "size": f"{APPICON_SIZE}x{APPICON_SIZE}",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
        indent=2,
    ) + "\n"

    # Adaptive LaunchBackground matching iOS systemGroupedBackground (#F2F2F7 Light / #000000 Dark)
    # so cold launch avoids a harsh pure-white flash in Dark Mode and transitions smoothly into SwiftUI.
    launch_bg_contents = json.dumps(
        {
            "colors": [
                {
                    "color": {
                        "color-space": "srgb",
                        "components": {
                            "alpha": "1.000",
                            "blue": "0.969",
                            "green": "0.949",
                            "red": "0.949",
                        },
                    },
                    "idiom": "universal",
                },
                {
                    "appearances": [
                        {
                            "appearance": "luminosity",
                            "value": "dark",
                        }
                    ],
                    "color": {
                        "color-space": "srgb",
                        "components": {
                            "alpha": "1.000",
                            "blue": "0.000",
                            "green": "0.000",
                            "red": "0.000",
                        },
                    },
                    "idiom": "universal",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        },
        indent=2,
    ) + "\n"
    return root_contents, appicon_contents, launch_bg_contents


def render_info_plist(
    template_path: Path,
    bundle_id: str,
    version: str,
    build_number: str,
) -> str:
    if not template_path.is_file():
        raise FileNotFoundError(f"Info.plist template not found: {template_path}")

    raw = template_path.read_text(encoding="utf-8")
    rendered = (
        raw.replace("__BUNDLE_ID__", bundle_id)
        .replace("__VERSION__", version)
        .replace("__BUILD_NUMBER__", build_number)
    )

    leftover = re.findall(r"__[A-Z0-9_]+__", rendered)
    if leftover:
        raise ValueError(f"Unresolved placeholders in Info.plist: {sorted(set(leftover))}")

    if "networkextension" in rendered.lower():
        raise ValueError("Forbidden NetworkExtension reference detected in Info.plist")

    ET.fromstring(rendered)
    return rendered.replace("\r\n", "\n")


def discover_swift_sources(sources_dir: Path, dry_run: bool) -> list[Path]:
    if not sources_dir.is_dir():
        if dry_run:
            print(
                f"[generate_xcodeproj] [warn] Sources directory not found yet: {sources_dir} "
                "(continuing dry-run with 0 Swift files)",
                file=sys.stderr,
            )
            return []
        raise FileNotFoundError(f"iOS Swift sources directory not found: {sources_dir}")

    files = sorted(
        (p for p in sources_dir.rglob("*.swift") if p.is_file()),
        key=lambda p: p.relative_to(sources_dir).as_posix(),
    )
    if not files and not dry_run:
        raise FileNotFoundError(f"No .swift files discovered under {sources_dir}")
    return files


def generate_pbxproj(
    repo_root: Path,
    output_dir: Path,
    sources_dir: Path,
    assets_dir: Path,
    swift_files: list[Path],
    bundle_id: str,
    version: str,
    build_number: str,
) -> tuple[str, str]:
    """Build deterministic project.pbxproj text and return (pbxproj_text, target_id)."""
    target_name = "RemoteDeskIOS"
    product_name = "RemoteDesk"

    rel_sources = os.path.relpath(sources_dir, output_dir).replace("\\", "/")
    rel_assets = os.path.relpath(assets_dir, output_dir).replace("\\", "/")
    rel_swift_pkg = os.path.relpath(repo_root / "src" / "RemoteDesk.macOS", output_dir).replace("\\", "/")
    rel_native_out = os.path.relpath(repo_root / "native" / "out" / "ios-arm64", output_dir).replace("\\", "/")

    # Core object IDs
    project_id = oid("pbx_project")
    main_group_id = oid("pbx_group:main")
    sources_root_group_id = oid("pbx_group:sources_root")
    frameworks_group_id = oid("pbx_group:frameworks")
    products_group_id = oid("pbx_group:products")

    target_id = oid(f"pbx_native_target:{target_name}")
    product_ref_id = oid(f"pbx_file_ref:product:{product_name}.app")
    info_plist_ref_id = oid("pbx_file_ref:Info.plist")
    assets_ref_id = oid("pbx_file_ref:Assets.xcassets")
    assets_build_id = oid("pbx_build_file:Assets.xcassets")

    sources_phase_id = oid("pbx_sources_build_phase")
    frameworks_phase_id = oid("pbx_frameworks_build_phase")
    resources_phase_id = oid("pbx_resources_build_phase")

    proj_cfg_list_id = oid("xc_config_list:project")
    proj_debug_cfg_id = oid("xc_build_cfg:project:Debug")
    proj_release_cfg_id = oid("xc_build_cfg:project:Release")

    tgt_cfg_list_id = oid("xc_config_list:target")
    tgt_debug_cfg_id = oid("xc_build_cfg:target:Debug")
    tgt_release_cfg_id = oid("xc_build_cfg:target:Release")

    local_pkg_ref_id = oid("xc_local_swift_pkg:RemoteDesk.macOS")
    pkg_prod_dep_id = oid("xc_swift_pkg_prod:RemoteDeskCore")
    pkg_build_file_id = oid("pbx_build_file:RemoteDeskCore")

    known_ids: set[str] = {
        project_id,
        main_group_id,
        sources_root_group_id,
        frameworks_group_id,
        products_group_id,
        target_id,
        product_ref_id,
        info_plist_ref_id,
        assets_ref_id,
        assets_build_id,
        sources_phase_id,
        frameworks_phase_id,
        resources_phase_id,
        proj_cfg_list_id,
        proj_debug_cfg_id,
        proj_release_cfg_id,
        tgt_cfg_list_id,
        tgt_debug_cfg_id,
        tgt_release_cfg_id,
        local_pkg_ref_id,
        pkg_prod_dep_id,
        pkg_build_file_id,
    }

    pbx_build_files: list[str] = []
    pbx_file_refs: list[str] = []
    pbx_groups: list[str] = []

    # Build file & file reference for Assets.xcassets
    pbx_build_files.append(
        f"\t\t{assets_build_id} /* Assets.xcassets in Resources */ = "
        f"{{isa = PBXBuildFile; fileRef = {assets_ref_id} /* Assets.xcassets */; }};"
    )
    # Build file for RemoteDeskCore local Swift package product
    pbx_build_files.append(
        f"\t\t{pkg_build_file_id} /* RemoteDeskCore in Frameworks */ = "
        f"{{isa = PBXBuildFile; productRef = {pkg_prod_dep_id} /* RemoteDeskCore */; }};"
    )

    pbx_file_refs.append(
        f"\t\t{product_ref_id} /* {product_name}.app */ = "
        f"{{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; "
        f"path = {product_name}.app; sourceTree = BUILT_PRODUCTS_DIR; }};"
    )
    pbx_file_refs.append(
        f"\t\t{info_plist_ref_id} /* Info.plist */ = "
        f"{{isa = PBXFileReference; lastKnownFileType = text.plist.xml; "
        f'path = Info.plist; sourceTree = "<group>"; }};'
    )
    pbx_file_refs.append(
        f"\t\t{assets_ref_id} /* Assets.xcassets */ = "
        f"{{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; "
        f'path = {pbx_quote(rel_assets)}; sourceTree = "<group>"; }};'
    )

    # Frameworks
    framework_ref_ids: list[tuple[str, str]] = []
    framework_build_ids: list[tuple[str, str]] = []
    for fw in REQUIRED_FRAMEWORKS:
        fw_ref_id = oid(f"pbx_file_ref:framework:{fw}")
        fw_build_id = oid(f"pbx_build_file:framework:{fw}")
        known_ids.update({fw_ref_id, fw_build_id})
        framework_ref_ids.append((fw_ref_id, fw))
        framework_build_ids.append((fw_build_id, fw))
        pbx_file_refs.append(
            f"\t\t{fw_ref_id} /* {fw}.framework */ = "
            f"{{isa = PBXFileReference; lastKnownFileType = wrapper.framework; "
            f"name = {fw}.framework; path = System/Library/Frameworks/{fw}.framework; sourceTree = SDKROOT; }};"
        )
        pbx_build_files.append(
            f"\t\t{fw_build_id} /* {fw}.framework in Frameworks */ = "
            f"{{isa = PBXBuildFile; fileRef = {fw_ref_id} /* {fw}.framework */; }};"
        )

    # Discover and organize Swift source files into nested PBXGroups
    dir_children: dict[str, list[tuple[str, str, str]]] = {"": []}  # dir_posix -> [(sort_key, id, comment)]
    sub_dirs: dict[str, set[str]] = {"": set()}
    source_build_entries: list[tuple[str, str]] = []

    for swift_path in swift_files:
        rel_posix = swift_path.relative_to(sources_dir).as_posix()
        parts = rel_posix.split("/")
        parent = "/".join(parts[:-1])
        filename = parts[-1]

        # Ensure intermediate directory nodes exist
        cur = ""
        for part in parts[:-1]:
            nxt = f"{cur}/{part}" if cur else part
            sub_dirs.setdefault(cur, set()).add(nxt)
            sub_dirs.setdefault(nxt, set())
            dir_children.setdefault(nxt, [])
            cur = nxt

        file_ref_id = oid(f"pbx_file_ref:swift:{rel_posix}")
        build_file_id = oid(f"pbx_build_file:swift:{rel_posix}")
        known_ids.update({file_ref_id, build_file_id})

        pbx_file_refs.append(
            f"\t\t{file_ref_id} /* {rel_posix} */ = "
            f"{{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; "
            f'path = {pbx_quote(filename)}; sourceTree = "<group>"; }};'
        )
        pbx_build_files.append(
            f"\t\t{build_file_id} /* {filename} in Sources */ = "
            f"{{isa = PBXBuildFile; fileRef = {file_ref_id} /* {rel_posix} */; }};"
        )
        dir_children.setdefault(parent, []).append((f"1_{filename}", file_ref_id, rel_posix))
        source_build_entries.append((build_file_id, filename))

    # Emit nested source groups deterministically
    for dir_posix in sorted(sub_dirs.keys()):
        grp_id = sources_root_group_id if dir_posix == "" else oid(f"pbx_group:sources:{dir_posix}")
        known_ids.add(grp_id)
        entries: list[tuple[str, str, str]] = []
        for child_dir in sorted(sub_dirs[dir_posix]):
            child_name = child_dir.split("/")[-1]
            child_grp_id = oid(f"pbx_group:sources:{child_dir}")
            known_ids.add(child_grp_id)
            entries.append((f"0_{child_name}", child_grp_id, child_name))
        entries.extend(sorted(dir_children.get(dir_posix, [])))

        children_lines = "\n".join(f"\t\t\t\t{cid} /* {cname} */," for _, cid, cname in entries)
        if dir_posix == "":
            group_comment = "Sources"
            path_line = f"\t\t\tpath = {pbx_quote(rel_sources)};"
        else:
            group_comment = dir_posix.split("/")[-1]
            path_line = f"\t\t\tpath = {pbx_quote(group_comment)};"

        pbx_groups.append(
            f"\t\t{grp_id} /* {group_comment} */ = {{\n"
            f"\t\t\tisa = PBXGroup;\n"
            f"\t\t\tchildren = (\n"
            f"{children_lines}\n"
            f"\t\t\t);\n"
            f"{path_line}\n"
            f'\t\t\tsourceTree = "<group>";\n'
            f"\t\t}};"
        )

    # Main, Frameworks, and Products groups
    pbx_groups.insert(
        0,
        f"\t\t{main_group_id} = {{\n"
        f"\t\t\tisa = PBXGroup;\n"
        f"\t\t\tchildren = (\n"
        f"\t\t\t\t{sources_root_group_id} /* Sources */,\n"
        f"\t\t\t\t{assets_ref_id} /* Assets.xcassets */,\n"
        f"\t\t\t\t{info_plist_ref_id} /* Info.plist */,\n"
        f"\t\t\t\t{frameworks_group_id} /* Frameworks */,\n"
        f"\t\t\t\t{products_group_id} /* Products */,\n"
        f"\t\t\t);\n"
        f'\t\t\tsourceTree = "<group>";\n'
        f"\t\t}};",
    )
    fw_children_lines = "\n".join(
        f"\t\t\t\t{fid} /* {fw}.framework */," for fid, fw in framework_ref_ids
    )
    pbx_groups.append(
        f"\t\t{frameworks_group_id} /* Frameworks */ = {{\n"
        f"\t\t\tisa = PBXGroup;\n"
        f"\t\t\tchildren = (\n"
        f"{fw_children_lines}\n"
        f"\t\t\t);\n"
        f"\t\t\tname = Frameworks;\n"
        f'\t\t\tsourceTree = "<group>";\n'
        f"\t\t}};"
    )
    pbx_groups.append(
        f"\t\t{products_group_id} /* Products */ = {{\n"
        f"\t\t\tisa = PBXGroup;\n"
        f"\t\t\tchildren = (\n"
        f"\t\t\t\t{product_ref_id} /* {product_name}.app */,\n"
        f"\t\t\t);\n"
        f"\t\t\tname = Products;\n"
        f'\t\t\tsourceTree = "<group>";\n'
        f"\t\t}};"
    )

    # Base system libraries shared by iphoneos and iphonesimulator.
    # Device-only static archives (libRemoteDesk.StreamCore.a, libeasytier_ffi.a) are scoped to
    # [sdk=iphoneos*] so iOS Simulator builds cleanly without device-slice static libs while
    # iphoneos builds preserve all rd_* and easytier_ffi C ABI symbols for dlopen/dlsym.
    base_ldflags_block = "\n".join(
        f"\t\t\t\t\t{pbx_quote(flag)}," for flag in REQUIRED_SYSTEM_LIBS
    )
    iphoneos_ldflags = [
        "$(inherited)",
        f"-Wl,-force_load,$(SRCROOT)/{rel_native_out}/libRemoteDesk.StreamCore.a",
        f"-Wl,-force_load,$(SRCROOT)/{rel_native_out}/libeasytier_ffi.a",
        "-Wl,-export_dynamic",
    ]
    iphoneos_ldflags_block = "\n".join(
        f"\t\t\t\t\t{pbx_quote(flag)}," for flag in iphoneos_ldflags
    )

    def render_target_cfg(cfg_id: str, cfg_name: str, is_release: bool) -> str:
        swift_opt = '"-O"' if is_release else '"-Onone"'
        active_arch = "NO" if is_release else "YES"
        debug_info = '"dwarf-with-dsym"' if is_release else "dwarf"
        extra_debug = "" if is_release else "\n\t\t\t\tENABLE_TESTABILITY = YES;"
        return (
            f"\t\t{cfg_id} /* {cfg_name} */ = {{\n"
            f"\t\t\tisa = XCBuildConfiguration;\n"
            f"\t\t\tbuildSettings = {{\n"
            f'\t\t\t\tARCHS = "$(ARCHS_STANDARD)";\n'
            f'\t\t\t\t"ARCHS[sdk=iphoneos*]" = arm64;\n'
            f"\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;\n"
            f"\t\t\t\tCODE_SIGNING_ALLOWED = NO;\n"
            f"\t\t\t\tCODE_SIGNING_REQUIRED = NO;\n"
            f'\t\t\t\tCODE_SIGN_IDENTITY = "";\n'
            f"\t\t\t\tCURRENT_PROJECT_VERSION = {pbx_quote(build_number)};\n"
            f"\t\t\t\tDEAD_CODE_STRIPPING = NO;\n"
            f"\t\t\t\tDEBUG_INFORMATION_FORMAT = {debug_info};\n"
            f"\t\t\t\tDEPLOYMENT_POSTPROCESSING = NO;\n"
            f"\t\t\t\tENABLE_BITCODE = NO;{extra_debug}\n"
            f"\t\t\t\tGENERATE_INFOPLIST_FILE = NO;\n"
            f"\t\t\t\tHEADER_SEARCH_PATHS = (\n"
            f'\t\t\t\t\t"$(inherited)",\n'
            f'\t\t\t\t\t"$(SRCROOT)/{rel_native_out}/include",\n'
            f"\t\t\t\t);\n"
            f"\t\t\t\tINFOPLIST_FILE = Info.plist;\n"
            f"\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 16.0;\n"
            f"\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (\n"
            f'\t\t\t\t\t"$(inherited)",\n'
            f'\t\t\t\t\t"@executable_path/Frameworks",\n'
            f"\t\t\t\t);\n"
            f"\t\t\t\tMARKETING_VERSION = {pbx_quote(version)};\n"
            f"\t\t\t\tONLY_ACTIVE_ARCH = {active_arch};\n"
            f"\t\t\t\tOTHER_LDFLAGS = (\n"
            f"{base_ldflags_block}\n"
            f"\t\t\t\t);\n"
            f'\t\t\t\t"OTHER_LDFLAGS[sdk=iphoneos*]" = (\n'
            f"{iphoneos_ldflags_block}\n"
            f"\t\t\t\t);\n"
            f"\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {pbx_quote(bundle_id)};\n"
            f"\t\t\t\tPRODUCT_NAME = {product_name};\n"
            f"\t\t\t\tSDKROOT = iphoneos;\n"
            f"\t\t\t\tSTRIP_INSTALLED_PRODUCT = NO;\n"
            f"\t\t\t\tSTRIP_STYLE = debugging;\n"
            f'\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";\n'
            f"\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = {swift_opt};\n"
            f"\t\t\t\tSWIFT_VERSION = 5.0;\n"
            f'\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";\n'
            f"\t\t\t}};\n"
            f"\t\t\tname = {cfg_name};\n"
            f"\t\t}};"
        )

    def render_project_cfg(cfg_id: str, cfg_name: str, is_release: bool) -> str:
        opt = "-O" if is_release else "-Onone"
        extra = "" if is_release else "\n\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;"
        return (
            f"\t\t{cfg_id} /* {cfg_name} */ = {{\n"
            f"\t\t\tisa = XCBuildConfiguration;\n"
            f"\t\t\tbuildSettings = {{\n"
            f"\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;\n"
            f'\t\t\t\tCLANG_CXX_LANGUAGE_STANDARD = "gnu++17";\n'
            f"\t\t\t\tCLANG_ENABLE_MODULES = YES;\n"
            f"\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;\n"
            f"\t\t\t\tCODE_SIGNING_ALLOWED = NO;\n"
            f"\t\t\t\tCODE_SIGNING_REQUIRED = NO;\n"
            f'\t\t\t\tCODE_SIGN_IDENTITY = "";\n'
            f"\t\t\t\tENABLE_BITCODE = NO;{extra}\n"
            f"\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 16.0;\n"
            f"\t\t\t\tSDKROOT = iphoneos;\n"
            f'\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";\n'
            f"\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = {pbx_quote(opt)};\n"
            f"\t\t\t\tSWIFT_VERSION = 5.0;\n"
            f'\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";\n'
            f"\t\t\t}};\n"
            f"\t\t\tname = {cfg_name};\n"
            f"\t\t}};"
        )

    sources_phase_files = "\n".join(
        f"\t\t\t\t{bid} /* {name} in Sources */," for bid, name in source_build_entries
    )
    fw_phase_files = "\n".join(
        [f"\t\t\t\t{pkg_build_file_id} /* RemoteDeskCore in Frameworks */,"]
        + [f"\t\t\t\t{bid} /* {fw}.framework in Frameworks */," for bid, fw in framework_build_ids]
    )

    sections = [
        "// !$*UTF8*$!",
        "{",
        "\tarchiveVersion = 1;",
        "\tclasses = {",
        "\t};",
        "\tobjectVersion = 56;",
        "\tobjects = {",
        "",
        "/* Begin PBXBuildFile section */",
        *pbx_build_files,
        "/* End PBXBuildFile section */",
        "",
        "/* Begin PBXFileReference section */",
        *pbx_file_refs,
        "/* End PBXFileReference section */",
        "",
        "/* Begin PBXFrameworksBuildPhase section */",
        f"\t\t{frameworks_phase_id} /* Frameworks */ = {{",
        "\t\t\tisa = PBXFrameworksBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        "\t\t\tfiles = (",
        fw_phase_files,
        "\t\t\t);",
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
        "/* End PBXFrameworksBuildPhase section */",
        "",
        "/* Begin PBXGroup section */",
        *pbx_groups,
        "/* End PBXGroup section */",
        "",
        "/* Begin PBXNativeTarget section */",
        f"\t\t{target_id} /* {target_name} */ = {{",
        "\t\t\tisa = PBXNativeTarget;",
        f"\t\t\tbuildConfigurationList = {tgt_cfg_list_id} /* Build configuration list for PBXNativeTarget \"{target_name}\" */;",
        "\t\t\tbuildPhases = (",
        f"\t\t\t\t{sources_phase_id} /* Sources */,",
        f"\t\t\t\t{frameworks_phase_id} /* Frameworks */,",
        f"\t\t\t\t{resources_phase_id} /* Resources */,",
        "\t\t\t);",
        "\t\t\tbuildRules = (",
        "\t\t\t);",
        "\t\t\tdependencies = (",
        "\t\t\t);",
        f"\t\t\tname = {target_name};",
        "\t\t\tpackageProductDependencies = (",
        f"\t\t\t\t{pkg_prod_dep_id} /* RemoteDeskCore */,",
        "\t\t\t);",
        f"\t\t\tproductName = {product_name};",
        f"\t\t\tproductReference = {product_ref_id} /* {product_name}.app */;",
        '\t\t\tproductType = "com.apple.product-type.application";',
        "\t\t};",
        "/* End PBXNativeTarget section */",
        "",
        "/* Begin PBXProject section */",
        f"\t\t{project_id} /* Project object */ = {{",
        "\t\t\tisa = PBXProject;",
        "\t\t\tattributes = {",
        "\t\t\t\tBuildIndependentTargetsInParallel = 1;",
        "\t\t\t\tLastSwiftUpdateCheck = 1600;",
        "\t\t\t\tLastUpgradeCheck = 1600;",
        "\t\t\t};",
        f"\t\t\tbuildConfigurationList = {proj_cfg_list_id} /* Build configuration list for PBXProject \"{target_name}\" */;",
        '\t\t\tcompatibilityVersion = "Xcode 14.0";',
        "\t\t\tdevelopmentRegion = zh_CN;",
        "\t\t\thasScannedForEncodings = 0;",
        "\t\t\tknownRegions = (",
        "\t\t\t\tzh_CN,",
        "\t\t\t\ten,",
        "\t\t\t\tBase,",
        "\t\t\t);",
        f"\t\t\tmainGroup = {main_group_id};",
        "\t\t\tpackageReferences = (",
        f'\t\t\t\t{local_pkg_ref_id} /* XCLocalSwiftPackageReference "{rel_swift_pkg}" */,',
        "\t\t\t);",
        f"\t\t\tproductRefGroup = {products_group_id} /* Products */;",
        '\t\t\tprojectDirPath = "";',
        '\t\t\tprojectRoot = "";',
        "\t\t\ttargets = (",
        f"\t\t\t\t{target_id} /* {target_name} */,",
        "\t\t\t);",
        "\t\t};",
        "/* End PBXProject section */",
        "",
        "/* Begin PBXResourcesBuildPhase section */",
        f"\t\t{resources_phase_id} /* Resources */ = {{",
        "\t\t\tisa = PBXResourcesBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        "\t\t\tfiles = (",
        f"\t\t\t\t{assets_build_id} /* Assets.xcassets in Resources */,",
        "\t\t\t);",
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
        "/* End PBXResourcesBuildPhase section */",
        "",
        "/* Begin PBXSourcesBuildPhase section */",
        f"\t\t{sources_phase_id} /* Sources */ = {{",
        "\t\t\tisa = PBXSourcesBuildPhase;",
        "\t\t\tbuildActionMask = 2147483647;",
        "\t\t\tfiles = (",
        *( [sources_phase_files] if sources_phase_files else [] ),
        "\t\t\t);",
        "\t\t\trunOnlyForDeploymentPostprocessing = 0;",
        "\t\t};",
        "/* End PBXSourcesBuildPhase section */",
        "",
        "/* Begin XCBuildConfiguration section */",
        render_project_cfg(proj_debug_cfg_id, "Debug", is_release=False),
        render_project_cfg(proj_release_cfg_id, "Release", is_release=True),
        render_target_cfg(tgt_debug_cfg_id, "Debug", is_release=False),
        render_target_cfg(tgt_release_cfg_id, "Release", is_release=True),
        "/* End XCBuildConfiguration section */",
        "",
        "/* Begin XCConfigurationList section */",
        f"\t\t{proj_cfg_list_id} /* Build configuration list for PBXProject \"{target_name}\" */ = {{",
        "\t\t\tisa = XCConfigurationList;",
        "\t\t\tbuildConfigurations = (",
        f"\t\t\t\t{proj_debug_cfg_id} /* Debug */,",
        f"\t\t\t\t{proj_release_cfg_id} /* Release */,",
        "\t\t\t);",
        "\t\t\tdefaultConfigurationIsVisible = 0;",
        "\t\t\tdefaultConfigurationName = Release;",
        "\t\t};",
        f"\t\t{tgt_cfg_list_id} /* Build configuration list for PBXNativeTarget \"{target_name}\" */ = {{",
        "\t\t\tisa = XCConfigurationList;",
        "\t\t\tbuildConfigurations = (",
        f"\t\t\t\t{tgt_debug_cfg_id} /* Debug */,",
        f"\t\t\t\t{tgt_release_cfg_id} /* Release */,",
        "\t\t\t);",
        "\t\t\tdefaultConfigurationIsVisible = 0;",
        "\t\t\tdefaultConfigurationName = Release;",
        "\t\t};",
        "/* End XCConfigurationList section */",
        "",
        "/* Begin XCLocalSwiftPackageReference section */",
        f'\t\t{local_pkg_ref_id} /* XCLocalSwiftPackageReference "{rel_swift_pkg}" */ = {{',
        "\t\t\tisa = XCLocalSwiftPackageReference;",
        f"\t\t\trelativePath = {pbx_quote(rel_swift_pkg)};",
        "\t\t};",
        "/* End XCLocalSwiftPackageReference section */",
        "",
        "/* Begin XCSwiftPackageProductDependency section */",
        f"\t\t{pkg_prod_dep_id} /* RemoteDeskCore */ = {{",
        "\t\t\tisa = XCSwiftPackageProductDependency;",
        f'\t\t\tpackage = {local_pkg_ref_id} /* XCLocalSwiftPackageReference "{rel_swift_pkg}" */;',
        "\t\t\tproductName = RemoteDeskCore;",
        "\t\t};",
        "/* End XCSwiftPackageProductDependency section */",
        "\t};",
        f"\trootObject = {project_id} /* Project object */;",
        "}",
        "",
    ]

    pbxproj_text = "\n".join(sections)
    validate_pbxproj(pbxproj_text, known_ids)
    return pbxproj_text, target_id


def render_xcscheme(target_id: str) -> str:
    xml_text = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "RemoteDesk.app"
               BlueprintName = "RemoteDeskIOS"
               ReferencedContainer = "container:RemoteDeskIOS.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES"
      shouldAutocreateTestPlan = "YES">
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "RemoteDesk.app"
            BlueprintName = "RemoteDeskIOS"
            ReferencedContainer = "container:RemoteDeskIOS.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "RemoteDesk.app"
            BlueprintName = "RemoteDeskIOS"
            ReferencedContainer = "container:RemoteDeskIOS.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    ET.fromstring(xml_text)
    return xml_text


def validate_pbxproj(text: str, known_ids: set[str]) -> None:
    if text.count("{") != text.count("}"):
        raise ValueError("Unbalanced curly braces in generated project.pbxproj")
    if text.count("(") != text.count(")"):
        raise ValueError("Unbalanced parentheses in generated project.pbxproj")

    required_tokens = [
        "IPHONEOS_DEPLOYMENT_TARGET = 16.0;",
        'TARGETED_DEVICE_FAMILY = "1,2";',
        'SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";',
        "CODE_SIGNING_ALLOWED = NO;",
        "CODE_SIGNING_REQUIRED = NO;",
        "ENABLE_BITCODE = NO;",
        "DEAD_CODE_STRIPPING = NO;",
        "STRIP_INSTALLED_PRODUCT = NO;",
        "STRIP_STYLE = debugging;",
        "libRemoteDesk.StreamCore.a",
        "libeasytier_ffi.a",
        "-Wl,-force_load,",
        "productName = RemoteDeskCore;",
        "XCLocalSwiftPackageReference",
        "-lc++",
        "-lresolv",
        "-lz",
    ]
    for fw in REQUIRED_FRAMEWORKS:
        required_tokens.append(f"{fw}.framework")

    for token in required_tokens:
        if token not in text:
            raise ValueError(f"Missing required build setting/token in project.pbxproj: {token}")

    # Verify every 24-hex ID referenced inside objects resolves to a known object ID
    referenced_ids = set(re.findall(r"\b[0-9A-F]{24}\b", text))
    unknown_ids = referenced_ids - known_ids
    if unknown_ids:
        raise ValueError(f"Unknown object IDs referenced in project.pbxproj: {sorted(unknown_ids)}")


def _png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def render_ios_app_icon_png(size: int = APPICON_SIZE) -> bytes:
    """Render a deterministic, full-bleed, 100% opaque 24-bit RGB iOS AppIcon PNG.

    Preserves the RemoteDesk brand icon geometry from src/RemoteDesk/Assets/remotedesk.svg
    (slate-navy #203445 background, #F2F8F9 rounded monitor frame, #87E4D1 cursor arrow)
    without pre-rounded transparent corners or outer border strokes so iOS's native squircle
    mask and iOS 26/27 Liquid Glass specular edge wrap cleanly with zero black borders.
    """
    # Map original 128x128 SVG geometry into centered safe-zone coordinates (0..128)
    glyph_scale = 0.92
    ox = 0.5
    oy = -2.25
    px_per_unit = size / 128.0
    inv_px_per_unit = 1.0 / px_per_unit

    def xform(x: float, y: float) -> tuple[float, float]:
        return (
            64.0 + (x + ox - 64.0) * glyph_scale,
            64.0 + (y + oy - 64.0) * glyph_scale,
        )

    # Monitor centerline segments and quarter-circle arcs (stroke-width 10 -> radius 5)
    mon_radius = 5.0 * glyph_scale
    arc_radius = 9.0 * glyph_scale
    segments = [
        (*xform(58.0, 86.0), *xform(34.0, 86.0)),
        (*xform(25.0, 77.0), *xform(25.0, 40.0)),
        (*xform(34.0, 31.0), *xform(93.0, 31.0)),
        (*xform(102.0, 40.0), *xform(102.0, 58.0)),
    ]
    seg_data = []
    for x1, y1, x2, y2 in segments:
        dx, dy = x2 - x1, y2 - y1
        seg_data.append((x1, y1, dx, dy, dx * dx + dy * dy))

    arcs = [
        (*xform(34.0, 77.0), arc_radius, -1.0, 1.0),
        (*xform(34.0, 40.0), arc_radius, -1.0, -1.0),
        (*xform(93.0, 40.0), arc_radius, 1.0, -1.0),
    ]

    # Cursor arrow polygon (stroke-width 3 -> outward radius 1.5 with rounded joins)
    cur_radius = 1.5 * glyph_scale
    cursor_verts = [
        xform(64.0, 59.0),
        xform(105.0, 75.0),
        xform(89.0, 81.0),
        xform(104.0, 97.0),
        xform(96.0, 105.0),
        xform(80.0, 89.0),
        xform(74.0, 105.0),
    ]
    cursor_edges = []
    n_verts = len(cursor_verts)
    for i in range(n_verts):
        x1, y1 = cursor_verts[i]
        x2, y2 = cursor_verts[(i + 1) % n_verts]
        dx, dy = x2 - x1, y2 - y1
        cursor_edges.append((x1, y1, y2, dx, dy, dx * dx + dy * dy))

    sqrt = math.sqrt
    hypot = math.hypot

    def sdf_monitor(px: float, py: float) -> float:
        best_sq = 1e9
        for x1, y1, dx, dy, len2 in seg_data:
            t = ((px - x1) * dx + (py - y1) * dy) / len2
            if t < 0.0:
                t = 0.0
            elif t > 1.0:
                t = 1.0
            rx = px - (x1 + t * dx)
            ry = py - (y1 + t * dy)
            d2 = rx * rx + ry * ry
            if d2 < best_sq:
                best_sq = d2
        best = sqrt(best_sq)
        for cx, cy, r, xs, ys in arcs:
            if (px - cx) * xs >= 0.0 and (py - cy) * ys >= 0.0:
                d = abs(hypot(px - cx, py - cy) - r)
                if d < best:
                    best = d
        return best - mon_radius

    def sdf_cursor(px: float, py: float) -> float:
        best_sq = 1e9
        inside = False
        for x1, y1, y2, dx, dy, len2 in cursor_edges:
            t = ((px - x1) * dx + (py - y1) * dy) / len2
            if t < 0.0:
                t = 0.0
            elif t > 1.0:
                t = 1.0
            rx = px - (x1 + t * dx)
            ry = py - (y1 + t * dy)
            d2 = rx * rx + ry * ry
            if d2 < best_sq:
                best_sq = d2
            if (y1 > py) != (y2 > py):
                if px < x1 + (py - y1) * dx / dy:
                    inside = not inside
        d = sqrt(best_sq)
        return (-d if inside else d) - cur_radius

    # Full-bleed vertical gradient anchored on RemoteDesk slate-navy #203445
    bg_top = (40.0, 65.0, 86.0)      # #284156
    bg_bot = (25.0, 42.0, 56.0)      # #192A38
    mon_col = (242.0, 248.0, 249.0)  # #F2F8F9
    cur_col = (135.0, 228.0, 209.0)  # #87E4D1
    shd_col = (10.0, 18.0, 26.0)

    mon_x0 = max(0, int((xform(20.0, 26.0)[0] - 4.0) * px_per_unit))
    mon_x1 = min(size - 1, int((xform(107.0, 91.0)[0] + 4.0) * px_per_unit))
    mon_y0 = max(0, int((xform(20.0, 26.0)[1] - 4.0) * px_per_unit))
    mon_y1 = min(size - 1, int((xform(107.0, 91.0)[1] + 6.0) * px_per_unit))

    cur_x0 = max(0, int((xform(62.0, 57.0)[0] - 4.0) * px_per_unit))
    cur_x1 = min(size - 1, int((xform(107.0, 107.0)[0] + 4.0) * px_per_unit))
    cur_y0 = max(0, int((xform(62.0, 57.0)[1] - 4.0) * px_per_unit))
    cur_y1 = min(size - 1, int((xform(107.0, 107.0)[1] + 6.0) * px_per_unit))

    glyph_x0 = min(mon_x0, cur_x0)
    glyph_x1 = max(mon_x1, cur_x1)
    glyph_y0 = min(mon_y0, cur_y0)
    glyph_y1 = max(mon_y1, cur_y1)

    raw = bytearray()
    inv_size_m1 = 1.0 / max(1, size - 1)
    aa_half = 0.6

    for y in range(size):
        t = y * inv_size_m1
        br = bg_top[0] + (bg_bot[0] - bg_top[0]) * t
        bg = bg_top[1] + (bg_bot[1] - bg_top[1]) * t
        bb = bg_top[2] + (bg_bot[2] - bg_top[2]) * t
        ri, gi, bi = int(br + 0.5), int(bg + 0.5), int(bb + 0.5)

        raw.append(0)  # PNG filter type 0 (None)
        if y < glyph_y0 or y > glyph_y1:
            raw.extend(bytes((ri, gi, bi)) * size)
            continue

        row = bytearray(bytes((ri, gi, bi)) * size)
        sy = (y + 0.5) * inv_px_per_unit
        in_mon_y = mon_y0 <= y <= mon_y1
        in_cur_y = cur_y0 <= y <= cur_y1

        for x in range(glyph_x0, glyph_x1 + 1):
            sx = (x + 0.5) * inv_px_per_unit
            r, g, b = br, bg, bb
            touched = False

            if in_mon_y and mon_x0 <= x <= mon_x1:
                dm_px = sdf_monitor(sx, sy) * px_per_unit
                if dm_px <= -aa_half:
                    r, g, b = mon_col
                    touched = True
                else:
                    ms_sh = sdf_monitor(sx, sy - 1.3)
                    if ms_sh < 2.1:
                        sh_a = max(0.0, min(1.0, (2.1 - ms_sh) / 4.2)) * 0.22
                        inv_a = 1.0 - sh_a
                        r = r * inv_a + shd_col[0] * sh_a
                        g = g * inv_a + shd_col[1] * sh_a
                        b = b * inv_a + shd_col[2] * sh_a
                        touched = True
                    if dm_px < aa_half:
                        a = 0.5 - dm_px / (2.0 * aa_half)
                        inv_a = 1.0 - a
                        r = r * inv_a + mon_col[0] * a
                        g = g * inv_a + mon_col[1] * a
                        b = b * inv_a + mon_col[2] * a
                        touched = True

            if in_cur_y and cur_x0 <= x <= cur_x1:
                dc_px = sdf_cursor(sx, sy) * px_per_unit
                if dc_px <= -aa_half:
                    r, g, b = cur_col
                    touched = True
                else:
                    cs_sh = sdf_cursor(sx, sy - 1.5)
                    if cs_sh < 2.3:
                        sh_a = max(0.0, min(1.0, (2.3 - cs_sh) / 4.6)) * 0.28
                        inv_a = 1.0 - sh_a
                        r = r * inv_a + shd_col[0] * sh_a
                        g = g * inv_a + shd_col[1] * sh_a
                        b = b * inv_a + shd_col[2] * sh_a
                        touched = True
                    if dc_px < aa_half:
                        a = 0.5 - dc_px / (2.0 * aa_half)
                        inv_a = 1.0 - a
                        r = r * inv_a + cur_col[0] * a
                        g = g * inv_a + cur_col[1] * a
                        b = b * inv_a + cur_col[2] * a
                        touched = True

            if touched:
                idx = x * 3
                row[idx] = int(r + 0.5)
                row[idx + 1] = int(g + 0.5)
                row[idx + 2] = int(b + 0.5)

        raw.extend(row)

    # PNG color type 2 = Truecolor RGB, 8-bit per channel, NO alpha channel
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=6)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", idat)
        + _png_chunk(b"IEND", b"")
    )


def write_ios_app_icon(appicon_dir: Path) -> Path:
    appicon_dir.mkdir(parents=True, exist_ok=True)
    # Remove any stale legacy multi-size icon_*.png files (e.g. from sips) so actool
    # uses the full-bleed opaque AppIcon-1024.png with zero unreferenced-asset warnings.
    for stale in appicon_dir.glob("icon_*.png"):
        stale.unlink(missing_ok=True)
    icon_path = appicon_dir / APPICON_FILENAME
    icon_path.write_bytes(render_ios_app_icon_png(APPICON_SIZE))
    return icon_path


def write_lf(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="\n") as f:
        f.write(content.replace("\r\n", "\n"))


def parse_args(argv: list[str]) -> argparse.Namespace:
    default_repo = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(
        description="Generate deterministic RemoteDeskIOS.xcodeproj for unsigned iOS arm64 builds."
    )
    parser.add_argument("--repo-root", type=Path, default=default_repo)
    parser.add_argument("--output-dir", type=Path, default=None)
    parser.add_argument("--sources-dir", type=Path, default=None)
    parser.add_argument("--assets-dir", type=Path, default=None)
    parser.add_argument("--info-plist-template", type=Path, default=None)
    parser.add_argument("--bundle-id", default="com.remotedesk.ios")
    parser.add_argument("--version", default=None)
    parser.add_argument("--build-number", default=None)
    parser.add_argument(
        "--dry-run",
        "--check",
        dest="dry_run",
        action="store_true",
        help="Validate discovery, Info.plist, and project.pbxproj generation in memory without writing files.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    repo_root = args.repo_root.resolve()
    output_dir = (args.output_dir or (repo_root / "build" / "ios")).resolve()
    sources_dir = (args.sources_dir or (repo_root / "src" / "RemoteDesk.iOS" / "Sources")).resolve()
    assets_dir = (args.assets_dir or (output_dir / "Assets.xcassets")).resolve()
    template_path = (
        args.info_plist_template or (repo_root / "packaging" / "ios" / "Info.plist.template")
    ).resolve()

    version = (args.version or resolve_default_version(repo_root)).lstrip("v")
    build_number = args.build_number or version

    swift_files = discover_swift_sources(sources_dir, dry_run=args.dry_run)
    rendered_plist = render_info_plist(
        template_path=template_path,
        bundle_id=args.bundle_id,
        version=version,
        build_number=build_number,
    )
    pbxproj_text, target_id = generate_pbxproj(
        repo_root=repo_root,
        output_dir=output_dir,
        sources_dir=sources_dir,
        assets_dir=assets_dir,
        swift_files=swift_files,
        bundle_id=args.bundle_id,
        version=version,
        build_number=build_number,
    )
    xcscheme_text = render_xcscheme(target_id)
    root_assets_json, appicon_json, launch_bg_json = build_asset_catalog_json()

    if args.dry_run:
        print(
            f"[generate_xcodeproj] dry-run OK: "
            f"swift_files={len(swift_files)}, "
            f"frameworks={len(REQUIRED_FRAMEWORKS)}, "
            f"bundle_id={args.bundle_id}, "
            f"version={version} ({build_number}), "
            f"pbxproj_bytes={len(pbxproj_text)}"
        )
        return 0

    write_lf(output_dir / "Info.plist", rendered_plist)
    write_lf(assets_dir / "Contents.json", root_assets_json)
    appicon_dir = assets_dir / "AppIcon.appiconset"
    write_lf(appicon_dir / "Contents.json", appicon_json)
    write_ios_app_icon(appicon_dir)
    write_lf(assets_dir / "LaunchBackground.colorset" / "Contents.json", launch_bg_json)

    xcodeproj_dir = output_dir / "RemoteDeskIOS.xcodeproj"
    write_lf(xcodeproj_dir / "project.pbxproj", pbxproj_text)
    write_lf(
        xcodeproj_dir / "xcshareddata" / "xcschemes" / "RemoteDeskIOS.xcscheme",
        xcscheme_text,
    )

    print(
        f"[generate_xcodeproj] Generated {xcodeproj_dir} "
        f"(swift_files={len(swift_files)}, version={version}, bundle_id={args.bundle_id})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
