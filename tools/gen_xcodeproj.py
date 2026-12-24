#!/usr/bin/env python3
"""Generates VekturInterstellar.xcodeproj (classic explicit file references, Xcode 15+/26 compatible).
Run from the project root after adding or removing source files:  python3 tools/gen_xcodeproj.py
(Alternative: `brew install xcodegen && xcodegen` using project.yml.)"""
import hashlib, os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEAM = ""   # set your Apple Developer Team ID here or in Xcode > Signing & Capabilities
APP_ID = "com.dreammusictemple.vekturinterstellar"
EXT_ID = APP_ID + ".auv3"

def uid(*parts):
    return hashlib.md5("/".join(parts).encode()).hexdigest()[:24].upper()

def ftype(p):
    ext = os.path.splitext(p)[1]
    return {'.swift': 'sourcecode.swift', '.cpp': 'sourcecode.cpp.cpp', '.hpp': 'sourcecode.cpp.h', '.h': 'sourcecode.c.h',
            '.mm': 'sourcecode.cpp.objcpp', '.metal': 'sourcecode.metal', '.plist': 'text.plist.xml',
            '.xcassets': 'folder.assetcatalog', '.xcprivacy': 'text.xml', '.jpg': 'image.jpeg', '.png': 'image.png'}.get(ext, 'text')

def walk(folder, exts):
    out = []
    for dp, dn, fn in os.walk(os.path.join(ROOT, folder)):
        dn[:] = sorted(d for d in dn if not d.endswith('.xcassets'))
        for f in sorted(fn):
            if os.path.splitext(f)[1] in exts:
                out.append(os.path.relpath(os.path.join(dp, f), ROOT))
    return out

core_src = walk('Core', {'.cpp'})
core_hdr = walk('Core', {'.hpp', '.h'})
ext_src = walk('Extension', {'.swift', '.mm', '.metal'})
ext_hdr = walk('Extension', {'.h'})
app_src = walk('HostApp', {'.swift'})
unit_src = walk('XCTests/Unit', {'.swift'})
ui_src = walk('XCTests/UI', {'.swift'})
files = core_src + core_hdr + ext_src + ext_hdr + app_src + unit_src + ui_src + walk('Extension', {'.jpg', '.png'}) + [
    'Extension/Info.plist', 'Extension/PrivacyInfo.xcprivacy', 'HostApp/Info.plist', 'HostApp/PrivacyInfo.xcprivacy', 'HostApp/Assets.xcassets']

objs = []
def add(o): objs.append(o)

fref = {f: uid('ref', f) for f in files}
for f in files:
    add(f'\t\t{fref[f]} /* {os.path.basename(f)} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype(f)}; path = "{os.path.basename(f)}"; sourceTree = "<group>"; }};')

