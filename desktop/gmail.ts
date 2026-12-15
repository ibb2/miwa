import { oauth } from '@exact/oauth';
import type { Database, Store } from './app.contract.d.ts';
import {
  collectLeafParts,
  contentId,
  decodeBase64UrlBytes,
  header,
  isBodyPart,
  parseAddresses,
  stripHtml,
  sanitizeEmailHtml,
  type GmailPart,
} from './mail/gmail-content';
import { collectChangedThreadIds, type GmailHistoryPage } from './mail/history';
import { mailCategoryForLabels } from './mail/inbox-tabs';
import { mapWithConcurrency } from './mail/async';
import type { MailThreadSummary } from './mail/types';

const api = 'https://gmail.googleapis.com';
const google = 'https://accounts.google.com';
const token = 'https://oauth2.googleapis.com';
const clientId = '611007919856-aj6ui4cnma1qojqi0iggbo1g8emg8p66.apps.googleusercontent.com';
const keys = Array.from({ length: 16 }, (_, i) => 'gmail.session' + i);
const providers = keys.map((key) =>
  oauth({
    key,
    clientId,
    issuer: google,
    issuerAliases: ['accounts.google.com'],
    endpoints: {
      authorization: google + '/o/oauth2/v2/auth',
      token: token + '/token',
      revocation: token + '/revoke',
    },
    scopes: ['openid', 'email', 'profile', 'https://www.googleapis.com/auth/gmail.modify'],
    authorizationParams: { access_type: 'offline', prompt: 'select_account consent' },
    apis: [api],
  }),
);

