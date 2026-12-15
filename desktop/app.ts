import type { Answer, Database, Result, Sources, Storage } from './app.contract.d.ts';
import {
  accounts,
  client,
  connect,
  disconnect,
  download,
  fileBytes,
  removeThread,
  saveAccount,
  sync,
  type CachedThread,
  type Letter,
} from './gmail';
import { createMailSearch } from './mail/search';
import { messageFor } from './mail/async';

export const appId = 'com.ib.miwa';
const path = 'app:/data/miwa.db';
export const grants = [
  'net.fetch https://gmail.googleapis.com',
  'net.fetch https://accounts.google.com',
  'net.fetch https://oauth2.googleapis.com',
  'auth.session https://accounts.google.com',
  'auth.callback com.googleusercontent.apps.611007919856-aj6ui4cnma1qojqi0iggbo1g8emg8p66:/oauthredirect',
  'secret.keep gmail.session0',
  'secret.keep gmail.session1',
  'secret.keep gmail.session2',
  'secret.keep gmail.session3',
  'secret.keep gmail.session4',
  'secret.keep gmail.session5',
  'secret.keep gmail.session6',
  'secret.keep gmail.session7',
  'secret.keep gmail.session8',
  'secret.keep gmail.session9',
  'secret.keep gmail.session10',
  'secret.keep gmail.session11',
  'secret.keep gmail.session12',
  'secret.keep gmail.session13',
  'secret.keep gmail.session14',
  'secret.keep gmail.session15',
  'sqlite.open ' + path,
  'fs.read app:/tmp/mail',
  'fs.write app:/tmp/mail',
  'device.notifications noticePurpose',
].join('\n');

