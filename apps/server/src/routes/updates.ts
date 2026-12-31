import type { FastifyInstance, FastifyRequest, onRequestHookHandler } from 'fastify';
import { Readable } from 'node:stream';
import type { ReadableStream } from 'node:stream/web';
import type { Database } from '@atlas/db';
import { WINDOWS_APP_SETUP } from '@atlas/shared';
import { requireAdmin } from '../authz.js';
import { HttpError } from '../errors.js';
import type { UpdateService } from '../services/updates.js';
import { securityEvent } from '../services/security-log.js';

/** The Updates page: newer releases, and asking the server's updater to install one (administrators only). */
export function registerUpdateRoutes(
  app: FastifyInstance,
  deps: {
    db: Database;
    authed: { onRequest: onRequestHookHandler };
    recent: (req: FastifyRequest) => void;
    updates: UpdateService;
  },
) {
  const { db, authed, recent, updates } = deps;
  const admin = (req: FastifyRequest) => {
    const actor = req.session!.actor;
    requireAdmin(actor);
    return actor;
  };

  app.get('/api/updates', authed, async (req) => {
    admin(req);
    return updates.info();
  });

  app.post('/api/updates/check', authed, async (req) => {
    admin(req);
    return updates.info(true);
  });

  // Installing restarts Atlas for everyone, so it needs a fresh password confirmation and is logged.
  app.post<{ Body: { tag?: unknown } }>('/api/updates/apply', authed, async (req, reply) => {
    const actor = admin(req);
    recent(req);
    const tag = req.body?.tag;
    if (typeof tag !== 'string' || tag.length > 40) throw new HttpError(400, 'Choose a release.');
    const run = await updates.request(tag, actor.name);
    await securityEvent(db, {
      orgId: actor.orgId,
      userId: actor.id,
      actor: actor.name,
      action: 'Update requested',
      detail: tag,
      ip: req.ip,
    });
    return reply.status(202).send(run);
  });
}

/**
 * The Atlas for Windows setup program and its checksum, passed on from the update repository. No sign-in: the app
 * fetches its own update without one, and the program is the same for everybody.
 */
export function registerAppDownload(
  app: FastifyInstance,
  deps: {
    open: (file: string) => Promise<Response>;
    limiter: { check: (key: string) => void; fail: (key: string) => void };
  },
) {
  for (const file of [WINDOWS_APP_SETUP, `${WINDOWS_APP_SETUP}.sha256`]) {
    // Without exposeHeadRoute: false, a HEAD request would fetch the whole program to throw it away.
    app.get(`/downloads/${file}`, { exposeHeadRoute: false }, async (req, reply) => {
      deps.limiter.check(req.ip);
      deps.limiter.fail(req.ip);
      const res = await deps.open(file);
      const length = res.headers.get('content-length');
      if (length && !res.headers.get('content-encoding')) reply.header('Content-Length', length);
      return reply
        .header('Content-Type', 'application/octet-stream')
        .header('Content-Disposition', `attachment; filename="${file}"`)
        .header('Cache-Control', 'no-store')
        .send(Readable.fromWeb(res.body as ReadableStream));
    });
  }
}
