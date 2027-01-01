/**
 * Builds the ready-to-install package that Atlas servers update from, and that is attached to each release on
 * Syndicate's public download page:
 *
 *   npm ci && npm run build && npm run build:package
 *
 * It writes artifacts/msp-atlas-<version>.tar.gz, its SHA-256 checksum, and a copy of the Linux installer. The page
 * is public and the source is not, so the package holds only what a server runs: compiled and minified programs, the
 * web app, the database migrations, the libraries Atlas uses, and the install scripts. No TypeScript, source maps,
 * tests or internal documents. The same package works on Linux, Windows and Docker (none of the libraries is built
 * for one system; that is checked below).
 */
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, posix, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { transformSync } from 'esbuild';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const OUT = join(ROOT, 'artifacts');
const readJson = (file) => JSON.parse(readFileSync(file, 'utf8'));
const { version } = readJson(join(ROOT, 'package.json'));
const lock = readJson(join(ROOT, 'package-lock.json')).packages;
const name = `msp-atlas-${version}`;
const STAGE = join(OUT, name);

const files = (dir) =>
  readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => join(entry.parentPath, entry.name));

function copy(from, to = from, filter = () => true) {
  const source = join(ROOT, from);
  if (!existsSync(source)) throw new Error(`${from} is missing. Run "npm ci" and "npm run build" first.`);
  cpSync(source, join(STAGE, to), { recursive: true, dereference: true, filter });
}

/** Compiled server code: minified, without source maps or type declarations. */
function copyProgram(from, to) {
  copy(from, to, (path) => !/\.(map|d\.ts|tsbuildinfo)$/.test(path));
  for (const file of files(join(STAGE, to))) {
    if (!file.endsWith('.js')) continue;
    // keepNames: error and class names end up in logs, so they stay as written.
    const { code } = transformSync(readFileSync(file, 'utf8'), {
      loader: 'js',
      format: 'esm',
      target: 'node22',
      minify: true,
      keepNames: true,
      legalComments: 'none',
    });
    writeFileSync(file, code);
  }
}

/** Where Node.js finds `dependency` from the package at `from`, as a path in package-lock.json. */
function locate(dependency, from) {
  for (let dir = from; ; dir = posix.dirname(dir)) {
    const base = dir === '.' ? '' : `${dir}/`;
    const path = `${base}node_modules/${dependency}`;
    if (lock[path]) return path;
    if (dir === '.') return null;
  }
}

/** Every library the server needs to run, leaving out the build tools and the web app's own libraries. */
function libraries() {
  const found = new Set();
  const queue = ['apps/server', 'packages/db', 'packages/shared'];
  for (const from of queue) {
    const entry = lock[from];
    const optionalPeers = entry.peerDependenciesMeta ?? {};
    const needed = [
      ...Object.keys(entry.dependencies ?? {}),
      ...Object.keys(entry.peerDependencies ?? {}).filter((peer) => !optionalPeers[peer]?.optional),
    ];
    for (const dependency of [...needed, ...Object.keys(entry.optionalDependencies ?? {})]) {
      if (dependency.startsWith('@atlas/')) continue;
      const path = locate(dependency, from);
      if (!path) {
        if (needed.includes(dependency))
          throw new Error(`${dependency}, needed by ${from}, isn't in package-lock.json.`);
        continue;
      }
      if (found.has(path)) continue;
      const { os, cpu, hasInstallScript } = lock[path];
      if (os || cpu || hasInstallScript)
        throw new Error(`${path} is built for one system, so one package can't serve every server.`);
      found.add(path);
      queue.push(path);
    }
  }
  return [...found].sort();
}

/** Stops the build if anything that shouldn't be public is in the package. */
function checkNothingPrivate() {
  const own = files(STAGE).map((file) => relative(STAGE, file).split(sep).join('/'));
  const wrong = own.filter((file) => {
    const library = file.startsWith('node_modules/') && !file.startsWith('node_modules/@atlas/');
    if (/\.map$/.test(file)) return true;
    if (library) return false;
    if (/\.(ts|tsx|cs|csproj|tsbuildinfo)$|(^|\/)(src|test|e2e|docs)\/|(^|\/)\.env$/.test(file)) return true;
    return /\.(js|css)$/.test(file) && /[#@] sourceMappingURL=/.test(readFileSync(join(STAGE, file), 'utf8'));
  });
  if (wrong.length) throw new Error(`These must not be in the package:\n${wrong.join('\n')}`);
}

rmSync(STAGE, { recursive: true, force: true });
mkdirSync(STAGE, { recursive: true });

for (const file of ['package.json', 'apps/server/package.json']) copy(file);
copyProgram('apps/server/dist', 'apps/server/dist');
copy('apps/server/report-fonts');
// The web app is already minified by its own build.
copy('apps/web/dist', 'apps/web/dist', (path) => !path.endsWith('.map'));
for (const file of files(join(STAGE, 'apps/web/dist')).filter((path) => /\.(js|css)$/.test(path))) {
  const text = readFileSync(file, 'utf8');
  writeFileSync(
    file,
    text.replace(/\n?(?:\/\/[#@] sourceMappingURL=\S+|\/\*[#@] sourceMappingURL=\S+ ?\*\/)\s*$/, '\n'),
  );
}
// Atlas's own two libraries, as real folders where npm would have made links: links don't survive on Windows.
for (const library of ['db', 'shared']) {
  copy(`packages/${library}/package.json`, `node_modules/@atlas/${library}/package.json`);
  copyProgram(`packages/${library}/dist`, `node_modules/@atlas/${library}/dist`);
}
copy('packages/db/drizzle', 'node_modules/@atlas/db/drizzle');
for (const path of libraries())
  copy(path, path, (file) => {
    const inside = relative(join(ROOT, path), file).split(sep).join('/');
    // Nested libraries are copied on their own, when they're needed.
    return !/(^|\/)node_modules(\/|$)/.test(inside) && !/\.(map|d\.[cm]?ts)$/.test(inside);
  });
for (const file of ['deploy/docker-compose.yml', 'deploy/Caddyfile', '.env.example', 'deploy/windows', 'deploy/rmm'])
  copy(file);
for (const file of ['install-atlas.sh', 'atlas-updater.sh', 'atlas-access.sh']) copy(`deploy/linux/${file}`);
copy('deploy/Dockerfile.package', 'Dockerfile');
copy('CHANGELOG.md');

checkNothingPrivate();

const archive = `${name}.tar.gz`;
// Relative names from inside the folder: Windows' and GNU tar read "D:\..." differently.
const tar = spawnSync('tar', ['-czf', archive, name], { cwd: OUT, stdio: 'inherit' });
if (tar.status !== 0) throw new Error('tar could not write the package.');
rmSync(STAGE, { recursive: true, force: true });
const bytes = readFileSync(join(OUT, archive));
const hash = createHash('sha256').update(bytes).digest('hex');
writeFileSync(join(OUT, `${archive}.sha256`), `${hash}  ${archive}\n`);
// The installer on its own, for a first install: .../releases/download/latest/install-atlas.sh
cpSync(join(ROOT, 'deploy/linux/install-atlas.sh'), join(OUT, 'install-atlas.sh'));
console.log(`artifacts/${archive}  ${(bytes.length / 1024 / 1024).toFixed(1)} MB  ${hash}`);