// Exact opens one handle per operation. Serialize the callers so the same file is never opened twice.
let tail: Promise<unknown> = Promise.resolve();
function use<T>(storage: Storage, work: (db: Database) => Promise<T>) {
  const result = tail.then(async () => {
    const db = await storage.sqlite.open(path);
    try {
      await db.transaction([
        {
          sql: 'CREATE TABLE IF NOT EXISTS files(thread TEXT,id TEXT,data BLOB,PRIMARY KEY(thread,id))',
        },
        { sql: 'CREATE TABLE IF NOT EXISTS accounts(email TEXT PRIMARY KEY,state TEXT NOT NULL)' },
        {
          sql: 'CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY,email TEXT,received INTEGER,summary TEXT,fields TEXT,letters TEXT,pinned INTEGER DEFAULT 0,done INTEGER DEFAULT 0)',
        },
        {
          sql: 'CREATE TABLE IF NOT EXISTS decisions(email TEXT PRIMARY KEY,status TEXT NOT NULL)',
        },
      ]);
      return await work(db);
    } finally {
      await db.close();
    }
  });
  tail = result.catch(() => {});
  return result;
}
function date(ms: number, locale: string, timeZone: string, full = false) {
  return new Intl.DateTimeFormat(locale, {
    timeZone,
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    ...(full ? ({ hour: 'numeric', minute: '2-digit' } as const) : {}),
  }).format(new Date(ms));
}
async function letters(db: Database, id: string): Promise<Letter[]> {
  const row = (await db.query('SELECT letters FROM threads WHERE id=?', [id])).rows[0];
  return row ? JSON.parse(String(row[0])) : [];
}
function nameOf(sender: string) {
  return sender.split('<')[0].trim().replace(/^"|"$/g, '') || sender;
}
function initials(name: string) {
  return name
    .split(/\s+/)
    .slice(0, 2)
    .map((word) => word[0])
    .join('')
    .toUpperCase();
}
const sources: Sources = {
  mailbox: ([account, page, query, sender, limit, showDone, locale, zone, now], _, storage) =>
    use(storage, async (db) => {
      const list = await accounts(db);
      const result: Result<'mailbox'> = {
        accounts: list.map(({ email }) => ({ email })),
        threads: [],
        senders: [],
        total: 0,
        inbox: 0,
        pins: 0,
        pendingCount: 0,
        blockedCount: 0,
      };
      if (!list.length) return result;
      const decisions = new Map(
        (await db.query('SELECT email,status FROM decisions')).rows.map(([email, status]) => [
          String(email),
          String(status),
        ]),
      );
      const people = new Map<string, (typeof result.senders)[number]>();
      const reviewing = page === 'Gatekeeper' || page === 'Blocked';
      const rows: CachedThread[] = [];
      const own = new Set(list.map((a) => a.email));
      const since = new Map(list.map((a) => [a.email, a.since]));
      const day = new Intl.DateTimeFormat(locale, {
        timeZone: zone,
        year: 'numeric',
        month: 'short',
        day: 'numeric',
      });
      const short = new Intl.DateTimeFormat(locale, {
        timeZone: zone,
        month: 'short',
        day: 'numeric',
      });
      const time = new Intl.DateTimeFormat(locale, {
        timeZone: zone,
        hour: 'numeric',
        minute: '2-digit',
      });
      const today = day.format(new Date(now));
      const stamp = (ms: number) =>
        day.format(new Date(ms)) === today
          ? time.format(new Date(ms))
          : new Date(ms).getUTCFullYear() === new Date(now).getUTCFullYear()
            ? short.format(new Date(ms))
            : day.format(new Date(ms));
      let offset = 0;
      for (;;) {
        const batch = (
          await db.query(
            `SELECT summary,pinned,done,${query && !reviewing ? 'fields' : 'NULL'} FROM threads ORDER BY received DESC,id LIMIT 40 OFFSET ?`,
            [BigInt(offset)],
          )
        ).rows;
        for (const [summary, pinned, done, fields] of batch) {
          const t: CachedThread = JSON.parse(String(summary));
          t.pinned = Boolean(pinned);
          t.done = Boolean(done);
          if (fields) t.searchFields = JSON.parse(String(fields));
          for (const email of t.from) {
            const status = decisions.get(email);
            if (own.has(email) || status === 'approved') continue;
            const name = t.sender.toLowerCase().includes(email) ? nameOf(t.sender) : email;
            const person = people.get(email) ?? {
              email,
              name,
              initials: initials(name),
              reviews: [] as Result<'mailbox'>['senders'][number]['reviews'],
              count: 0,
              blocked: status === 'blocked',
            };
            if (!people.has(email) && !status && t.receivedAt < (since.get(t.accountId) ?? 0))
              continue;
            people.set(email, person);
            person.count += t.senders?.filter((a) => a === email).length ?? 1;
            if (reviewing && sender === email) {
              for (const m of await letters(db, t.id)) {
                if ((m.from ?? m.reply[0]) !== email) continue;
                person.reviews.push({
                  thread: t.id,
                  id: m.id,
                  account: t.accountId,
                  subject: t.subject,
                  snippet: m.body.slice(0, 160),
                  date: stamp(m.sent),
                });
              }
            }
          }
          if (reviewing) {
            if (
              !query ||
              [t.sender, t.subject, t.snippet, ...t.from]
                .join(' ')
                .toLowerCase()
                .includes(query.trim().toLowerCase())
            )
              rows.push(t);
          } else if (
            (!account || account === t.accountId) &&
            (showDone || !t.done) &&
            !t.from.some((f) => decisions.get(f) === 'blocked')
          )
            rows.push(t);
        }
        if (batch.length < 40) break;
        offset += batch.length;
      }
      const senders = [...people.values()];
      result.pendingCount = senders.filter((s) => !s.blocked).length;
      result.blockedCount = senders.length - result.pendingCount;
      if (reviewing) {
        const visible = new Set(rows.flatMap((t) => t.from));
        result.senders = senders.filter(
          (s) => visible.has(s.email) && s.blocked === (page === 'Blocked'),
        );
      } else {
        const matches = query ? (createMailSearch(rows)(query, rows) as CachedThread[]) : rows;
        const pins = matches.filter((t) => t.pinned);
        result.inbox = matches.length;
        result.pins = pins.length;
        const displayed = page === 'Pinned' ? pins : matches;
        result.total = displayed.length;
        result.threads = displayed.slice(0, limit).map((t) => ({
          id: t.id,
          count: t.messageCount,
          sender: nameOf(t.sender),
          subject: t.subject,
          snippet: t.preview || t.snippet,
          date: stamp(t.receivedAt),
          unread: t.unread,
          pinned: t.pinned,
          done: t.done,
          attachment: t.hasAttachments,
        }));
      }
      return result;
    }),
  conversation: ([id, messageId, locale, zone], _, storage) =>
    use(storage, async (db) => {
      const row = (await db.query('SELECT summary,pinned,done FROM threads WHERE id=?', [id]))
        .rows[0];
      if (!row) return { subject: '', messages: [], unread: false, pinned: false, done: false };
      return {
        subject: JSON.parse(String(row[0])).subject,
        unread: JSON.parse(String(row[0])).unread,
        pinned: Boolean(row[1]),
        done: Boolean(row[2]),
        messages: (await letters(db, id))
          .filter((m) => !messageId || m.id === messageId)
          .map((m) => {
            const when = date(m.sent, locale, zone, true);
            return {
              id: m.id,
              sender: m.sender,
              name: nameOf(m.sender),
              initials: initials(nameOf(m.sender)),
              contacts: JSON.stringify(
                m.addresses ?? [
                  {
                    kind: 'from',
                    name: nameOf(m.sender),
                    address: m.from || m.reply[0],
                    rawValue: m.sender,
                  },
                  { kind: 'to', rawValue: m.recipients, address: m.recipients },
                ],
              ),
              account: JSON.parse(String(row[0])).accountId,
              details: [
                ...(m.addresses ?? [])
                  .filter((a) => ['cc', 'bcc', 'replyTo'].includes(a.kind))
                  .map((a) => (a.kind === 'replyTo' ? 'reply-to' : a.kind) + '    ' + a.rawValue),
                'date    ' + when,
              ].join('\n'),
              recipients: m.recipients,
              date: when,
              body: m.body,
              html: m.html ?? '',
              reply: m.reply,
              all: m.all,
              quote:
                '\n\nOn ' + when + ', ' + m.sender + ' wrote:\n> ' + m.body.replace(/\n/g, '\n> '),
              files: m.files.map(({ id, name }) => ({ id, name })),
            };
          }),
      };
    }),
  update: ([op, id, value, now, muted], store, storage) =>
    use(storage, async (db) => {
      const reply = { unread: 0, error: '', status: '', more: false, notice: '', path: '' };
      const list = await accounts(db);
      switch (op) {
        case 'connect':
          await connect(db, store, list, now);
          break;
        case 'Disconnect': {
          const a = list.find((a) => a.email === id);
          if (a) await disconnect(db, store, a);
          break;
        }
        case 'Clear cache':
          await db.transaction([
            { sql: 'DELETE FROM files' },
            { sql: 'DELETE FROM threads' },
            { sql: 'DELETE FROM decisions' },
          ]);
          for (const a of list)
            await saveAccount(db, {
              ...a,
              queue: [],
              initial: true,
              cursor: '',
              paused: true,
              since: now,
            });
          reply.status = 'Cache cleared. Download your inbox again in Offline settings.';
          break;
        case 'download': {
          for (const a of list.filter((a) => !id || a.email === id)) {
            await saveAccount(db, { ...a, queue: [], initial: true, cursor: '', paused: false });
            reply.more = true;
          }
          break;
        }
        case 'sync': {
          const notices: string[] = [],
            errors: string[] = [];
          for (const a of list) {
            if (a.paused) continue;
            try {
              const arrivals = await sync(db, store, a);
              if (!muted.includes(a.email)) notices.push(...arrivals);
            } catch (error) {
              errors.push(a.email + ' · ' + messageFor(error));
              continue;
            }
            if (a.queue.length) reply.more = true;
          }
          reply.error = errors.join(' · ');
          reply.notice =
            notices.length > 1 ? notices.length + ' new conversations' : (notices[0] ?? '');
          const remaining = list.reduce((n, a) => n + a.queue.length, 0);
          if (remaining) reply.status = remaining + ' conversations left to download';
          break;
        }
        case 'decide':
          await db.execute('INSERT OR REPLACE INTO decisions(email,status) VALUES(?,?)', [
            id,
            value,
          ]);
          break;
        case 'pin':
        case 'done':
          await db.execute(
            op === 'pin'
              ? 'UPDATE threads SET pinned=1-pinned WHERE id=?'
              : 'UPDATE threads SET done=1-done WHERE id=?',
            [id],
          );
          break;
        default: {
          const key = op === 'Trash' ? value : id;
          const row = (await db.query('SELECT summary FROM threads WHERE id=?', [key])).rows[0];
          if (!row) throw Error('This conversation is no longer available.');
          const t: CachedThread = JSON.parse(String(row[0]));
          const a = list.find((a) => a.email === t.accountId);
          if (!a) throw Error('This account is disconnected.');
          const request = client(a, store);
          if (op === 'file') {
            const file = (await letters(db, key))
              .flatMap((m) => m.files)
              .find((f) => f.id === value);
            if (!file) throw Error('This attachment is no longer available.');
            const filename =
              file.name
                .replace(/[^a-zA-Z0-9_. -]/g, '_')
                .replace(/^\.+/, '')
                .slice(0, 160) || 'Attachment';
            reply.path = 'app:/tmp/mail/' + filename;
            const bytes = await fileBytes(db, key, request, file);
            await storage.fs.mkdir('app:/tmp/mail').catch((e) => {
              if (e.code !== 'EEXIST') throw e;
            });
            await storage.fs.atomicWriteFile(reply.path, bytes);
          } else if (op === 'Trash thread') {
            await request('/threads/' + t.threadId + '/trash', {});
            await removeThread(db, key);
          } else if (op === 'Trash') {
            if (!(await letters(db, key)).some((m) => m.id === id))
              throw Error('Message is no longer available.');
            await request('/messages/' + id + '/trash', {});
            await download(db, a, request, t.threadId);
          } else if (op === 'archive' || op === 'read' || op === 'unread') {
            await request(
              '/threads/' + t.threadId + '/modify',
              op === 'unread'
                ? { addLabelIds: ['UNREAD'] }
                : { removeLabelIds: [op === 'archive' ? 'INBOX' : 'UNREAD'] },
            );
            if (op === 'archive') await removeThread(db, key);
            else
              await db.execute('UPDATE threads SET summary=? WHERE id=?', [
                JSON.stringify({ ...t, unread: op === 'unread' }),
                key,
              ]);
          } else throw Error('Unsupported mail action.');
        }
      }
      const counts = await db.query(
        "SELECT email, COUNT(*) FROM threads WHERE json_extract(summary,'$.unread')=1 AND done=0 GROUP BY email",
      );
      for (const [email, count] of counts.rows)
        if (!muted.includes(String(email))) reply.unread += Number(count);
      return reply;
    }).catch((error) => ({
      unread: 0,
      error: messageFor(error),
      status: '',
      more: false,
      notice: '',
      path: '',
    })),
};
export const answer: Answer = (source, args, store, storage, native) =>
  sources[source](args, store, storage, native);