APP_PRODUCT, EXT_PRODUCT = uid('product', 'app'), uid('product', 'appex')
add(f'\t\t{APP_PRODUCT} /* VekturInterstellar.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = VekturInterstellar.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
UNIT_PRODUCT, UI_PRODUCT = uid('product', 'unit'), uid('product', 'ui')
add(f'\t\t{UNIT_PRODUCT} /* VekturInterstellarTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = VekturInterstellarTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')
add(f'\t\t{UI_PRODUCT} /* VekturInterstellarUITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = VekturInterstellarUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')
add(f'\t\t{EXT_PRODUCT} /* VekturInterstellarAU.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = VekturInterstellarAU.appex; sourceTree = BUILT_PRODUCTS_DIR; }};')

def build_files(target, paths):
    ids = []
    for p in paths:
        b = uid('bf', target, p); ids.append(b)
        add(f'\t\t{b} /* {os.path.basename(p)} */ = {{isa = PBXBuildFile; fileRef = {fref[p]}; }};')
    return ids

ext_sources = build_files('ext', ext_src + core_src)
ext_images = walk('Extension', {'.jpg', '.png'})
ext_res = build_files('extres', ['Extension/PrivacyInfo.xcprivacy'] + ext_images)
app_sources = build_files('app', app_src)
app_res = build_files('appres', ['HostApp/Assets.xcassets', 'HostApp/PrivacyInfo.xcprivacy'])
# Unit tests compile the extension's Swift + Objective-C++ + C++ sources (not the Metal shaders) so the AU runs in-process.
unit_sources = build_files('unit', unit_src + [f for f in ext_src if not f.endswith('.metal')] + core_src)
ui_sources = build_files('ui', ui_src)
EMBED_BF = uid('bf', 'embed')
add(f'\t\t{EMBED_BF} /* VekturInterstellarAU.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {EXT_PRODUCT}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};')

# groups (mirror the folder tree)
groups = {}
def group_for(path):
    d = os.path.dirname(path)
    parts = d.split('/') if d else []
    for i in range(1, len(parts) + 1):
        g = '/'.join(parts[:i]); groups.setdefault(g, set())
        if i > 1: groups['/'.join(parts[:i - 1])].add(('g', g))
    groups.setdefault(d, set()).add(('f', path))
for f in files: group_for(f)
MAIN, PRODUCTS = uid('group', 'main'), uid('group', 'products')
top = sorted(g for g in groups if '/' not in g)
for g, kids in groups.items():
    items = sorted(kids, key=lambda k: (k[0] == 'f', k[1]))
    ch = ', '.join((uid('group', k[1]) if k[0] == 'g' else fref[k[1]]) for k in items)
    add(f'\t\t{uid("group", g)} /* {os.path.basename(g)} */ = {{isa = PBXGroup; children = ({ch}, ); path = "{os.path.basename(g)}"; sourceTree = "<group>"; }};')
add(f'\t\t{MAIN} = {{isa = PBXGroup; children = ({", ".join(uid("group", g) for g in top)}, {PRODUCTS}, ); sourceTree = "<group>"; }};')
add(f'\t\t{PRODUCTS} /* Products */ = {{isa = PBXGroup; children = ({APP_PRODUCT}, {EXT_PRODUCT}, {UNIT_PRODUCT}, {UI_PRODUCT}, ); name = Products; sourceTree = "<group>"; }};')

def phase(isa, name, ids, extra=''):
    p = uid('phase', name)
    add(f'\t\t{p} /* {name} */ = {{isa = {isa}; buildActionMask = 2147483647; files = ({", ".join(ids)}{", " if ids else ""}); {extra}runOnlyForDeploymentPostprocessing = 0; }};')
    return p

ext_phases = [phase('PBXSourcesBuildPhase', 'ExtSources', ext_sources), phase('PBXFrameworksBuildPhase', 'ExtFrameworks', []),
              phase('PBXResourcesBuildPhase', 'ExtResources', ext_res)]
embed = phase('PBXCopyFilesBuildPhase', 'Embed Foundation Extensions', [EMBED_BF], 'dstPath = ""; dstSubfolderSpec = 13; name = "Embed Foundation Extensions"; ')
app_phases = [phase('PBXSourcesBuildPhase', 'AppSources', app_sources), phase('PBXFrameworksBuildPhase', 'AppFrameworks', []),
              phase('PBXResourcesBuildPhase', 'AppResources', app_res), embed]
unit_phases = [phase('PBXSourcesBuildPhase', 'UnitSources', unit_sources), phase('PBXFrameworksBuildPhase', 'UnitFrameworks', []),
               phase('PBXResourcesBuildPhase', 'UnitResources', [])]
ui_phases = [phase('PBXSourcesBuildPhase', 'UISources', ui_sources), phase('PBXFrameworksBuildPhase', 'UIFrameworks', []),
             phase('PBXResourcesBuildPhase', 'UIResources', [])]

PROJECT = uid('project')
APP_T, EXT_T = uid('target', 'app'), uid('target', 'ext')
PROXY, DEP = uid('proxy'), uid('dep')
add(f'\t\t{PROXY} /* PBXContainerItemProxy */ = {{isa = PBXContainerItemProxy; containerPortal = {PROJECT}; proxyType = 1; remoteGlobalIDString = {EXT_T}; remoteInfo = VekturInterstellarAU; }};')
add(f'\t\t{DEP} /* PBXTargetDependency */ = {{isa = PBXTargetDependency; target = {EXT_T}; targetProxy = {PROXY}; }};')
UNIT_T, UI_T = uid('target', 'unit'), uid('target', 'ui')
UI_PROXY, UI_DEP = uid('proxy', 'ui'), uid('dep', 'ui')
add(f'\t\t{UI_PROXY} /* PBXContainerItemProxy */ = {{isa = PBXContainerItemProxy; containerPortal = {PROJECT}; proxyType = 1; remoteGlobalIDString = {APP_T}; remoteInfo = VekturInterstellar; }};')
add(f'\t\t{UI_DEP} /* PBXTargetDependency */ = {{isa = PBXTargetDependency; target = {APP_T}; targetProxy = {UI_PROXY}; }};')

def settings(d):
    out = []
    for k, v in d.items():
        if isinstance(v, list): v = '(' + ', '.join(f'"{x}"' for x in v) + ', )'
        else: v = f'"{v}"'
        out.append(f'{k} = {v};')
    return ' '.join(out)

common_proj = {
    'ALWAYS_SEARCH_USER_PATHS': 'NO', 'CLANG_ENABLE_MODULES': 'YES', 'CLANG_ENABLE_OBJC_ARC': 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD': 'c++20', 'CLANG_CXX_LIBRARY': 'libc++', 'GCC_C_LANGUAGE_STANDARD': 'gnu17',
    'IPHONEOS_DEPLOYMENT_TARGET': '17.0', 'SDKROOT': 'iphoneos', 'SWIFT_VERSION': '5.0', 'TARGETED_DEVICE_FAMILY': '1,2',
    'ENABLE_USER_SCRIPT_SANDBOXING': 'YES', 'MTL_FAST_MATH': 'YES', 'ENABLE_STRICT_OBJC_MSGSEND': 'YES',
    'CLANG_WARN_DOCUMENTATION_COMMENTS': 'NO', 'MARKETING_VERSION': '1.0.0', 'CURRENT_PROJECT_VERSION': '1',
    'DEVELOPMENT_TEAM': TEAM, 'CODE_SIGN_STYLE': 'Automatic', 'SUPPORTS_MACCATALYST': 'NO',
}
debug_proj = dict(common_proj, **{'DEBUG_INFORMATION_FORMAT': 'dwarf', 'ONLY_ACTIVE_ARCH': 'YES', 'GCC_OPTIMIZATION_LEVEL': '0',
                                  'SWIFT_OPTIMIZATION_LEVEL': '-Onone', 'SWIFT_ACTIVE_COMPILATION_CONDITIONS': 'DEBUG', 'MTL_ENABLE_DEBUG_INFO': 'INCLUDE_SOURCE',
                                  'GCC_PREPROCESSOR_DEFINITIONS': ['DEBUG=1', '$(inherited)'], 'ENABLE_TESTABILITY': 'YES'})
release_proj = dict(common_proj, **{'DEBUG_INFORMATION_FORMAT': 'dwarf-with-dsym', 'SWIFT_OPTIMIZATION_LEVEL': '-O',
                                    'SWIFT_COMPILATION_MODE': 'wholemodule', 'VALIDATE_PRODUCT': 'YES', 'GCC_OPTIMIZATION_LEVEL': 's',
                                    'MTL_ENABLE_DEBUG_INFO': 'NO', 'ENABLE_NS_ASSERTIONS': 'NO'})
app_set = {'PRODUCT_NAME': 'VekturInterstellar', 'PRODUCT_BUNDLE_IDENTIFIER': APP_ID, 'INFOPLIST_FILE': 'HostApp/Info.plist',
           'GENERATE_INFOPLIST_FILE': 'NO', 'ASSETCATALOG_COMPILER_APPICON_NAME': 'AppIcon',
           'LD_RUNPATH_SEARCH_PATHS': ['$(inherited)', '@executable_path/Frameworks'], 'SWIFT_EMIT_LOC_STRINGS': 'YES'}
ext_set = {'PRODUCT_NAME': 'VekturInterstellarAU', 'PRODUCT_BUNDLE_IDENTIFIER': EXT_ID, 'INFOPLIST_FILE': 'Extension/Info.plist',
           'GENERATE_INFOPLIST_FILE': 'NO', 'SKIP_INSTALL': 'YES', 'APPLICATION_EXTENSION_API_ONLY': 'YES',
           'SWIFT_OBJC_BRIDGING_HEADER': 'Extension/VekturInterstellarAU-Bridging-Header.h',
           'HEADER_SEARCH_PATHS': ['$(inherited)', '$(SRCROOT)/Core', '$(SRCROOT)/Extension/Bridge'],
           'LD_RUNPATH_SEARCH_PATHS': ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'],
           'OTHER_CPLUSPLUSFLAGS': ['$(inherited)', '-ffp-contract=off']}

unit_set = {'PRODUCT_NAME': 'VekturInterstellarTests', 'PRODUCT_BUNDLE_IDENTIFIER': APP_ID + '.tests', 'GENERATE_INFOPLIST_FILE': 'YES',
            'SWIFT_OBJC_BRIDGING_HEADER': 'Extension/VekturInterstellarAU-Bridging-Header.h',
            'HEADER_SEARCH_PATHS': ['$(inherited)', '$(SRCROOT)/Core', '$(SRCROOT)/Extension/Bridge'],
            'OTHER_CPLUSPLUSFLAGS': ['$(inherited)', '-ffp-contract=off'],
            'LD_RUNPATH_SEARCH_PATHS': ['$(inherited)', '@executable_path/Frameworks', '@loader_path/Frameworks']}
ui_set = {'PRODUCT_NAME': 'VekturInterstellarUITests', 'PRODUCT_BUNDLE_IDENTIFIER': APP_ID + '.uitests', 'GENERATE_INFOPLIST_FILE': 'YES',
          'TEST_TARGET_NAME': 'VekturInterstellar',
          'LD_RUNPATH_SEARCH_PATHS': ['$(inherited)', '@executable_path/Frameworks', '@loader_path/Frameworks']}

def config_list(name, debug, release):
    d, r, l = uid('cfg', name, 'd'), uid('cfg', name, 'r'), uid('cfglist', name)
    add(f'\t\t{d} /* Debug */ = {{isa = XCBuildConfiguration; buildSettings = {{ {settings(debug)} }}; name = Debug; }};')
    add(f'\t\t{r} /* Release */ = {{isa = XCBuildConfiguration; buildSettings = {{ {settings(release)} }}; name = Release; }};')
    add(f'\t\t{l} /* Build configuration list for {name} */ = {{isa = XCConfigurationList; buildConfigurations = ({d}, {r}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};')
    return l

proj_cfg = config_list('project', debug_proj, release_proj)
app_cfg = config_list('app', app_set, app_set)
ext_cfg = config_list('ext', ext_set, ext_set)
unit_cfg = config_list('unit', unit_set, unit_set)
ui_cfg = config_list('ui', ui_set, ui_set)

add(f'\t\t{APP_T} /* VekturInterstellar */ = {{isa = PBXNativeTarget; buildConfigurationList = {app_cfg}; buildPhases = ({", ".join(app_phases)}, ); buildRules = ( ); dependencies = ({DEP}, ); name = VekturInterstellar; productName = VekturInterstellar; productReference = {APP_PRODUCT}; productType = "com.apple.product-type.application"; }};')
add(f'\t\t{EXT_T} /* VekturInterstellarAU */ = {{isa = PBXNativeTarget; buildConfigurationList = {ext_cfg}; buildPhases = ({", ".join(ext_phases)}, ); buildRules = ( ); dependencies = ( ); name = VekturInterstellarAU; productName = VekturInterstellarAU; productReference = {EXT_PRODUCT}; productType = "com.apple.product-type.app-extension"; }};')
add(f'\t\t{UNIT_T} /* VekturInterstellarTests */ = {{isa = PBXNativeTarget; buildConfigurationList = {unit_cfg}; buildPhases = ({", ".join(unit_phases)}, ); buildRules = ( ); dependencies = ( ); name = VekturInterstellarTests; productName = VekturInterstellarTests; productReference = {UNIT_PRODUCT}; productType = "com.apple.product-type.bundle.unit-test"; }};')
add(f'\t\t{UI_T} /* VekturInterstellarUITests */ = {{isa = PBXNativeTarget; buildConfigurationList = {ui_cfg}; buildPhases = ({", ".join(ui_phases)}, ); buildRules = ( ); dependencies = ({UI_DEP}, ); name = VekturInterstellarUITests; productName = VekturInterstellarUITests; productReference = {UI_PRODUCT}; productType = "com.apple.product-type.bundle.ui-testing"; }};')
add(f'\t\t{PROJECT} /* Project object */ = {{isa = PBXProject; attributes = {{BuildIndependentTargetsInParallel = 1; LastSwiftUpdateCheck = 2600; LastUpgradeCheck = 2600; ORGANIZATIONNAME = "Dream Music Temple"; TargetAttributes = {{ {APP_T} = {{CreatedOnToolsVersion = 26.0; }}; {EXT_T} = {{CreatedOnToolsVersion = 26.0; }}; {UNIT_T} = {{CreatedOnToolsVersion = 26.0; }}; {UI_T} = {{CreatedOnToolsVersion = 26.0; TestTargetID = {APP_T}; }}; }}; }}; buildConfigurationList = {proj_cfg}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base, ); mainGroup = {MAIN}; productRefGroup = {PRODUCTS}; projectDirPath = ""; projectRoot = ""; targets = ({APP_T}, {EXT_T}, {UNIT_T}, {UI_T}, ); }};')

text = '// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 56;\n\tobjects = {\n' + '\n'.join(objs) + f'\n\t}};\n\trootObject = {PROJECT} /* Project object */;\n}}\n'
proj = os.path.join(ROOT, 'VekturInterstellar.xcodeproj')
os.makedirs(os.path.join(proj, 'xcshareddata', 'xcschemes'), exist_ok=True)
open(os.path.join(proj, 'project.pbxproj'), 'w').write(text)

scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{APP_T}" BuildableName = "VekturInterstellar.app" BlueprintName = "VekturInterstellar" ReferencedContainer = "container:VekturInterstellar.xcodeproj"></BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO" parallelizable = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{UNIT_T}" BuildableName = "VekturInterstellarTests.xctest" BlueprintName = "VekturInterstellarTests" ReferencedContainer = "container:VekturInterstellar.xcodeproj"></BuildableReference>
         </TestableReference>
         <TestableReference skipped = "NO" parallelizable = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{UI_T}" BuildableName = "VekturInterstellarUITests.xctest" BlueprintName = "VekturInterstellarUITests" ReferencedContainer = "container:VekturInterstellar.xcodeproj"></BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{APP_T}" BuildableName = "VekturInterstellar.app" BlueprintName = "VekturInterstellar" ReferencedContainer = "container:VekturInterstellar.xcodeproj"></BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"></ArchiveAction>
</Scheme>
'''
open(os.path.join(proj, 'xcshareddata', 'xcschemes', 'VekturInterstellar.xcscheme'), 'w').write(scheme)
print(f'{len(files)} files, {len(objs)} objects -> VekturInterstellar.xcodeproj')
