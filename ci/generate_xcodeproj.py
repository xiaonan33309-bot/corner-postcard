"""Write StreetRoam.xcodeproj/project.pbxproj from the files on disk.

The project has no third-party packages. Run from the repository root after adding or removing a file:
    python3 ci/generate_xcodeproj.py
"""
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_TARGET = "9C67B69E77A469B68015C5D8"
TEST_TARGET = "8E761662E724EE08F06E8EEC"
UI_TARGET = "AF42C51D1CCF460486000013"
PROJECT = "7DB59CBE4C719641A090AA25"

FILE_TYPES = {
    ".swift": "sourcecode.swift", ".c": "sourcecode.c.c", ".h": "sourcecode.c.h",
    ".mlmodel": "file.mlmodel", ".mlpackage": "folder.mlpackage", ".json": "text.json", ".xcassets": "folder.assetcatalog", ".xcstrings": "text.json.xcstrings",
    ".xcprivacy": "text.xml", ".plist": "text.plist.xml", ".ttf": "file", ".txt": "text", ".jpg": "image.jpeg",
}
SOURCE_SUFFIXES = {".swift", ".c", ".mlmodel", ".mlpackage"}
objects = {}


def oid(*parts):
    return hashlib.md5("/".join(parts).encode()).hexdigest()[:24].upper()


def q(value):
    value = str(value)
    if value and all(c.isalnum() or c in "._/$" for c in value) and not value[0].isdigit():
        return value
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


def render(value, indent):
    pad = "\t" * indent
    if isinstance(value, dict):
        inner = "".join(f"{pad}\t{q(k)} = {render(v, indent + 1)};\n" for k, v in value.items())
        return "{\n" + inner + pad + "}"
    if isinstance(value, list):
        return "(" + ", ".join(render(v, indent) for v in value) + ")"
    return q(value)


def add(key, **fields):
    objects[key] = fields
    return key


def file_ref(path):
    key = oid("file", str(path))
    add(key, isa="PBXFileReference", lastKnownFileType=FILE_TYPES.get(path.suffix, "file"),
        path=path.name, sourceTree="<group>")
    return key


def group(path, name=None, children_of=None):
    """A group for a folder, with sub-groups for sub-folders. Asset catalogs and ML packages count as files."""
    children, members = [], []
    entries = sorted(p for p in path.iterdir() if not p.name.startswith("."))
    for entry in entries:
        if entry.is_dir() and entry.suffix not in (".xcassets", ".mlpackage"):
            sub, sub_members = group(entry)
            children.append(sub)
            members += sub_members
        else:
            ref = file_ref(entry)
            children.append(ref)
            members.append((entry, ref))
    key = oid("group", str(path))
    fields = dict(isa="PBXGroup", children=children, path=path.name, sourceTree="<group>")
    if name:
        fields["name"] = name
    add(key, **fields)
    return key, members


def build_file(target, ref, path):
    return add(oid("build", target, str(path)), isa="PBXBuildFile", fileRef=ref)


def phases(target, members, resources=True):
    sources, res = [], []
    for path, ref in members:
        if path.suffix in SOURCE_SUFFIXES:
            sources.append(build_file(target, ref, path))
        elif resources and path.name not in ("Info.plist",) and path.suffix not in (".h", ".entitlements"):
            res.append(build_file(target, ref, path))
    s = add(oid("sources", target), isa="PBXSourcesBuildPhase", buildActionMask=2147483647, files=sources,
            runOnlyForDeploymentPostprocessing=0)
    f = add(oid("frameworks", target), isa="PBXFrameworksBuildPhase", buildActionMask=2147483647, files=[],
            runOnlyForDeploymentPostprocessing=0)
    r = add(oid("resources", target), isa="PBXResourcesBuildPhase", buildActionMask=2147483647, files=res,
            runOnlyForDeploymentPostprocessing=0)
    return [s, f, r]


def config_list(name, debug, release):
    d = add(oid("config", name, "Debug"), isa="XCBuildConfiguration", buildSettings=debug, name="Debug")
    r = add(oid("config", name, "Release"), isa="XCBuildConfiguration", buildSettings=release, name="Release")
    return add(oid("configlist", name), isa="XCConfigurationList", buildConfigurations=[d, r],
               defaultConfigurationIsVisible=0, defaultConfigurationName="Release")


def product(name, kind):
    return add(oid("product", name), isa="PBXFileReference", explicitFileType=kind, includeInIndex=0,
               path=name, sourceTree="BUILT_PRODUCTS_DIR")


def dependency(target, on):
    proxy = add(oid("proxy", target, on), isa="PBXContainerItemProxy", containerPortal=PROJECT, proxyType=1,
                remoteGlobalIDString=on, remoteInfo="StreetRoam")
    return add(oid("dependency", target, on), isa="PBXTargetDependency", target=on, targetProxy=proxy)


