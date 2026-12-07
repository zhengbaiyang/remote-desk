#!/usr/bin/env python3
"""Deterministic, zero-dependency Xcode project generator for RemoteDesk iOS."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import xml.etree.ElementTree as ET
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

APPICON_SPECS = [
    ("iphone", "20x20", "2x", 40),
    ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "2x", 58),
    ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80),
    ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120),
    ("iphone", "60x60", "3x", 180),
    ("ipad", "20x20", "1x", 20),
    ("ipad", "20x20", "2x", 40),
    ("ipad", "29x29", "1x", 29),
    ("ipad", "29x29", "2x", 58),
    ("ipad", "40x40", "1x", 40),
    ("ipad", "40x40", "2x", 80),
    ("ipad", "76x76", "1x", 76),
    ("ipad", "76x76", "2x", 152),
    ("ipad", "83.5x83.5", "2x", 167),
    ("ios-marketing", "1024x1024", "1x", 1024),
]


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
    return "2.2.1"


def build_asset_catalog_json() -> tuple[str, str, str]:
    root_contents = json.dumps(
        {"info": {"author": "xcode", "version": 1}},
        indent=2,
    ) + "\n"

    images = []
    for idiom, size_pt, scale, px in APPICON_SPECS:
        images.append(
            {
                "filename": f"icon_{px}x{px}.png",
                "idiom": idiom,
                "scale": scale,
                "size": size_pt,
            }
        )
    appicon_contents = json.dumps(
        {"images": images, "info": {"author": "xcode", "version": 1}},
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
    write_lf(assets_dir / "AppIcon.appiconset" / "Contents.json", appicon_json)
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
