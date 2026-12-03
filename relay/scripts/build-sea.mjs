#!/usr/bin/env node
/**
 * Build the relay as a self-contained Node.js single executable application.
 *
 * The relay source is ESM TypeScript. Node's SEA format only accepts a
 * CommonJS entry, so esbuild first flattens the source into one CJS bundle.
 * The resulting blob is injected into a copy of the running Node binary with
 * postject; the output has no runtime dependency on Node or node_modules.
 */
import { createHash } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { chmod, copyFile, mkdir, readFile, stat, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';
import { inject } from 'postject';

const relayRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const repoRoot = path.resolve(relayRoot, '..');
const buildDir = path.join(repoRoot, 'build', 'relay-sea');
const distDir = path.join(repoRoot, 'dist');
const bundlePath = path.join(buildDir, 'relay-bundle.cjs');
const blobPath = path.join(buildDir, 'sea-prep.blob');
const configPath = path.join(buildDir, 'sea-config.json');
const nodeBinary = process.execPath;
const nodeMajor = Number(process.versions.node.split('.')[0]);
if (Number.isNaN(nodeMajor) || nodeMajor !== 24) {
    throw new Error(`Node.js 24 is required, got ${process.version}`);
}

const platformName = process.platform === 'win32' ? 'windows' : process.platform;
const archName = process.arch === 'x64' ? 'x64' : process.arch;
const defaultOutput = `pingpong-relay-${platformName}-${archName}${process.platform === 'win32' ? '.exe' : ''}`;
const outputPath = path.join(distDir, process.env.OUTPUT_NAME ?? defaultOutput);

await mkdir(buildDir, { recursive: true });
await mkdir(distDir, { recursive: true });

await build({
    entryPoints: [path.join(relayRoot, 'src/server.ts')],
    outfile: bundlePath,
    bundle: true,
    platform: 'node',
    format: 'cjs',
    target: 'node24',
    sourcemap: false,
    logLevel: 'info',
});

const seaConfig = {
    main: bundlePath,
    output: blobPath,
    disableExperimentalSEAWarning: true,
    useSnapshot: false,
    useCodeCache: false,
};
await writeFile(configPath, `${JSON.stringify(seaConfig, null, 4)}\n`, 'utf8');
execFileSync(nodeBinary, ['--experimental-sea-config', configPath], { stdio: 'inherit' });

await copyFile(nodeBinary, outputPath);
await chmod(outputPath, 0o755);
await inject(outputPath, 'NODE_SEA_BLOB', await readFile(blobPath), {
    sentinelFuse: 'NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2',
});

const smoke = spawn(outputPath, ['--port=0', '--bind=127.0.0.1'], {
    stdio: ['ignore', 'pipe', 'pipe'],
});
let smokeOutput = '';
const smokeResult = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve(false), 5_000);
    const finish = (ok) => {
        clearTimeout(timer);
        smoke.kill('SIGTERM');
        resolve(ok);
    };
    smoke.stdout.on('data', (chunk) => {
        smokeOutput += chunk.toString();
        if (smokeOutput.includes('RELAY_SERVER_READY')) finish(true);
    });
    smoke.stderr.on('data', (chunk) => {
        smokeOutput += chunk.toString();
    });
    smoke.on('error', () => finish(false));
    smoke.on('exit', (code) => {
        if (!smokeOutput.includes('RELAY_SERVER_READY')) finish(false);
        else if (code !== 0 && code !== null) resolve(true);
    });
});
if (!smokeResult) {
    throw new Error(`relay executable smoke test failed:\n${smokeOutput}`);
}
const digest = createHash('sha256').update(await readFile(outputPath)).digest('hex');
await writeFile(`${outputPath}.sha256`, `${digest}  ${path.basename(outputPath)}\n`, 'utf8');
console.log(`Built: ${outputPath}`);
console.log(`SHA-256: ${digest}`);
console.log(`Size: ${(await stat(outputPath)).size}`);