def main():
    app_group, app_members = group(ROOT / "App")
    tests_group, test_members = group(ROOT / "Tests/StreetRoamTests")
    ui_group, ui_members = group(ROOT / "Tests/StreetRoamUITests")
    tests_parent = add(oid("group", "Tests"), isa="PBXGroup", children=[tests_group, ui_group], path="Tests",
                       sourceTree="<group>")
    app_product = product("StreetRoam.app", "wrapper.application")
    test_product = product("StreetRoamTests.xctest", "wrapper.cfbundle")
    ui_product = product("StreetRoamUITests.xctest", "wrapper.cfbundle")
    products = add(oid("group", "Products"), isa="PBXGroup", children=[app_product, test_product, ui_product],
                   name="Products", sourceTree="<group>")
    main_group = add(oid("group", "main"), isa="PBXGroup", children=[app_group, tests_parent, products],
                     sourceTree="<group>")

    common = dict(SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="17.0", SWIFT_VERSION="5.0",
                  CLANG_ENABLE_MODULES="YES", CLANG_ENABLE_OBJC_ARC="YES", GCC_C_LANGUAGE_STANDARD="gnu17",
                  ALWAYS_SEARCH_USER_PATHS="NO", ENABLE_USER_SCRIPT_SANDBOXING="YES",
                  LOCALIZATION_PREFERS_STRING_CATALOGS="YES", SWIFT_EMIT_LOC_STRINGS="YES")
    project_list = config_list("project",
        dict(common, SWIFT_OPTIMIZATION_LEVEL="-Onone", ENABLE_TESTABILITY="YES", DEBUG_INFORMATION_FORMAT="dwarf",
             SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG $(inherited)", ONLY_ACTIVE_ARCH="YES"),
        dict(common, SWIFT_OPTIMIZATION_LEVEL="-O", SWIFT_COMPILATION_MODE="wholemodule",
             DEBUG_INFORMATION_FORMAT="dwarf-with-dsym", VALIDATE_PRODUCT="YES"))

    app = dict(PRODUCT_NAME="$(TARGET_NAME)", PRODUCT_BUNDLE_IDENTIFIER="dev.streetroam.walk",
               CURRENT_PROJECT_VERSION="1", MARKETING_VERSION="1.1", INFOPLIST_FILE="App/Info.plist",
               CODE_SIGN_ENTITLEMENTS="App/StreetRoam.entitlements",
               GENERATE_INFOPLIST_FILE="NO",
               CODE_SIGN_STYLE="Automatic", TARGETED_DEVICE_FAMILY="1", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
               SUPPORTS_MACCATALYST="NO", ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
               LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"])
    app_list = config_list("app", app, dict(app, PROVISIONING_PROFILE_SPECIFIER="$(STREETROAM_PROFILE_SPECIFIER)"))
    tests = dict(PRODUCT_NAME="$(TARGET_NAME)", PRODUCT_BUNDLE_IDENTIFIER="dev.streetroam.walk.tests",
                 GENERATE_INFOPLIST_FILE="YES", CODE_SIGN_STYLE="Automatic", TARGETED_DEVICE_FAMILY="1",
                 SUPPORTED_PLATFORMS="iphoneos iphonesimulator", SUPPORTS_MACCATALYST="NO",
                 BUNDLE_LOADER="$(TEST_HOST)", TEST_HOST="$(BUILT_PRODUCTS_DIR)/StreetRoam.app/StreetRoam",
                 LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"])
    test_list = config_list("tests", tests, tests)
    ui = dict(PRODUCT_NAME="$(TARGET_NAME)", PRODUCT_BUNDLE_IDENTIFIER="dev.streetroam.walk.uitests",
              GENERATE_INFOPLIST_FILE="YES", CODE_SIGN_STYLE="Automatic", TARGETED_DEVICE_FAMILY="1",
              SUPPORTED_PLATFORMS="iphoneos iphonesimulator", SUPPORTS_MACCATALYST="NO", SKIP_INSTALL="YES",
              TEST_TARGET_NAME="StreetRoam",
              LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"])
    ui_list = config_list("uitests", ui, ui)

    add(APP_TARGET, isa="PBXNativeTarget", buildConfigurationList=app_list,
        buildPhases=phases(APP_TARGET, app_members), buildRules=[], dependencies=[], name="StreetRoam",
        productName="StreetRoam", productReference=app_product, productType="com.apple.product-type.application")
    add(TEST_TARGET, isa="PBXNativeTarget", buildConfigurationList=test_list,
        buildPhases=phases(TEST_TARGET, test_members, resources=False), buildRules=[],
        dependencies=[dependency(TEST_TARGET, APP_TARGET)], name="StreetRoamTests", productName="StreetRoamTests",
        productReference=test_product, productType="com.apple.product-type.bundle.unit-test")
    add(UI_TARGET, isa="PBXNativeTarget", buildConfigurationList=ui_list,
        buildPhases=phases(UI_TARGET, ui_members, resources=False), buildRules=[],
        dependencies=[dependency(UI_TARGET, APP_TARGET)], name="StreetRoamUITests", productName="StreetRoamUITests",
        productReference=ui_product, productType="com.apple.product-type.bundle.ui-testing")
    add(PROJECT, isa="PBXProject",
        attributes=dict(BuildIndependentTargetsInParallel="YES", LastSwiftUpdateCheck="1620", LastUpgradeCheck="1620",
                        TargetAttributes={APP_TARGET: dict(CreatedOnToolsVersion="16.2"),
                                          TEST_TARGET: dict(CreatedOnToolsVersion="16.2", TestTargetID=APP_TARGET),
                                          UI_TARGET: dict(CreatedOnToolsVersion="16.2", TestTargetID=APP_TARGET)}),
        buildConfigurationList=project_list, compatibilityVersion="Xcode 14.0", developmentRegion="zh-Hans",
        hasScannedForEncodings=0, knownRegions=["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "es-419", "it", "pt-BR", "pt-PT", "Base"], mainGroup=main_group,
        productRefGroup=products, projectDirPath="", projectRoot="", targets=[APP_TARGET, TEST_TARGET, UI_TARGET])

    body = "".join(f"\t\t{key} = {render(value, 2)};\n" for key, value in objects.items())
    text = ("// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 56;\n\tobjects = {\n"
            + body + f"\t}};\n\trootObject = {PROJECT};\n}}\n")
    (ROOT / "StreetRoam.xcodeproj/project.pbxproj").write_text(text)


if __name__ == "__main__":
    main()
