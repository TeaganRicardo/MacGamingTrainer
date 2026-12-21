#!/usr/bin/env python3
"""Generate the small native XCTest project without third-party dependencies."""
import json
from pathlib import Path
import shutil
import sys
from xml.etree.ElementTree import Element, SubElement, ElementTree


root = Path(sys.argv[1]).resolve()
sources = Path(__file__).resolve().parent
root.mkdir(parents=True, exist_ok=True)
for file in ("PreviewUITestApp.swift", "PreviewUITests.swift"):
    shutil.copyfile(sources / file, root / file)
(root / "FixturePaths.swift").write_text(
    "enum FixturePaths { static let home = " + json.dumps(str(root))
    + "; static let python = " + json.dumps(sys.executable) + " }\n"
)

objects = {}


def add(kind, **props):
    key = f"{len(objects) + 1:024X}"
    objects[key] = {"isa": kind, **props}
    return key


def listing(**settings):
    return add("XCConfigurationList", buildConfigurations=[
        add("XCBuildConfiguration", name="Debug", buildSettings=settings)
    ], defaultConfigurationName="Debug")


def sources_phase(*files):
    return add("PBXSourcesBuildPhase", buildActionMask=2147483647, files=[
        add("PBXBuildFile", fileRef=file) for file in files
    ], runOnlyForDeploymentPostprocessing=0)


def file_ref(path, *, product_type=None):
    if product_type:
        return add("PBXFileReference", explicitFileType=product_type, path=path,
                   sourceTree="BUILT_PRODUCTS_DIR")
    return add("PBXFileReference", lastKnownFileType="sourcecode.swift", path=path, sourceTree="<group>")


def write_value(value):
    if isinstance(value, dict):
        return "{ " + " ".join(f"{k} = {write_value(v)};" for k, v in value.items()) + " }"
    if isinstance(value, list):
        return "(" + ", ".join(map(write_value, value)) + ")"
    return json.dumps(str(value))


host_file = file_ref("PreviewUITestApp.swift")
test_file = file_ref("PreviewUITests.swift")
paths_file = file_ref("FixturePaths.swift")
host_product = file_ref("PreviewUITestApp.app", product_type="wrapper.application")
test_product = file_ref("PreviewUITests.xctest", product_type="wrapper.cfbundle")
common = dict(CODE_SIGN_IDENTITY="-", CODE_SIGN_STYLE="Manual", GENERATE_INFOPLIST_FILE="YES",
              MACOSX_DEPLOYMENT_TARGET="27.0", SDKROOT="macosx", SWIFT_VERSION="6.0",
              ALWAYS_SEARCH_USER_PATHS="NO")
host = add("PBXNativeTarget", name="PreviewUITestApp", productName="PreviewUITestApp",
           productReference=host_product, productType="com.apple.product-type.application",
           buildConfigurationList=listing(**common, PRODUCT_BUNDLE_IDENTIFIER="org.mgt.fixture.PreviewUITestApp",
                                          PRODUCT_NAME="PreviewUITestApp", PRODUCT_MODULE_NAME="PreviewUITestApp"),
           buildPhases=[sources_phase(host_file)], buildRules=[], dependencies=[])
proxy = add("PBXContainerItemProxy", proxyType=1, remoteGlobalIDString=host, remoteInfo="PreviewUITestApp")
test = add("PBXNativeTarget", name="PreviewUITests", productName="PreviewUITests",
           productReference=test_product, productType="com.apple.product-type.bundle.ui-testing",
           buildConfigurationList=listing(**common, PRODUCT_BUNDLE_IDENTIFIER="org.mgt.fixture.PreviewUITests",
                                          TEST_TARGET_NAME="PreviewUITestApp", PRODUCT_NAME="PreviewUITests",
                                          PRODUCT_MODULE_NAME="PreviewUITests"),
           buildPhases=[sources_phase(test_file, paths_file)], buildRules=[],
           dependencies=[add("PBXTargetDependency", target=host, targetProxy=proxy)])
products = add("PBXGroup", children=[host_product, test_product], name="Products", sourceTree="<group>")
group = add("PBXGroup", children=[host_file, test_file, paths_file, products], sourceTree="<group>")
project = add("PBXProject", buildConfigurationList=listing(**common),
              compatibilityVersion="Xcode 14.0", developmentRegion="en", knownRegions=["en", "Base"],
              mainGroup=group, productRefGroup=products, projectDirPath="", projectRoot="",
              targets=[host, test], attributes={"TargetAttributes": {test: {"TestTargetID": host}}})
objects[proxy]["containerPortal"] = project
bundle = root / "NativeSpeedPreview.xcodeproj"
scheme_path = bundle / "xcshareddata/xcschemes"
scheme_path.mkdir(parents=True, exist_ok=True)
(bundle / "project.pbxproj").write_text("// !$*UTF8*$!\n" + write_value({
    "archiveVersion": 1, "classes": {}, "objectVersion": 56,
    "objects": objects, "rootObject": project
}) + "\n")

scheme = Element("Scheme", version="1.7")
build = SubElement(scheme, "BuildAction", parallelizeBuildables="NO", buildImplicitDependencies="YES")
entries = SubElement(build, "BuildActionEntries")
action = SubElement(scheme, "TestAction", buildConfiguration="Debug",
                    selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB",
                    selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB", shouldUseLaunchSchemeArgsEnv="YES")
testables = SubElement(action, "Testables")
for obj, name, suffix in [(host, "PreviewUITestApp", ".app"), (test, "PreviewUITests", ".xctest")]:
    entry = SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="YES",
                       buildForProfiling="NO", buildForArchiving="NO", buildForAnalyzing="NO")
    ref = dict(BuildableIdentifier="primary", BlueprintIdentifier=obj, BuildableName=name + suffix,
               BlueprintName=name, ReferencedContainer="container:NativeSpeedPreview.xcodeproj")
    SubElement(entry, "BuildableReference", **ref)
    if obj == test:
        SubElement(SubElement(testables, "TestableReference", skipped="NO", parallelizable="NO"),
                   "BuildableReference", **ref)
ElementTree(scheme).write(scheme_path / "NativeSpeedPreview.xcscheme", encoding="utf-8", xml_declaration=True)
