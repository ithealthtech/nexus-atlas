import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Fastify from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { loadConfig } from '../src/config.js';
import { HttpError } from '../src/errors.js';
import { registerAppDownload } from '../src/routes/updates.js';
import {
  DEFAULT_UPDATE_REPO,
  UPDATE_REPO,
  openWindowsApp,
  updateSource,
  windowsAppUrl,
} from '../src/services/update-source.js';
import { UpdateService } from '../src/services/updates.js';

const SYNDICATE = 'https://syndicate.syntrali.com/winamp/nexus-atlas';
const SETUP = 'AtlasForWindowsSetup.exe';

/** Records what was asked for, and answers with `reply`. */
function fake(reply: () => Response) {
  const asked: { url: string; auth: string | null }[] = [];
  const fn = (async (input: string | URL | Request, init?: RequestInit) => {
    asked.push({ url: String(input), auth: new Headers(init?.headers).get('authorization') });
    return reply();
  }) as typeof fetch;
  return { fn, asked };
}

let dir: string;
let tokenFile: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'atlas-source-'));
  tokenFile = join(dir, 'update-token');
  writeFileSync(tokenFile, 'abc123\n');
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

describe('the update repository', () => {
  it('is owner/repository on GitHub, or an https address', () => {
    for (const ok of ['o/r', SYNDICATE, 'https://git.example.com:8443/o/r.git']) expect(ok).toMatch(UPDATE_REPO);
    for (const bad of [
      'r',
      'http://git.example.com/o/r',
      'https://user:pw@git.example.com/o/r',
      `${SYNDICATE}/x`,
      'a/b c',
    ])
      expect(bad).not.toMatch(UPDATE_REPO);
  });

  it('knows where each kind of server lists releases and serves the desktop app', () => {
    const github = updateSource('o/r');
    expect(github).toMatchObject({ kind: 'github', label: 'o/r' });
    expect(github.releasesUrl).toBe('https://api.github.com/repos/o/r/releases?per_page=20');
    expect(updateSource('https://github.com/o/r.git')).toEqual(github);
    expect(windowsAppUrl(github, 'https://atlas.test')).toBe(
      `https://github.com/o/r/releases/latest/download/${SETUP}`,
    );

    const syndicate = updateSource(`${SYNDICATE}.git`);
    expect(syndicate).toMatchObject({ kind: 'forgejo', url: SYNDICATE });
    expect(syndicate.releasesUrl).toBe(
      'https://syndicate.syntrali.com/api/v1/repos/winamp/nexus-atlas/releases?limit=20',
    );
    expect(windowsAppUrl(syndicate, 'https://atlas.test')).toBe(`https://atlas.test/downloads/${SETUP}`);
  });
});

describe('moving off GitHub', () => {
  const repo = (saved?: string) =>
    loadConfig({
      DATABASE_URL: 'postgres://atlas@localhost/atlas',
      PUBLIC_URL: 'http://localhost:4318',
      ATLAS_MASTER_KEY: 'A'.repeat(43),
      ...(saved ? { ATLAS_UPDATE_REPO: saved } : {}),
    }).ATLAS_UPDATE_REPO;

  it('reads the old GitHub address, however it was saved, as Syndicate', () => {
    expect(repo()).toBe(DEFAULT_UPDATE_REPO);
    for (const old of [
      'ithealthtech/nexus-atlas',
      'IThealthtech/Nexus-Atlas',
      'https://github.com/ithealthtech/nexus-atlas',
      'https://github.com/ithealthtech/nexus-atlas.git',
    ])
      expect(repo(old)).toBe(DEFAULT_UPDATE_REPO);
  });

  it('leaves any other repository alone', () => {
    for (const other of ['someone/nexus-atlas', 'ithealthtech/other', SYNDICATE]) expect(repo(other)).toBe(other);
  });
});

describe('checking Syndicate for releases', () => {
  const release = { tag_name: 'v2.7.0', name: 'Atlas 2.7.0', body: 'Notes', draft: false, prerelease: false };

  it('sends the key and offers newer releases', async () => {
    const server = fake(() => Response.json([release]));
    const service = new UpdateService({ repo: SYNDICATE, tokenFile, current: '2.6.0', fetch: server.fn });
    const info = await service.info();
    expect(info.checkError).toBeNull();
    expect(info.available.map((r) => r.tag)).toEqual(['v2.7.0']);
    expect(info.repo).toBe('syndicate.syntrali.com/winamp/nexus-atlas');
    expect(server.asked).toEqual([{ url: updateSource(SYNDICATE).releasesUrl, auth: 'token abc123' }]);
  });

  it('says a key is needed when the repository is private', async () => {
    const server = fake(() => new Response('{}', { status: 404 }));
    const info = await new UpdateService({ repo: SYNDICATE, current: '2.6.0', fetch: server.fn }).info();
    expect(server.asked[0]!.auth).toBeNull();
    expect(info.checkError).toMatch(/404.*needs a key/);
  });

  it('reports a key file it cannot read instead of asking without it', async () => {
    const server = fake(() => Response.json([release]));
    const missing = join(dir, 'gone');
    const info = await new UpdateService({
      repo: SYNDICATE,
      tokenFile: missing,
      current: '2.6.0',
      fetch: server.fn,
    }).info();
    expect(info.checkError).toMatch(/key/);
    expect(server.asked).toEqual([]);
  });
});

describe('handing out Atlas for Windows', () => {
  async function get(url: string, reply: () => Response, repo = SYNDICATE) {
    const server = fake(reply);
    const app = Fastify();
    app.setErrorHandler((error, _req, res) =>
      res.status(error instanceof HttpError ? error.status : 500).send({ error: (error as Error).message }),
    );
    registerAppDownload(app, {
      open: (file) => openWindowsApp(file, { source: updateSource(repo), tokenFile, fetch: server.fn }),
      limiter: { check: () => undefined, fail: () => undefined },
    });
    const res = await app.inject({ method: 'GET', url });
    await app.close();
    return { res, asked: server.asked };
  }

  it('passes on the newest setup program and its checksum, using the key', async () => {
    const program = Buffer.from('MZ program');
    const { res, asked } = await get(
      `/downloads/${SETUP}`,
      () => new Response(program, { headers: { 'content-length': String(program.length) } }),
    );
    expect(res.statusCode).toBe(200);
    expect(res.rawPayload).toEqual(program);
    expect(res.headers['content-length']).toBe(String(program.length));
    expect(res.headers['cache-control']).toBe('no-store');
    expect(asked).toEqual([{ url: `${SYNDICATE}/releases/download/latest/${SETUP}`, auth: 'token abc123' }]);

    const sum = await get(`/downloads/${SETUP}.sha256`, () => new Response(`${'a'.repeat(64)}  ${SETUP}`));
    expect(sum.res.body).toContain('a'.repeat(64));
    expect(sum.asked[0]!.url).toBe(`${SYNDICATE}/releases/download/latest/${SETUP}.sha256`);
  });

  it('never passes on a sign-in page, an error, or any other file', async () => {
    const page = await get(
      `/downloads/${SETUP}`,
      () => new Response('<html>Sign in</html>', { headers: { 'content-type': 'text/html' } }),
    );
    expect(page.res.statusCode).toBe(502);
    expect((await get(`/downloads/${SETUP}`, () => new Response('no', { status: 404 }))).res.statusCode).toBe(404);
    const other = await get('/downloads/source.zip', () => new Response('x'));
    expect(other.res.statusCode).toBe(404);
    expect(other.asked).toEqual([]);
  });
});
