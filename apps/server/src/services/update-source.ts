import { readFile } from 'node:fs/promises';
import { WINDOWS_APP_SETUP } from '@atlas/shared';
import { HttpError } from '../errors.js';

/** Where releases come from: a repository on GitHub, or on a Forgejo or Gitea server such as Syndicate. */
export interface UpdateSource {
  kind: 'github' | 'forgejo';
  /** What people are shown: owner/repository, with the server's name in front when it isn't GitHub. */
  label: string;
  /** The repository's own page. */
  url: string;
  releasesUrl: string;
}

/** `owner/repository` (GitHub), or a repository's https address on any Forgejo or Gitea server. */
export const UPDATE_REPO = /^(?:[\w.-]+\/[\w.-]+|https:\/\/[A-Za-z0-9.-]+(?::\d{1,5})?\/[\w.-]+\/[\w.-]+)$/;

/** Syndicate's public download page: ready-made packages only, so no server needs a key. */
export const DEFAULT_UPDATE_REPO = 'https://syndicate.syntrali.com/winamp/atlas-releases';

const LEFT_BEHIND = /^(?:https:\/\/github\.com\/)?ithealthtech\/nexus-atlas(?:\.git)?$/i;

/**
 * Atlas left GitHub after 2.6.1. Servers set up before that have the old address saved, and the installer that brings
 * in 2.6.1 is still the previous one, which saves it again. So the old address means Syndicate, here and in
 * deploy/linux (install-atlas.sh and atlas-updater.sh).
 */
export const currentRepo = (saved: string) => (LEFT_BEHIND.test(saved) ? DEFAULT_UPDATE_REPO : saved);

export function updateSource(repo: string): UpdateSource {
  const clean = repo.replace(/\.git$/, '');
  const url = clean.startsWith('https://') ? new URL(clean) : new URL(`https://github.com/${clean}`);
  const path = url.pathname.slice(1);
  if (url.host === 'github.com')
    return {
      kind: 'github',
      label: path,
      url: `https://github.com/${path}`,
      releasesUrl: `https://api.github.com/repos/${path}/releases?per_page=20`,
    };
  return {
    kind: 'forgejo',
    label: `${url.host}/${path}`,
    url: `${url.origin}/${path}`,
    releasesUrl: `${url.origin}/api/v1/repos/${path}/releases?limit=20`,
  };
}

/** Request headers for the repository's server, with the read-only key when the repository is private. */
export async function updateHeaders(source: UpdateSource, tokenFile?: string): Promise<Record<string, string>> {
  const headers: Record<string, string> = {
    Accept: source.kind === 'github' ? 'application/vnd.github+json' : 'application/json',
    'User-Agent': 'msp-atlas-updater',
  };
  if (!tokenFile) return headers;
  // Read every time, so replacing the key needs no restart.
  let token: string;
  try {
    token = (await readFile(tokenFile, 'utf8')).trim();
  } catch {
    throw new Error("the key for the update server couldn't be read.");
  }
  if (token) headers.Authorization = `token ${token}`;
  return headers;
}

/**
 * Where people and Atlas for Windows download the setup program. GitHub's is a direct link. Any other server's goes
 * through Atlas, because its repository may be private and the app has no key for it.
 */
export const windowsAppUrl = (source: UpdateSource, publicOrigin: string) =>
  source.kind === 'github'
    ? `${source.url}/releases/latest/download/${WINDOWS_APP_SETUP}`
    : `${publicOrigin}/downloads/${WINDOWS_APP_SETUP}`;

/** Opens the newest release's setup program, or the checksum beside it, on a Forgejo or Gitea server. */
export async function openWindowsApp(
  file: string,
  options: { source: UpdateSource; tokenFile?: string; fetch?: typeof fetch },
): Promise<Response> {
  const missing = () =>
    new HttpError(404, "Atlas for Windows isn't available for download yet. Try again in a few minutes.");
  if (options.source.kind === 'github') throw missing();
  let res: Response;
  try {
    // Forgejo and Gitea take "latest" in place of a tag here.
    res = await (options.fetch ?? fetch)(`${options.source.url}/releases/download/latest/${file}`, {
      headers: { ...(await updateHeaders(options.source, options.tokenFile)), Accept: '*/*' },
      signal: AbortSignal.timeout(10 * 60_000),
    });
  } catch {
    throw new HttpError(502, "The update server couldn't be reached. Try again later.");
  }
  // A web page is a sign-in or error page, never the file.
  const page = /text\/html/i.test(res.headers.get('content-type') ?? '');
  if (res.ok && res.body && !page) return res;
  await res.body?.cancel();
  if (res.status === 404) throw missing();
  throw new HttpError(502, "The update server didn't hand over the download. Try again later.");
}
