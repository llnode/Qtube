#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');
const TOOLS_NODE_MODULES = join(BRIDGE_DIR, '.build-tools', 'node_modules');

async function loadTool(relPath, fallbackPkg) {
  const localPath = join(TOOLS_NODE_MODULES, relPath);
  if (existsSync(localPath)) {
    return import(pathToFileURL(localPath).href);
  }
  return import(fallbackPkg);
}

const esbuildMod = await loadTool('esbuild/lib/main.js', 'esbuild');
const esbuild = esbuildMod.default || esbuildMod;

const obfMod = await loadTool('javascript-obfuscator/dist/index.js', 'javascript-obfuscator');
const JavaScriptObfuscator = obfMod.default || obfMod;

const stageDir = resolve(process.argv[2] || join(BRIDGE_DIR, '.bundle-stage'));
const serverSrcPath = join(BRIDGE_DIR, 'src', 'server.mjs');
const pkgJsonPath = join(BRIDGE_DIR, 'package.json');

const serverSrc = readFileSync(serverSrcPath, 'utf8');
const versionMatch = serverSrc.match(/BRIDGE_VERSION\s*=\s*['"]([0-9]+\.[0-9]+\.[0-9]+)['"]/);
if (!versionMatch) {
  throw new Error('Cannot parse BRIDGE_VERSION from bridge/src/server.mjs');
}
const bridgeVersion = versionMatch[1];
const pkgJson = JSON.parse(readFileSync(pkgJsonPath, 'utf8'));
if (pkgJson.version !== bridgeVersion) {
  throw new Error(
    `Version mismatch: bridge/package.json (${pkgJson.version}) !== bridge/src/server.mjs (${bridgeVersion})`
  );
}

async function bundleAndObfuscate({ entrySource, label, appendVersionExport = false }) {
  const built = await esbuild.build({
    stdin: {
      contents: entrySource,
      resolveDir: BRIDGE_DIR,
      sourcefile: `${label}-entry.mjs`,
      loader: 'js',
    },
    bundle: true,
    platform: 'node',
    format: 'esm',
    target: 'node22',
    minify: true,
    legalComments: 'none',
    external: ['youtubei.js'],
    write: false,
  });

  if (!built.outputFiles || built.outputFiles.length === 0) {
    throw new Error(`esbuild produced no output for ${label}`);
  }
  const bundledCode = built.outputFiles[0].text;

  const obfuscated = JavaScriptObfuscator.obfuscate(bundledCode, {
    target: 'node',
    compact: true,
    identifierNamesGenerator: 'hexadecimal',
    renameGlobals: false,
    stringArray: true,
    stringArrayEncoding: ['base64'],
    stringArrayRotate: true,
    stringArrayShuffle: true,
    stringArrayThreshold: 0.8,
    stringArrayCallsTransform: true,
    stringArrayCallsTransformThreshold: 0.75,
    stringArrayWrappersCount: 2,
    stringArrayWrappersChainedCalls: true,
    stringArrayWrappersType: 'function',
    controlFlowFlattening: true,
    controlFlowFlatteningThreshold: 0.25,
    numbersToExpressions: true,
    simplify: true,
    deadCodeInjection: false,
    debugProtection: false,
    selfDefending: false,
    splitStrings: false,
    unicodeEscapeSequence: false,
  }).getObfuscatedCode();

  if (appendVersionExport) {
    // Preserves verbatim version marker for zero-SSH OTA compatibility with all prior v1.3.x containers.
    return `${obfuscated}\nexport const BRIDGE_VERSION = '${bridgeVersion}';\n`;
  }
  return `${obfuscated}\n`;
}

rmSync(stageDir, { recursive: true, force: true });
mkdirSync(join(stageDir, 'src'), { recursive: true });

const staticFiles = [
  'Dockerfile',
  'package.json',
  'docker-compose.yml',
  'docker-compose.https.yml',
  'Caddyfile',
  'install.sh',
  '.env.example',
];

for (const rel of staticFiles) {
  copyFileSync(join(BRIDGE_DIR, rel), join(stageDir, rel));
}
chmodSync(join(stageDir, 'install.sh'), 0o755);

const serverOut = await bundleAndObfuscate({
  entrySource: `import './src/server.mjs';\n`,
  label: 'server',
  appendVersionExport: true,
});
const bootstrapOut = await bundleAndObfuscate({
  entrySource: `import './src/bootstrap.mjs';\n`,
  label: 'bootstrap',
  appendVersionExport: false,
});

const stagedServer = join(stageDir, 'src', 'server.mjs');
const stagedBootstrap = join(stageDir, 'src', 'bootstrap.mjs');
writeFileSync(stagedServer, serverOut, 'utf8');
writeFileSync(stagedBootstrap, bootstrapOut, 'utf8');

// Verify syntax & OTA version contract before packing.
execFileSync(process.execPath, ['--check', stagedServer], { stdio: 'pipe' });
execFileSync(process.execPath, ['--check', stagedBootstrap], { stdio: 'pipe' });

const verifyMatch = readFileSync(stagedServer, 'utf8').match(
  /BRIDGE_VERSION\s*=\s*['"]([0-9]+\.[0-9]+\.[0-9]+)['"]/
);
if (!verifyMatch || verifyMatch[1] !== bridgeVersion) {
  throw new Error('Staged obfuscated server.mjs failed BRIDGE_VERSION regex check');
}

const serverKb = (statSync(stagedServer).size / 1024).toFixed(1);
const bootKb = (statSync(stagedBootstrap).size / 1024).toFixed(1);
console.log(
  `[pack-bundle] staged v${bridgeVersion} (obfuscated ESM: server.mjs=${serverKb} KB, bootstrap.mjs=${bootKb} KB)`
);
