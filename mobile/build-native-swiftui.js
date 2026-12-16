#!/usr/bin/env node
/**
 * 生成原生 SwiftUI 工程的 Xcode 项目文件与 Key 注入文件。
 *
 * 用法：node mobile/build-native-swiftui.js
 * 产物：
 *   mobile/native-swiftui/OralExpress.xcodeproj/project.pbxproj
 *   mobile/native-swiftui/Sources/OralExpress/Network/Keys.generated.swift
 *   mobile/native-swiftui/Resources/sentences.json, listening.json
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFileSync } = require('child_process');

const root = __dirname;
const projectRoot = path.join(root, 'native-swiftui');
const sourcesRoot = path.join(projectRoot, 'Sources', 'OralExpress');
const resourcesRoot = path.join(projectRoot, 'Resources');
const repoRoot = path.join(root, '..');

function ensureDir(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

function walkSwift(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walkSwift(full, out);
    else if (entry.name.endsWith('.swift')) out.push(full);
  }
  return out;
}

// ---------- 1. 注入 Key ----------

function loadConfig() {
  const candidates = [
    path.join(repoRoot, 'config.local.json'),
    path.join(root, 'config.local.json')
  ];
  for (const file of candidates) {
    if (fs.existsSync(file)) {
      try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { /* ignore */ }
    }
  }
  return {};
}

function generateKeys() {
  const config = loadConfig();
  const doubao = (config.doubao && config.doubao.api_key) || '';
  const deepseek = config.api_key || '';
  const deepseekBase = config.deepseek_base || 'https://api.deepseek.com';
  const deepseekModel = config.deepseek_model || 'deepseek-flash';
  const supabase = config.supabase || {};
  const out = `//  Keys.generated.swift
//  由 mobile/build-native-swiftui.js 根据 config.local.json 生成，请勿手工修改。

import Foundation

enum GeneratedKeys {
    static let doubao = "${escape(doubao)}"
    static let deepseek = "${escape(deepseek)}"
    static let deepseekBase = "${escape(deepseekBase)}"
    static let deepseekModel = "${escape(deepseekModel)}"
    static let supabaseURL = "${escape(supabase.url || '')}"
    static let supabaseAnonKey = "${escape(supabase.anonKey || '')}"
}
`;
  const target = path.join(sourcesRoot, 'Network', 'Keys.generated.swift');
  ensureDir(path.dirname(target));
  fs.writeFileSync(target, out, 'utf8');
  console.log(`Key 已注入: ${target}`);
}

