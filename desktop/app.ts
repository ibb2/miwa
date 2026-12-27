import type { Answer, Database, Result, Sources, Storage } from './app.contract.d.ts';
import {
  accounts,
  accountPictures,
  client,
  connect,
  contactPortraits,
  disconnect,
  download,
  fileBytes,
  loadInlineImages,
  pendingEmails,
  removeThread,
  saveAccount,
  searchIndex,
  searchGmail,
  gmailMatches,
  batchSessions,
  sync,
  trashSender,
  type CachedThread,
  type Letter,
} from './gmail';
import { decideSender, senderDecisions, senderKey } from './mail/gatekeeper';
import { compileSearch, indexThread } from './mail/search';
import { messageFor } from './mail/async';

export const appId = 'com.ib.miwa';
const path = 'app:/data/miwa.db';
export const grants = [
  'net.fetch https://gmail.googleapis.com',
  'net.fetch https://people.googleapis.com',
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

// Exact serializes SQLite statements. Share the handle so reading a cached
// conversation never waits behind a batch of network requests.
let database: Promise<Database> | undefined;
async function openDatabase(storage: Storage) {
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
      { sql: 'CREATE INDEX IF NOT EXISTS thread_order ON threads(received DESC,id)' },
      {
        sql: 'CREATE TABLE IF NOT EXISTS decisions(email TEXT PRIMARY KEY,status TEXT NOT NULL)',
      },
      {
        sql: 'CREATE TABLE IF NOT EXISTS account_decisions(account TEXT NOT NULL,email TEXT NOT NULL,status TEXT NOT NULL,PRIMARY KEY(account,email))',
      },
    ]);
    return db;
  } catch (error) {
    await db.close();
    throw error;
  }
}
async function use<T>(storage: Storage, work: (db: Database) => Promise<T>) {
  database ??= openDatabase(storage).catch((error) => {
    database = undefined;
    throw error;
  });
  return work(await database);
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
// Use the sender's domain, never artwork or tracking URLs from the message.
const brandIcons = [
  {
    domains: ['x.com', 'twitter.com'],
    icon: 'https://abs.twimg.com/responsive-web/client-web/icon-ios.77d25eba.png',
  },
  { domains: ['ollama.com'], icon: 'https://ollama.com/public/apple-touch-icon.png' },
  {
    domains: ['mazda.com.au'],
    icon: 'https://www.mazda.com.au/assets/static/apple-touch-icon.png',
  },
];
const sharedDomains = new Set([
  'gmail.com',
  'googlemail.com',
  'icloud.com',
  'me.com',
  'mac.com',
  'live.com',
  'outlook.com',
  'hotmail.com',
  'yahoo.com',
  'protonmail.com',
  'proton.me',
  'pm.me',
  'aol.com',
  'fastmail.com',
]);
const iconDomains = new Map([
  ['marketing.7eleven.com.au', '7eleven.com.au'],
  ['e.atlassian.com', 'atlassian.com'],
  ['accounts.google.com', 'google.com'],
  ['notify.cloudflare.com', 'cloudflare.com'],
  ['e-mail.hoyoverse.com', 'hoyoverse.com'],
]);

function senderLogo(address: string) {
  const domain = address.split('@')[1];
  if (!domain || !/^[a-z0-9-]+(?:\.[a-z0-9-]+)+$/.test(domain) || sharedDomains.has(domain))
    return '';
  const brand = brandIcons.find((b) =>
    b.domains.some((d) => domain === d || domain.endsWith('.' + d)),
  );
  return (
    brand?.icon ??
    'https://www.google.com/s2/favicons?sz=128&domain=' + (iconDomains.get(domain) ?? domain)
  );
}
type Review = {
  id: string;
  thread: string;
  subject: string;
  sent: number;
  date: string;
};
type Sender = {
  account: string;
  globalBlock: boolean;
  email: string;
  name: string;
  initials: string;
  blocked: boolean;
  reviews: Review[];
};

const sources: Sources = {
  accountPictures: ([slots], store) => ({ data: JSON.stringify(accountPictures(store, slots)) }),
  gmailSearch: ([query, account, segment, slots], store, storage) => {
    const sessions = batchSessions(store, query.trim() ? slots : []);
    return use(storage, (db) => searchGmail(db, sessions, account, query, segment));
  },
  mailbox: (
    [account, page, query, showDone, revision, senderIcons, locale, zone, now],
    _,
    storage,
  ) =>
    use(storage, async (db) => {
      const list = await accounts(db);
      const selected = list.filter((a) => !account || a.email === account);
      const result: Result<'mailbox'> = {
        hasMail: false,
        needsDownload: selected.length > 0 && selected.every((a) => a.paused),
        hiddenDone: false,
        accounts: list.map(({ email, slot, contactPhotos }) => ({
          email,
          slot,
          contactPhotos: !!contactPhotos,
        })),
        threadRows: '[]',
        senderRows: '[]',
        total: 0,
        inbox: 0,
        pins: 0,
        pendingCount: 0,
        blockedCount: 0,
      };
      if (!list.length) return result;
      const decisions = await senderDecisions(db);
      const people = new Map<string, Sender>();
      const reviewing = page === 'Gatekeeper' || page === 'Blocked';
      const search = compileSearch(query);
      const excludePinned = /(^|\s)-is:pinned(\s|$)/i.test(query);
      const remote =
        page === 'Inbox'
          ? gmailMatches(account, query, revision)
          : new Map<string, CachedThread | null>();
      const uncached = new Set<string>();
      const rows: CachedThread[] = [];
      const scores = new Map<string, number>();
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
            'SELECT summary,pinned,done FROM threads ORDER BY received DESC,id LIMIT 40 OFFSET ?',
            [BigInt(offset)],
          )
        ).rows;
        const threads = batch.map(([summary, pinned, done]) => {
          const t: CachedThread = JSON.parse(String(summary));
          t.pinned = Boolean(pinned);
          t.done = Boolean(done);
          return t;
        });
        if (search.needsText) {
          const missing = threads.filter(
            (t) => (!account || t.accountId === account) && !searchIndex.has(t.id),
          );
          if (missing.length) {
            const fields = await db.query(
              `SELECT id,fields FROM threads WHERE id IN (${missing.map(() => '?').join(',')})`,
              missing.map((t) => t.id),
            );
            const byId = new Map(fields.rows.map(([id, text]) => [String(id), String(text)]));
            for (const t of missing) {
              const raw = byId.get(t.id);
              if (raw) searchIndex.set(t.id, indexThread(t, JSON.parse(raw)));
            }
          }
        }
        for (const t of threads) {
          if (account && account !== t.accountId) continue;
          const gmailMatch = remote.delete(t.id) && !(excludePinned && t.pinned);
          if (t.outsideInbox && (reviewing || (!query && !t.pinned))) continue;
          const match =
            search.matches(t, searchIndex.get(t.id)) ??
            (gmailMatch ? { score: 0, preview: '' } : undefined);
          for (const email of t.outsideInbox ? [] : t.from) {
            const status = decisions.status(t.accountId, email);
            if (own.has(email) || status === 'approved') continue;
            const name = t.sender.toLowerCase().includes(email) ? nameOf(t.sender) : email;
            const key = senderKey(t.accountId, email);
            if (people.has(key) || (!status && t.receivedAt < (since.get(t.accountId) ?? 0)))
              continue;
            people.set(key, {
              account: t.accountId,
              globalBlock: decisions.globalBlock(email),
              email,
              name,
              initials: initials(name),
              reviews: [],
              blocked: status === 'blocked',
            });
          }
          if (!reviewing) {
            if (t.from.some((f) => decisions.status(t.accountId, f) === 'blocked')) continue;
            if (!showDone && t.done) {
              result.hiddenDone = true;
              continue;
            }
            result.hasMail = true;
          }
          if (match) {
            if (match.preview) t.preview = match.preview;
            rows.push(t);
            if (query) scores.set(t.id, match.score);
          }
        }
        if (batch.length < 40) break;
        offset += batch.length;
      }
      const senders = [...people.values()];
      result.pendingCount = senders.filter((s) => !s.blocked).length;
      result.blockedCount = senders.length - result.pendingCount;
      if (reviewing) {
        const cards = senders.filter((s) => s.blocked === (page === 'Blocked'));
        const candidates = rows.filter((t) =>
          t.from.some(
            (email) => people.get(senderKey(t.accountId, email))?.blocked === (page === 'Blocked'),
          ),
        );
        // Only project the preview fields. HTML and attachments stay in SQLite.
        for (let i = 0; i < candidates.length; i += 40) {
          const batch = candidates.slice(i, i + 40);
          const lookup = new Map(batch.map((t) => [t.id, t]));
          const previews = await db.query(
            `SELECT t.id, m.value->>'$.id', m.value->>'$.from', m.value->>'$.sent',
              m.value->>'$.sender'
             FROM threads t, json_each(t.letters) m WHERE t.id IN (${batch.map(() => '?').join(',')})`,
            batch.map((t) => t.id),
          );
          for (const [key, id, from, time, rawSender] of previews.rows) {
            const thread = lookup.get(String(key));
            if (!thread) continue;
            const card = people.get(senderKey(thread.accountId, String(from)));
            if (!card || card.blocked !== (page === 'Blocked')) continue;
            const sent = Number(time);
            if (card.name === card.email && rawSender) {
              card.name = nameOf(String(rawSender));
              card.initials = initials(card.name);
            }
            card.reviews.push({
              thread: thread.id,
              id: String(id),
              subject: thread.subject,
              sent,
              date: stamp(sent),
            });
          }
        }
        for (const card of cards) card.reviews.sort((a, b) => b.sent - a.sent);
        result.senderRows = JSON.stringify(
          cards
            .filter((s) => s.reviews.length)
            .sort((a, b) => b.reviews[0].sent - a.reviews[0].sent)
            .map((card) => ({ ...card, logo: senderLogo(card.email) })),
        );
      } else {
        for (const [id, t] of remote) {
          if (
            !t ||
            !selected.some((a) => a.email === t.accountId) ||
            t.from.some((f) => decisions.status(t.accountId, f) === 'blocked')
          )
            continue;
          uncached.add(id);
          result.hasMail = true;
          rows.push(t);
          scores.set(id, search.matches(t, indexThread(t))?.score ?? 0);
        }
        if (query)
          rows.sort((a, b) => scores.get(b.id)! - scores.get(a.id)! || b.receivedAt - a.receivedAt);
        const pins = rows.filter((t) => t.pinned);
        result.inbox = rows.reduce((count, thread) => count + (thread.unread ? 1 : 0), 0);
        result.pins = pins.length;
        const displayed = page === 'Pinned' ? pins : rows;
        result.total = displayed.length;
        result.threadRows = JSON.stringify(
          displayed.map((t) => ({
            id: uncached.has(t.id) ? 'remote:' + t.id : t.id,
            count: t.messageCount,
            sender: nameOf(t.sender),
            ...(senderIcons
              ? {
                  logo: senderLogo(
                    (t.sender.match(/<([^<>]+)>\s*$/)?.[1] ?? t.sender).trim().toLowerCase(),
                  ),
                  initials: initials(nameOf(t.sender)),
                }
              : {}),
            subject: t.subject,
            snippet: t.preview || t.snippet,
            date: stamp(t.receivedAt),
            unread: t.unread,
            pinned: t.pinned,
            done: t.done,
            attachment: t.hasAttachments,
          })),
        );
      }
      return result;
    }),
  portraits: async ([id, senders, slots], store, storage) => {
    const empty = { thread: id, data: '' };
    if (!id || !senders || !slots.length) return empty;
    const sessions = batchSessions(store, slots);
    return use(storage, async (db) => {
      const account = (await accounts(db)).find(
        (a) => a.contactPhotos && slots.includes(a.slot) && id.startsWith(a.email + ':'),
      );
      if (!account) return empty;
      const photos = await contactPortraits(account.slot, sessions, senders.split('\n')).catch(
        () => ({}),
      );
      return { thread: id, data: JSON.stringify(photos) };
    });
  },
  inlineImages: async ([id, messageId, slots], store, storage) => {
    if (!id) return { thread: '', data: '' };
    const sessions = batchSessions(store, slots);
    return use(storage, async (db) => {
      const account = (await accounts(db)).find((a) => id.startsWith(a.email + ':'));
      if (!account) return { thread: '', data: '' };
      const messages = (await letters(db, id)).filter((m) => !messageId || m.id === messageId);
      const images = await loadInlineImages(client(account, sessions), messages);
      return { thread: id, data: JSON.stringify(images) };
    });
  },
  conversation: async ([id, messageId, locale, zone], _, storage) => {
    const empty = {
      thread: id,
      needsInline: false,
      subject: '',
      messages: [],
      unread: false,
      pinned: false,
      done: false,
    };
    if (!id) return empty;
    return use(storage, async (db) => {
      const row = (
        await db.query('SELECT summary,pinned,done,letters FROM threads WHERE id=?', [id])
      ).rows[0];
      if (!row) return empty;
      const summary: CachedThread = JSON.parse(String(row[0]));
      const messages = (JSON.parse(String(row[3])) as Letter[]).filter(
        (m) => !messageId || m.id === messageId,
      );
      return {
        thread: id,
        needsInline: messages.some((m) => /cid:/i.test(m.html)),
        subject: summary.subject,
        unread: summary.unread,
        pinned: Boolean(row[1]),
        done: Boolean(row[2]),
        messages: messages.map((m) => {
          const when = date(m.sent, locale, zone, true);
          const address = (m.from || m.reply[0] || '').trim().toLowerCase();
          return {
            id: m.id,
            sender: m.sender,
            name: nameOf(m.sender),
            address,
            logo: senderLogo(address),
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
            account: summary.accountId,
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
    });
  },
  update: ([op, id, value, now, muted, slots, autoAttachments], store, storage) => {
    const sessions = [
      'sync',
      'continue',
      'file',
      'fetch',
      'pin',
      'done',
      'Trash',
      'Trash thread',
      'Trash sender',
      'archive',
      'read',
      'unread',
    ].includes(op)
      ? batchSessions(store, slots)
      : store;
    return use(storage, async (db) => {
      const reply = {
        total: 0,
        completed: 0,
        syncUpdate: ['sync', 'continue', 'download', 'Clear cache', 'Disconnect'].includes(op),
        unread: 0,
        error: '',
        status: '',
        more: false,
        notice: '',
        path: '',
      };
      const list = await accounts(db);
      if (
        ['fetch', 'pin', 'done', 'read', 'unread', 'archive'].includes(op) &&
        !(await db.query('SELECT id FROM threads WHERE id=?', [id])).rows.length
      ) {
        const a = list.find((a) => id.startsWith(a.email + ':'));
        if (!a) throw Error('This account is disconnected.');
        await download(db, a, client(a, sessions), id.slice(a.email.length + 1), false, true);
        if (!(await db.query('SELECT id FROM threads WHERE id=?', [id])).rows.length)
          throw Error('This conversation is no longer available.');
      }
      switch (op) {
        case 'fetch':
          break;
        case 'photos':
        case 'connect':
          await connect(db, store, list, now, op === 'photos' ? id : '');
          break;
        case 'Disconnect': {
          const a = list.find((a) => a.email === id);
          if (a) await disconnect(db, store, a);
          reply.more = list.some((other) => other !== a && !other.paused && other.queue.length > 0);
          break;
        }
        case 'Clear cache':
          searchIndex.clear();
          await db.transaction([
            { sql: 'DELETE FROM files' },
            { sql: 'DELETE FROM threads' },
            { sql: 'DELETE FROM decisions' },
            { sql: 'DELETE FROM account_decisions' },
          ]);
          for (const a of list)
            await saveAccount(db, {
              ...a,
              queue: [],
              retry: [],
              emailCounts: {},
              total: 0,
              initial: true,
              cursor: '',
              paused: true,
              since: now,
            });
          reply.status = 'Cache cleared. Download your inbox again in Offline settings.';
          break;
        case 'download': {
          for (const a of list.filter((a) => !id || a.email === id)) {
            // A connected mailbox keeps its history cursor even after the queue drains.
            // New and cleared mailboxes already have an empty cursor for the initial listing.
            if (a.paused) await saveAccount(db, { ...a, paused: false });
            reply.more = true;
          }
          break;
        }
        case 'sync':
        case 'continue': {
          const notices: string[] = [],
            errors: string[] = [];
          let waiting = 0;
          for (const a of list) {
            if (a.paused) continue;
            // A continuation drains existing work. Only the minute poll asks for new history.
            if (op === 'sync' || a.queue.length) {
              try {
                const result = await sync(db, sessions, a, op === 'sync', autoAttachments);
                if (!muted.includes(a.email)) notices.push(...result.notices);
                if (result.error) errors.push(result.error);
                if (a.queue.length) reply.more = true;
              } catch (error) {
                errors.push(messageFor(error));
              }
            }
            const deferred = pendingEmails(a, a.retry ?? []);
            const remaining = pendingEmails(a, a.queue) + deferred;
            const total = Math.max(remaining, a.total ?? 0);
            reply.total += total;
            reply.completed += total - remaining;
            waiting += deferred;
          }
          reply.error = errors.join(' · ');
          reply.notice =
            notices.length > 1 ? notices.length + ' new conversations' : (notices[0] ?? '');
          if (reply.total)
            reply.status =
              reply.completed +
              ' of ' +
              reply.total +
              (reply.total === 1 ? ' email downloaded.' : ' emails downloaded.');
          if (waiting) reply.status += ' Retrying ' + waiting + ' on the next sync.';
          break;
        }
        case 'Trash sender':
        case 'decide': {
          const [account, email, extra] = id.split('\n');
          const recipient = list.find((a) => a.email === account);
          if (!recipient || !email || extra !== undefined)
            throw Error('Invalid sender or account.');
          if (list.some((a) => a.email === email))
            throw Error('Choose a sender other than your own account.');
          if (op === 'Trash sender') await trashSender(db, recipient, sessions, email, now);
          else await decideSender(db, account, email, value);
          break;
        }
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
          const request = client(a, sessions);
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
            await download(db, a, request, t.threadId, autoAttachments);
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
        "SELECT email, COUNT(*) FROM threads WHERE json_extract(summary,'$.unread')=1 AND NOT COALESCE(json_extract(summary,'$.outsideInbox'),0) AND done=0 GROUP BY email",
      );
      for (const [email, count] of counts.rows)
        if (!muted.includes(String(email))) reply.unread += Number(count);
      return reply;
    }).catch((error) => ({
      syncUpdate: op === 'sync' || op === 'continue',
      total: 0,
      completed: 0,
      unread: 0,
      error: messageFor(error),
      status: '',
      more: false,
      notice: '',
      path: '',
    }));
  },
};
export const answer: Answer = (source, args, store, storage, native) =>
  sources[source](args, store, storage, native);