export type Account = {
  email: string;
  slot: number;
  cursor: string;
  queue: string[];
  initial: boolean;
  paused?: boolean;
  since: number;
};
export async function accounts(db: Database): Promise<Account[]> {
  return (await db.query('SELECT state FROM accounts ORDER BY rowid')).rows.map(([s]) =>
    JSON.parse(String(s)),
  );
}
export async function saveAccount(db: Database, a: Account) {
  await db.execute(
    'INSERT INTO accounts(email,state) VALUES(?,?) ON CONFLICT(email) DO UPDATE SET state=excluded.state',
    [a.email, JSON.stringify(a)],
  );
}
export async function connect(db: Database, store: Store, list: Account[], now: number) {
  const slot = keys.findIndex((_, i) => !list.some((a) => a.slot === i));
  if (slot < 0) throw Error('All 16 account slots are in use.');
  const provider = providers[slot];
  await provider.session(store);
  const result = await provider.signIn(store);
  if (!result.ok) throw Error(result.error);
  try {
    const email = String(provider.claims(store)?.email ?? '').toLowerCase();
    if (!email) throw Error('Google did not return an email address.');
    const old = list.find((a) => a.email === email);
    await saveAccount(
      db,
      old
        ? { ...old, slot }
        : { email, slot, cursor: '', queue: [], initial: true, paused: true, since: now },
    );
    if (old) store.forget(keys[old.slot]);
  } catch (error) {
    store.forget(keys[slot]);
    throw error;
  }
}
export async function disconnect(db: Database, store: Store, a: Account) {
  await providers[a.slot].signOut(store);
  await db.transaction([
    {
      sql: 'DELETE FROM files WHERE thread IN (SELECT id FROM threads WHERE email=?)',
      params: [a.email],
    },
    { sql: 'DELETE FROM threads WHERE email=?', params: [a.email] },
    { sql: 'DELETE FROM accounts WHERE email=?', params: [a.email] },
  ]);
}
class GmailError extends Error {
  constructor(
    readonly status: number,
    email: string,
  ) {
    super(
      email +
        ': ' +
        (status === 401
          ? 'Add this account again to reconnect.'
          : 'Gmail request failed (' + status + ').'),
    );
  }
}
export function client(a: Account, store: Store) {
  return async function request<T>(path: string, body?: object): Promise<T> {
    const response = await providers[a.slot].fetch(
      store,
      api + '/gmail/v1/users/me' + path,
      body
        ? {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(body),
          }
        : {},
    );
    if (!response.ok) throw new GmailError(response.status, a.email);
    return (await response.json()) as T;
  };
}
type Request = ReturnType<typeof client>;
type Message = {
  id: string;
  internalDate: string;
  labelIds?: string[];
  payload?: GmailPart;
  snippet?: string;
};
type FilePart = { id: string; name: string; message: string; attachment?: string; data?: string };
export type CachedThread = MailThreadSummary & { id: string; from: string[]; senders?: string[] };
async function partData(request: Request, file: FilePart) {
  if (file.data || !file.attachment) return file.data ?? '';
  return (
    await request<{ data: string }>('/messages/' + file.message + '/attachments/' + file.attachment)
  ).data;
}
export async function fileBytes(db: Database, thread: string, request: Request, file: FilePart) {
  const cached = (
    await db.query('SELECT data FROM files WHERE thread=? AND id=?', [thread, file.id])
  ).rows[0];
  if (cached && cached[0] instanceof Uint8Array) return cached[0];
  return decodeBase64UrlBytes(await partData(request, file));
}
export async function removeThread(db: Database, id: string) {
  await db.transaction([
    { sql: 'DELETE FROM files WHERE thread=?', params: [id] },
    { sql: 'DELETE FROM threads WHERE id=?', params: [id] },
  ]);
}
async function letter(db: Database, thread: string, request: Request, m: Message, own: string) {
  const inline = new Map<string, string>();
  const headers = m.payload?.headers ?? [];
  const addresses = parseAddresses(m.id, headers);
  const recipients = (...kinds: string[]) =>
    addresses.flatMap((a) =>
      a.address && kinds.includes(a.kind) && a.address.toLowerCase() !== own ? [a.address] : [],
    );
  const reply = recipients('replyTo').length ? recipients('replyTo') : recipients('from');
  const files: FilePart[] = [];
  const plain: string[] = [],
    html: string[] = [];
  for (const { part, path } of collectLeafParts(m.payload)) {
    const file = {
      message: m.id,
      id: m.id + ':' + path,
      name: part.filename || 'Attachment',
      attachment: part.body?.attachmentId,
      data: part.body?.data,
    };
    if (isBodyPart(part)) {
      const text = new TextDecoder().decode(decodeBase64UrlBytes(await partData(request, file)));
      (part.mimeType === 'text/plain' ? plain : html).push(text);
    } else if (part.filename || file.attachment || contentId(part)) {
      const cid = contentId(part);
      // Keep ordinary attachments offline. Fetch large parts on demand to bound each SQLite transfer.
      if ((part.body?.size ?? 0) <= 2 * 1024 * 1024) {
        const data = await partData(request, file);
        if (cid && /^image\/[a-z0-9.+-]+$/i.test(part.mimeType ?? '')) {
          inline.set(
            cid,
            'data:' + part.mimeType + ';base64,' + data.replace(/-/g, '+').replace(/_/g, '/'),
          );
        }
        if (data) {
          await db.execute('INSERT OR REPLACE INTO files(thread,id,data) VALUES(?,?,?)', [
            thread,
            file.id,
            decodeBase64UrlBytes(data),
          ]);
          file.data = undefined;
        }
      }
      if (!cid || part.filename) files.push(file);
    }
  }
  const from = addresses.find((a) => a.kind === 'from');
  return {
    id: m.id,
    from: from?.address?.toLowerCase() ?? '',
    sender: header(headers, 'From'),
    addresses,
    recipients: header(headers, 'To'),
    html: html.length
      ? sanitizeEmailHtml(html.join('\n')).replace(
          /cid:([^\s"'<>]+)/gi,
          (source, id) => inline.get(id) ?? source,
        )
      : '',
    body: plain.join('\n').trim() || stripHtml(html.join('\n')) || stripHtml(m.snippet ?? ''),
    sent: Number(m.internalDate),
    files,
    reply,
    all: [...new Set([...reply, ...recipients('to', 'cc')])],
  };
}
export type Letter = Awaited<ReturnType<typeof letter>>;
export async function download(db: Database, a: Account, request: Request, threadId: string) {
  const id = a.email + ':' + threadId;
  let messages: Message[];
  try {
    const thread = await request<{ messages: Message[] }>('/threads/' + threadId + '?format=full');
    messages = thread.messages.filter(
      (m) => !m.labelIds?.some((l) => l === 'SPAM' || l === 'TRASH'),
    );
  } catch (error) {
    if (!(error instanceof GmailError && error.status === 404)) throw error;
    messages = [];
  }
  const inbox = messages.filter((m) => m.labelIds?.includes('INBOX'));
  const latest = inbox[inbox.length - 1];
  if (!latest) {
    await removeThread(db, id);
    return;
  }
  const letters = await mapWithConcurrency(messages, 2, (m) => letter(db, id, request, m, a.email));
  const subject = header(messages[0].payload?.headers, 'Subject') || '(No subject)';
  const files = letters.flatMap((l) => l.files);
  const summary: CachedThread = {
    id,
    accountId: a.email,
    threadId,
    subject,
    sender: header(latest.payload?.headers, 'From'),
    snippet: stripHtml(latest.snippet ?? ''),
    preview: '',
    receivedAt: Number(latest.internalDate),
    unread: inbox.some((m) => m.labelIds?.includes('UNREAD')),
    done: false,
    pinned: false,
    messageCount: letters.length,
    hasAttachments: files.length > 0,
    category: mailCategoryForLabels(latest.labelIds ?? []),
    senders: letters.map((l) => l.from),
    from: [...new Set(letters.map((l) => l.from).filter(Boolean))],
  };
  const fields = {
    subject,
    sender: letters.map((l) => l.sender).join(' '),
    body: letters.map((l) => l.body).join(' '),
    attachment: files.map((f) => f.name).join(' '),
  };
  const previous = (await db.query('SELECT received FROM threads WHERE id=?', [id])).rows[0];
  await db.execute(
    `INSERT INTO threads(id,email,received,summary,fields,letters) VALUES(?,?,?,?,?,?)
    ON CONFLICT(id) DO UPDATE SET done=CASE WHEN excluded.received>received THEN 0 ELSE done END,received=excluded.received,summary=excluded.summary,fields=excluded.fields,letters=excluded.letters`,
    [
      id,
      a.email,
      BigInt(summary.receivedAt),
      JSON.stringify(summary),
      JSON.stringify(fields),
      JSON.stringify(letters),
    ],
  );
  if (
    summary.unread &&
    summary.receivedAt >= a.since &&
    (!previous || Number(previous[0]) < summary.receivedAt)
  )
    return summary;
}

// Capture the history cursor before listing so mail arriving during a download is replayed.
async function baseline(request: Request, a: Account) {
  const profile = await request<{ historyId: string }>('/profile');
  const ids = new Set<string>();
  let page = '';
  do {
    const result = await request<{ threads?: { id: string }[]; nextPageToken?: string }>(
      '/threads?labelIds=INBOX&maxResults=500' + page,
    );
    for (const t of result.threads ?? []) ids.add(t.id);
    page = result.nextPageToken ? '&pageToken=' + encodeURIComponent(result.nextPageToken) : '';
  } while (page && ids.size < 1000);
  a.queue = [...ids];
  a.cursor = profile.historyId;
  a.initial = true;
}
async function changes(db: Database, request: Request, a: Account) {
  if (!a.cursor) return baseline(request, a);
  const ids = new Set<string>();
  let page = '';
  try {
    do {
      const result = await request<GmailHistoryPage>('/history?startHistoryId=' + a.cursor + page);
      for (const id of collectChangedThreadIds(result.history ?? [])) ids.add(id);
      page = result.nextPageToken ? '&pageToken=' + encodeURIComponent(result.nextPageToken) : '';
      if (!page) a.cursor = result.historyId;
    } while (page);
    a.queue = [...ids];
  } catch (error) {
    if (!(error instanceof GmailError && error.status === 404)) throw error;
    await baseline(request, a);
    const existing = (await db.query('SELECT id FROM threads WHERE email=?', [a.email])).rows;
    a.queue = [
      ...new Set([...a.queue, ...existing.map(([id]) => String(id).slice(a.email.length + 1))]),
    ];
  }
}
export async function sync(db: Database, store: Store, a: Account) {
  const request = client(a, store);
  if (!a.queue.length) {
    await changes(db, request, a);
    await saveAccount(db, a);
  }
  const blocked = new Set(
    (await db.query("SELECT email FROM decisions WHERE status='blocked'")).rows.map(([email]) =>
      String(email),
    ),
  );
  const notices: string[] = [];
  // Keep a failed batch queued until all of its writes succeed.
  const batch = a.queue.slice(0, 12);
  const results = await mapWithConcurrency(batch, 4, async (id) => {
    try {
      return await download(db, a, request, id);
    } catch (e) {
      return e instanceof Error ? e : Error(String(e));
    }
  });
  for (const item of results) {
    if (item instanceof Error) throw item;
    if (item && !a.initial && !item.from.some((email) => blocked.has(email)))
      notices.push(item.sender + ' · ' + item.subject);
  }
  a.queue.splice(0, batch.length);
  if (!a.queue.length) a.initial = false;
  await saveAccount(db, a);
  return notices;
}