function escape(value) {
  return String(value).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

// ---------- 2. 拷贝题库（编译为 MessagePack） ----------

// 极简 MessagePack 编码器（零依赖）：覆盖 null/bool/int/float/string/array/map
function encodeMsgPack(value) {
  const chunks = [];
  const push = (buf) => chunks.push(buf);

  const writeUInt = (n, bytes) => {
    const b = Buffer.alloc(bytes);
    b.writeUIntBE(n, 0, bytes);
    push(b);
  };

  const encodeString = (str) => {
    const raw = Buffer.from(str, 'utf8');
    const len = raw.length;
    if (len < 32) push(Buffer.from([0xa0 | len]));
    else if (len < 256) push(Buffer.from([0xd9, len]));
    else if (len < 65536) { push(Buffer.from([0xda])); writeUInt(len, 2); }
    else { push(Buffer.from([0xdb])); writeUInt(len, 4); }
    push(raw);
  };

  const encodeInt = (n) => {
    if (Number.isSafeInteger(n)) {
      if (n >= 0 && n <= 0x7f) push(Buffer.from([n]));
      else if (n < 0 && n >= -32) push(Buffer.from([0xe0 | (n + 32)]));
      else if (n >= 0) {
        if (n <= 0xff) push(Buffer.from([0xcc, n]));
        else if (n <= 0xffff) { push(Buffer.from([0xcd])); writeUInt(n, 2); }
        else if (n <= 0xffffffff) { push(Buffer.from([0xce])); writeUInt(n, 4); }
        else { push(Buffer.from([0xcf])); const b = Buffer.alloc(8); b.writeBigUInt64BE(BigInt(n)); push(b); }
      } else {
        if (n >= -0x80) push(Buffer.from([0xd0, n & 0xff]));
        else if (n >= -0x8000) { push(Buffer.from([0xd1])); const b = Buffer.alloc(2); b.writeInt16BE(n); push(b); }
        else if (n >= -0x80000000) { push(Buffer.from([0xd2])); const b = Buffer.alloc(4); b.writeInt32BE(n); push(b); }
        else { push(Buffer.from([0xd3])); const b = Buffer.alloc(8); b.writeBigInt64BE(BigInt(n)); push(b); }
      }
      return;
    }
    // 浮点
    push(Buffer.from([0xcb]));
    const b = Buffer.alloc(8);
    b.writeDoubleBE(n);
    push(b);
  };

  const encodeAny = (v) => {
    if (v === null || v === undefined) { push(Buffer.from([0xc0])); return; }
    if (typeof v === 'boolean') { push(Buffer.from([v ? 0xc3 : 0xc2])); return; }
    if (typeof v === 'number') { encodeInt(v); return; }
    if (typeof v === 'string') { encodeString(v); return; }
    if (Array.isArray(v)) {
      const len = v.length;
      if (len < 16) push(Buffer.from([0x90 | len]));
      else if (len < 65536) { push(Buffer.from([0xdc])); writeUInt(len, 2); }
      else { push(Buffer.from([0xdd])); writeUInt(len, 4); }
      v.forEach(encodeAny);
      return;
    }
    if (typeof v === 'object') {
      const entries = Object.entries(v).filter(([, val]) => val !== undefined);
      const len = entries.length;
      if (len < 16) push(Buffer.from([0x80 | len]));
      else if (len < 65536) { push(Buffer.from([0xde])); writeUInt(len, 2); }
      else { push(Buffer.from([0xdf])); writeUInt(len, 4); }
      for (const [k, val] of entries) {
        encodeString(k);
        encodeAny(val);
      }
      return;
    }
    throw new Error(`无法编码的类型: ${typeof v}`);
  };

  encodeAny(value);
  return Buffer.concat(chunks);
}

function buildMsgPackPack(name) {
  const from = path.join(repoRoot, 'data', `${name}.json`);
  const to = path.join(resourcesRoot, `${name}.msgpack`);
  if (!fs.existsSync(from)) {
    console.warn(`缺少题库: ${from}`);
    return;
  }
  const json = JSON.parse(fs.readFileSync(from, 'utf8'));
  const payload = {
    version: json.version,
    kind: name,
    total: json.total,
    sentences: json.sentences
  };
  const buf = encodeMsgPack(payload);
  fs.writeFileSync(to, buf);
  console.log(`题库已编译为 MessagePack: ${to}（${json.sentences.length} 句，${(buf.length / 1048576).toFixed(2)} MB）`);
}

function copyResources() {
  ensureDir(resourcesRoot);
  buildMsgPackPack('sentences');
  buildMsgPackPack('listening');
  ensureLaunchBackgroundColor();
}

// 启动屏背景色（纸色 #F3EEE4），与首屏同色，消除启动瞬间的白屏闪烁
function ensureLaunchBackgroundColor() {
  const dir = path.join(resourcesRoot, 'Assets.xcassets', 'LaunchBackground.colorset');
  ensureDir(dir);
  const contents = {
    colors: [{
      color: {
        'color-space': 'srgb',
        components: { alpha: '1.000', blue: '0.894', green: '0.933', red: '0.953' }
      },
      idiom: 'universal'
    }],
    info: { author: 'xcode', version: 1 }
  };
  fs.writeFileSync(path.join(dir, 'Contents.json'), JSON.stringify(contents, null, 2) + '\n');
}

// ---------- 3. 生成 App 图标 ----------

const assetsRoot = path.join(resourcesRoot, 'Assets.xcassets');
const appIconDir = path.join(assetsRoot, 'AppIcon.appiconset');
const appIconPng = path.join(appIconDir, 'AppIcon-1024.png');

function generateAppIcon() {
  ensureDir(appIconDir);
  if (!fs.existsSync(appIconPng)) {
    const os = require('os');
    const script = path.join(projectRoot, 'tools', 'icon-gen.swift');
    const rawPng = path.join(os.tmpdir(), 'oral-icon-raw.png');
    const baseJpeg = path.join(os.tmpdir(), 'oral-icon-base.jpg');
    try {
      execFileSync('swift', [script, rawPng], { stdio: 'inherit' });
      // NSImage 在 Retina 下输出 2x，且带 alpha；iOS 图标要求 1024x1024 且无 alpha。
      execFileSync('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '100', rawPng, '--out', baseJpeg], { stdio: 'ignore' });
      execFileSync('sips', ['-s', 'format', 'png', '-z', '1024', '1024', baseJpeg, '--out', appIconPng], { stdio: 'ignore' });
    } catch (err) {
      console.warn(`图标生成失败（可手动放置 ${appIconPng}）：${err.message}`);
    }
  }
  fs.writeFileSync(
    path.join(appIconDir, 'Contents.json'),
    JSON.stringify({
      images: [{ filename: 'AppIcon-1024.png', idiom: 'universal', platform: 'ios', size: '1024x1024' }],
      info: { author: 'xcode', version: 1 }
    }, null, 2) + '\n',
    'utf8'
  );
  fs.writeFileSync(
    path.join(assetsRoot, 'Contents.json'),
    JSON.stringify({ info: { author: 'xcode', version: 1 } }, null, 2) + '\n',
    'utf8'
  );
  console.log(`App 图标已就绪: ${appIconPng}`);
}

// ---------- 4. 生成 project.pbxproj ----------

// 稳定短 ID：同一个 key 永远得到同一个 24 位十六进制，方便重复生成不产生 diff。
const used = new Set();
function uid(key) {
  let base = crypto.createHash('sha1').update(key).digest('hex').toUpperCase();
  let id = base.slice(0, 24);
  let salt = 0;
  while (used.has(id)) {
    salt += 1;
    id = crypto.createHash('sha1').update(key + '#' + salt).digest('hex').toUpperCase().slice(0, 24);
  }
  used.add(id);
  return id;
}

function generateProject() {
  const swiftFiles = walkSwift(sourcesRoot).sort();
  const resourceFiles = ['sentences.msgpack', 'listening.msgpack']
    .map((name) => path.join(resourcesRoot, name))
    .filter((p) => fs.existsSync(p));

  const projectName = 'OralExpress';
  const targetName = 'OralExpressApp';
  const bundleId = 'com.oralexpress.native';

  const ids = {
    project: uid('project'),
    mainGroup: uid('mainGroup'),
    productsGroup: uid('productsGroup'),
    sourcesGroup: uid('sourcesGroup'),
    resourcesGroup: uid('resourcesGroup'),
    target: uid('target'),
    productRef: uid('productRef'),
    sourcesPhase: uid('sourcesPhase'),
    resourcesPhase: uid('resourcesPhase'),
    frameworksPhase: uid('frameworksPhase'),
    buildConfigListProject: uid('buildConfigListProject'),
    buildConfigListTarget: uid('buildConfigListTarget'),
    configProjectDebug: uid('configProjectDebug'),
    configProjectRelease: uid('configProjectRelease'),
    configTargetDebug: uid('configTargetDebug'),
    configTargetRelease: uid('configTargetRelease')
  };

  const fileRefs = [];
  const buildFiles = [];
  const sourceGroupChildren = [];
  const resourceGroupChildren = [];

  // Swift 源码：文件 path 使用相对项目根的完整路径（sourceTree = SOURCE_ROOT）
  for (const file of swiftFiles) {
    const rel = path.relative(projectRoot, file).split(path.sep).join('/');
    const name = path.basename(file);
    const fileRefId = uid('ref:' + rel);
    const buildId = uid('build:' + rel);
    fileRefs.push(`\t\t${fileRefId} /* ${name} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "${rel}"; sourceTree = SOURCE_ROOT; };`);
    buildFiles.push(`\t\t${buildId} /* ${name} in Sources */ = {isa = PBXBuildFile; fileRef = ${fileRefId} /* ${name} */; };`);
    sourceGroupChildren.push(`${fileRefId} /* ${name} */`);
    ids['buildFile:' + rel] = buildId;
    ids['fileRef:' + rel] = fileRefId;
  }

  for (const file of resourceFiles) {
    const name = path.basename(file);
    const rel = path.relative(projectRoot, file).split(path.sep).join('/');
    const fileRefId = uid('resref:' + name);
    const buildId = uid('resbuild:' + name);
    fileRefs.push(`\t\t${fileRefId} /* ${name} */ = {isa = PBXFileReference; lastKnownFileType = text.json; path = "${rel}"; sourceTree = SOURCE_ROOT; };`);
    buildFiles.push(`\t\t${buildId} /* ${name} in Resources */ = {isa = PBXBuildFile; fileRef = ${fileRefId} /* ${name} */; };`);
    resourceGroupChildren.push(`${fileRefId} /* ${name} */`);
    ids['resBuild:' + name] = buildId;
  }

  // App 图标资源目录（Assets.xcassets）
  const assetCatalog = path.join(resourcesRoot, 'Assets.xcassets');
  if (fs.existsSync(assetCatalog)) {
    const rel = path.relative(projectRoot, assetCatalog).split(path.sep).join('/');
    const fileRefId = uid('assetsref');
    const buildId = uid('assetsbuild');
    fileRefs.push(`\t\t${fileRefId} /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = "${rel}"; sourceTree = SOURCE_ROOT; };`);
    buildFiles.push(`\t\t${buildId} /* Assets.xcassets in Resources */ = {isa = PBXBuildFile; fileRef = ${fileRefId} /* Assets.xcassets */; };`);
    resourceGroupChildren.push(`${fileRefId} /* Assets.xcassets */`);
    ids.assetsBuild = buildId;
  }

  const sourceBuildRefs = swiftFiles
    .map((file) => {
      const rel = path.relative(projectRoot, file);
      const name = path.basename(file);
      return `\t\t\t\t${ids['buildFile:' + rel]} /* ${name} in Sources */,`;
    })
    .join('\n');

  const resourceBuildLines = resourceFiles.map((file) => {
    const name = path.basename(file);
    return `\t\t\t\t${ids['resBuild:' + name]} /* ${name} in Resources */,`;
  });
  if (ids.assetsBuild) {
    resourceBuildLines.push(`\t\t\t\t${ids.assetsBuild} /* Assets.xcassets in Resources */,`);
  }
  const resourceBuildRefs = resourceBuildLines.join('\n');

  const sourceChildren = sourceGroupChildren.join(',\n\t\t\t\t');
  const resourceChildren = resourceGroupChildren.join(',\n\t\t\t\t');

  const pbx = `// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {

/* Begin PBXBuildFile section */
${buildFiles.join('\n')}
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
${fileRefs.join('\n')}
		${ids.productRef} /* ${projectName}.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "${projectName}.app"; sourceTree = BUILT_PRODUCTS_DIR; };
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		${ids.frameworksPhase} /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		${ids.mainGroup} = {
			isa = PBXGroup;
			children = (
				${ids.sourcesGroup} /* Sources */,
				${ids.resourcesGroup} /* Resources */,
				${ids.productsGroup} /* Products */,
			);
			sourceTree = "<group>";
		};
		${ids.productsGroup} /* Products */ = {
			isa = PBXGroup;
			children = (
				${ids.productRef} /* ${projectName}.app */,
			);
			name = Products;
			sourceTree = "<group>";
		};
		${ids.sourcesGroup} /* Sources */ = {
			isa = PBXGroup;
			children = (
				${sourceChildren}
			);
			name = Sources;
			sourceTree = "<group>";
		};
		${ids.resourcesGroup} /* Resources */ = {
			isa = PBXGroup;
			children = (
				${resourceChildren}
			);
			name = Resources;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		${ids.target} /* ${targetName} */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = ${ids.buildConfigListTarget} /* Build configuration list for PBXNativeTarget "${targetName}" */;
			buildPhases = (
				${ids.sourcesPhase} /* Sources */,
				${ids.frameworksPhase} /* Frameworks */,
				${ids.resourcesPhase} /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = ${targetName};
			productName = ${projectName};
			productReference = ${ids.productRef} /* ${projectName}.app */;
			productType = "com.apple.product-type.application";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		${ids.project} /* Project object */ = {
			isa = PBXProject;
			attributes = {
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 2700;
				LastUpgradeCheck = 2700;
				TargetAttributes = {
					${ids.target} = {
						CreatedOnToolsVersion = 27.0;
					};
				};
			};
			buildConfigurationList = ${ids.buildConfigListProject} /* Build configuration list for PBXProject "${projectName}" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = zh_CN;
			hasScannedForEncodings = 0;
			knownRegions = (
				zh_CN,
				en,
				Base,
			);
			mainGroup = ${ids.mainGroup};
			productRefGroup = ${ids.productsGroup} /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				${ids.target} /* ${targetName} */,
			);
		};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		${ids.resourcesPhase} /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
${resourceBuildRefs}
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		${ids.sourcesPhase} /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
${sourceBuildRefs}
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
		${ids.configProjectDebug} /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				ENABLE_TESTABILITY = YES;
				GCC_C_LANGUAGE_STANDARD = gnu11;
				GCC_DYNAMIC_NO_PIC = NO;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				GCC_PREPROCESSOR_DEFINITIONS = (
					"DEBUG=1",
					"$(inherited)",
				);
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				MTL_FAST_MATH = YES;
				ONLY_ACTIVE_ARCH = YES;
				SDKROOT = iphoneos;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
			};
			name = Debug;
		};
		${ids.configProjectRelease} /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				ENABLE_NS_ASSERTIONS = NO;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_C_LANGUAGE_STANDARD = gnu11;
				GCC_NO_COMMON_BLOCKS = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MTL_ENABLE_DEBUG_INFO = NO;
				MTL_FAST_MATH = YES;
				SDKROOT = iphoneos;
				SWIFT_COMPILATION_MODE = wholemodule;
			};
			name = Release;
		};
		${ids.configTargetDebug} /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				DEVELOPMENT_TEAM = "";
				ENABLE_PREVIEWS = YES;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = Info.plist;
				INFOPLIST_KEY_CFBundleDisplayName = "口语直通车";
				INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 1.0;
				PRODUCT_BUNDLE_IDENTIFIER = ${bundleId};
				PRODUCT_NAME = ${projectName};
				SWIFT_EMIT_LOC_STRINGS = YES;
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			};
			name = Debug;
		};
		${ids.configTargetRelease} /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				DEVELOPMENT_TEAM = "";
				ENABLE_PREVIEWS = YES;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = Info.plist;
				INFOPLIST_KEY_CFBundleDisplayName = "口语直通车";
				INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 1.0;
				PRODUCT_BUNDLE_IDENTIFIER = ${bundleId};
				PRODUCT_NAME = ${projectName};
				SWIFT_EMIT_LOC_STRINGS = YES;
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		${ids.buildConfigListProject} /* Build configuration list for PBXProject "${projectName}" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				${ids.configProjectDebug} /* Debug */,
				${ids.configProjectRelease} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		${ids.buildConfigListTarget} /* Build configuration list for PBXNativeTarget "${targetName}" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				${ids.configTargetDebug} /* Debug */,
				${ids.configTargetRelease} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
/* End XCConfigurationList section */
	};
	rootObject = ${ids.project} /* Project object */;
}
`;

  const projectDir = path.join(projectRoot, `${projectName}.xcodeproj`);
  ensureDir(projectDir);
  fs.writeFileSync(path.join(projectDir, 'project.pbxproj'), pbx, 'utf8');
  console.log(`Xcode 工程已生成: ${projectDir}/project.pbxproj`);
  console.log(`Swift 文件数: ${swiftFiles.length}，资源数: ${resourceFiles.length}`);
}

generateKeys();
copyResources();
generateAppIcon();
generateProject();
