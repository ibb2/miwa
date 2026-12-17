import { oauth, OAuthError, type OAuthStore } from '@exact/oauth';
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
import { mapWithConcurrency, messageFor } from './mail/async';
import type { indexThread } from './mail/search';
import type { MailThreadSummary } from './mail/types';

const api = 'https://gmail.googleapis.com';
const google = 'https://accounts.google.com';
const token = 'https://oauth2.googleapis.com';
const clientId = '611007919856-aj6ui4cnma1qojqi0iggbo1g8emg8p66.apps.googleusercontent.com';
const keys = Array.from({ length: 16 }, (_, i) => 'gmail.session' + i);
const people = 'https://people.googleapis.com';
const contactsScope = 'https://www.googleapis.com/auth/contacts.readonly';
const googleProvider = (key: string, contacts = false) =>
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
    scopes: [
      'openid',
      'email',
      'profile',
      'https://www.googleapis.com/auth/gmail.modify',
      ...(contacts ? [contactsScope] : []),
    ],
    authorizationParams: { access_type: 'offline', prompt: 'select_account consent' },
    apis: [api, people],
  });
const providers = keys.map((key) => googleProvider(key));

export function accountPictures(store: OAuthStore, slots: number[]) {
  const pictures: Record<string, string> = {};
  for (const slot of slots) {
    const claims = providers[slot].claims(store);
    if (
      typeof claims?.email === 'string' &&
      typeof claims.picture === 'string' &&
      claims.picture.startsWith('https://')
    ) {
      pictures[claims.email.toLowerCase()] = claims.picture;
    }
  }
  return pictures;
}

export type Account = {
  email: string;
  slot: number;
  contactPhotos?: boolean;
  cursor: string;
  queue: string[];
  retry?: string[];
  total?: number;
  // Pending inbox emails per thread. Older saved queues contain only thread IDs.
  emailCounts?: Record<string, number>;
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
export async function connect(
  db: Database,
  store: Store,
  list: Account[],
  now: number,
  photoAccount = '',
) {
  const slot = keys.findIndex((_, i) => !list.some((a) => a.slot === i));
  if (slot < 0) throw Error('All 16 account slots are in use.');
  const provider = photoAccount ? googleProvider(keys[slot], true) : providers[slot];
  await provider.session(store);
  const result = await provider.signIn(store);
  if (!result.ok) throw Error(result.error);
  try {
    const email = String(provider.claims(store)?.email ?? '').toLowerCase();
    if (!email) throw Error('Google did not return an email address.');
    const old = list.find((a) => a.email === email);
    if (photoAccount) {
      if (!old || email !== photoAccount)
        throw Error('Choose ' + photoAccount + ' to enable contact photos.');
      if (!(await provider.session(store)).scopes.includes(contactsScope))
        throw Error('Google Contacts access was not granted.');
      await searchPeople(slot, store, '');
    }
    await saveAccount(
      db,
      old
        ? { ...old, slot, contactPhotos: Boolean(photoAccount) }
        : { email, slot, cursor: '', queue: [], initial: true, paused: true, since: now },
    );
    if (old) store.forget(keys[old.slot]);
  } catch (error) {
    store.forget(keys[slot]);
    throw error;
  }
}
type Contact = {
  emailAddresses?: { value?: string }[];
  photos?: { url?: string; default?: boolean; metadata?: { primary?: boolean } }[];
};
async function searchPeople(slot: number, store: OAuthStore, address: string) {
  const response = await providers[slot].fetch(
    store,
    people +
      '/v1/people:searchContacts?readMask=emailAddresses,photos&query=' +
      encodeURIComponent(address),
  );
  if (!response.ok)
    throw Error('Google Contacts is unavailable. Check that the People API is enabled.');
  return ((await response.json()) as { results?: { person?: Contact }[] }).results ?? [];
}

export async function contactPortraits(slot: number, store: OAuthStore, addresses: string[]) {
  const photos: Record<string, string> = {};
  // Google requires an empty search to refresh the contacts index first.
  await searchPeople(slot, store, '');
  await mapWithConcurrency([...new Set(addresses.filter(Boolean))], 2, async (address) => {
    const results = await searchPeople(slot, store, address);
    const match = results.find(({ person }) =>
      person?.emailAddresses?.some((e) => e.value?.toLowerCase() === address),
    )?.person;
    const images = match?.photos?.filter((p) => !p.default && p.url?.startsWith('https://'));
    const photo = images?.find((p) => p.metadata?.primary) ?? images?.[0];
    if (photo?.url) photos[address] = photo.url;
  });
  return photos;
}

export async function disconnect(db: Database, store: Store, a: Account) {
  await providers[a.slot].signOut(store);
  activeSearch = undefined;
  searchIndex.clear();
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
// Exact can release the store while SQLite or Gmail is in flight. Keep only
// this update's sessions, and use the live store under the OAuth refresh lock.
export function batchSessions(store: OAuthStore, slots: number[]): OAuthStore {
  const sessions = new Map<string, string | null>();
  for (const slot of slots) {
    const key = keys[slot];
    sessions.set(key, store.get(key));
  }
  let refreshing: Promise<void> | undefined;
  return {
    get: (key) => sessions.get(key) ?? null,
    set(key, value) {
      store.set(key, value);
      sessions.set(key, value);
    },
    forget(key) {
      store.forget(key);
      sessions.delete(key);
    },
    async exclusive(key, work) {
      // Two concurrent Gmail requests may receive a 401 for the same token.
      while (refreshing) await refreshing;
      const run = store.exclusive
        ? store.exclusive(key, () => {
            sessions.set(key, store.get(key));
            return work();
          })
        : work();
      refreshing = run.then(
        () => {},
        () => {},
      );
      try {
        return await run;
      } finally {
        refreshing = undefined;
      }
    },
  };
}
export function client(a: Account, store: OAuthStore) {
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
        : { exactTimeout: 30000 },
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
// Only normalized text is cached. Read, pinned and done flags always come from SQLite.
export const searchIndex = new Map<string, ReturnType<typeof indexThread>>();
export type CachedThread = MailThreadSummary & {
  id: string;
  outsideInbox?: boolean;
  from: string[];
  senders?: string[];
};
async function partData(request: Request, file: FilePart) {
  if (file.data || !file.attachment) return file.data ?? '';
  return (
    await request<{ data: string }>('/messages/' + file.message + '/attachments/' + file.attachment)
  ).data;
}
// Split large MIME parts on base64 quartet boundaries to stay within Exact's
// per-turn execution budget, including when a message has several attachments.
declare const scheduler: { yield(): Promise<void> };
async function decodePart(data: string) {
  const chunk = 32 * 1024;
  if (data.length <= chunk) return decodeBase64UrlBytes(data);
  const bytes = new Uint8Array(Math.ceil(data.length / 4) * 3);
  let offset = 0;
  for (let i = 0; i < data.length; i += chunk) {
    const part = decodeBase64UrlBytes(data.slice(i, i + chunk));
    bytes.set(part, offset);
    offset += part.length;
    await scheduler.yield();
  }
  return bytes.subarray(0, offset);
}

export async function fileBytes(db: Database, thread: string, request: Request, file: FilePart) {
  const cached = (
    await db.query('SELECT data FROM files WHERE thread=? AND id=?', [thread, file.id])
  ).rows[0];
  if (cached && cached[0] instanceof Uint8Array) return cached[0];
  return decodePart(await partData(request, file));
}
export async function removeThread(db: Database, id: string) {
  activeSearch?.matches.delete(id);
  searchIndex.delete(id);
  await db.transaction([
    { sql: 'DELETE FROM files WHERE thread=?', params: [id] },
    { sql: 'DELETE FROM threads WHERE id=?', params: [id] },
  ]);
}
async function letter(
  db: Database,
  thread: string,
  request: Request,
  m: Message,
  own: string,
  autoAttachments: boolean,
) {
  const inline = new Map<string, string>();
  const inlineParts: { cid: string; mime: string; attachment: string }[] = [];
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
      const text = new TextDecoder().decode(await decodePart(await partData(request, file)));
      (part.mimeType === 'text/plain' ? plain : html).push(text);
    } else if (part.filename || file.attachment || contentId(part)) {
      const cid = contentId(part);
      // Gmail can include small parts in the message itself. Only request
      // separate attachment data when offline attachment storage is enabled.
      const cache = autoAttachments && (part.body?.size ?? 0) <= 2 * 1024 * 1024;
      const data = cache ? await partData(request, file) : file.data;
      if (data && cid && /^image\/[a-z0-9.+-]+$/i.test(part.mimeType ?? '')) {
        inline.set(
          cid,
          'data:' + part.mimeType + ';base64,' + data.replace(/-/g, '+').replace(/_/g, '/'),
        );
      }
      if (!data && cid && file.attachment && part.mimeType?.startsWith('image/')) {
        inlineParts.push({ cid, mime: part.mimeType, attachment: file.attachment });
      }
      if (cache && data) {
        await db.execute('INSERT OR REPLACE INTO files(thread,id,data) VALUES(?,?,?)', [
          thread,
          file.id,
          await decodePart(data),
        ]);
        file.data = undefined;
      }
      if (!cid || part.filename || (!data && file.attachment)) files.push(file);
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
    inlineParts,
    reply,
    all: [...new Set([...reply, ...recipients('to', 'cc')])],
  };
}
export type Letter = Awaited<ReturnType<typeof letter>>;
// Resolve only images referenced by an opened message. Older cached messages
// have no content-ID mapping, so recover it from Gmail when necessary.
export async function loadInlineImages(request: Request, messages: Letter[]) {
  const images: Record<string, string> = {};
  for (const m of messages) {
    if (!/cid:/i.test(m.html)) continue;
    let parts = m.inlineParts;
    if (!parts) {
      const original = await request<Message>('/messages/' + m.id + '?format=full').catch(
        () => null,
      );
      if (!original) continue;
      parts = collectLeafParts(original.payload).flatMap(({ part }) => {
        const cid = contentId(part),
          attachment = part.body?.attachmentId;
        return cid && attachment ? [{ cid, mime: part.mimeType ?? '', attachment }] : [];
      });
    }
    await mapWithConcurrency(parts, 2, async ({ cid, mime, attachment }) => {
      if (!/^image\/[a-z0-9.+-]+$/i.test(mime) || !m.html.includes('cid:' + cid)) return;
      const result = await request<{ data: string }>(
        '/messages/' + m.id + '/attachments/' + attachment,
      ).catch(() => null);
      if (result?.data)
        images[m.id + ':' + cid] =
          'data:' + mime + ';base64,' + result.data.replace(/-/g, '+').replace(/_/g, '/');
    });
  }
  return images;
}
type Hit = { id: string; snippet?: string };
type SearchPage = { threads?: Hit[]; nextPageToken?: string };
type Cursor = { failed?: boolean; account: Account; pending: Hit[]; token?: string };
type SearchState = {
  cursors: Cursor[];
  matches: Map<string, CachedThread | null>;
  key: string;
};

// Keep previews for the current query only. A revision lets the mailbox render
// local results independently while Gmail is still fetching the next page.
let activeSearch: SearchState | undefined;
let searchRevision = 0;

export function gmailMatches(account: string, query: string, revision: number) {
  return new Map(
    revision && activeSearch?.key === JSON.stringify([account, query])
      ? activeSearch.matches
      : undefined,
  );
}

export async function searchGmail(
  db: Database,
  store: OAuthStore,
  account: string,
  query: string,
  segment: number,
) {
  const result = { account, query, revision: 0, more: false, incomplete: false };
  // Preserve Gmail operators and quoted phrases. Pins exist only on this Mac.
  let pinned = false;
  const q = query
    .replace(
      /"[^"]*"|(^|\s)(-?)(sender:|attachment:|body:|is:pinned\b)/gi,
      (token, space, minus, operator) => {
        if (!operator) return token;
        switch (operator.toLowerCase()) {
          case 'is:pinned':
            if (!minus) pinned = true;
            return space;
          case 'sender:':
            return space + minus + 'from:';
          case 'attachment:':
            return space + minus + 'filename:';
          default:
            return space + minus;
        }
      },
    )
    .trim();
  if (pinned || !query.trim()) {
    activeSearch = undefined;
    return result;
  }
  const key = JSON.stringify([account, query]);
  if (!segment || activeSearch?.key !== key) {
    const state: SearchState = { key, matches: new Map(), cursors: [] };
    activeSearch = state;
    state.cursors = (await accounts(db))
      .filter((a) => !account || a.email === account)
      .map((account) => ({ account, pending: [], token: '' }));
    if (activeSearch !== state) return result;
  }
  const state = activeSearch;
  await mapWithConcurrency(state.cursors, 2, async (cursor) => {
    if (cursor.failed || state !== activeSearch) return;
    const a = cursor.account;
    const request = client(a, store);
    try {
      if (!cursor.pending.length && cursor.token !== undefined) {
        const page = await request<SearchPage>(
          '/threads?maxResults=100&fields=resultSizeEstimate,nextPageToken,threads(id,snippet)&q=' +
            encodeURIComponent(q) +
            (cursor.token ? '&pageToken=' + encodeURIComponent(cursor.token) : ''),
        );
        cursor.token = page.nextPageToken;
        cursor.pending = page.threads ?? [];
      }
      if (!cursor.pending.length || state !== activeSearch) return;
      const ids = cursor.pending.map((hit) => a.email + ':' + hit.id);
      const cached = new Set(
        (
          await db.query(
            'SELECT id FROM threads WHERE id IN (' + ids.map(() => '?').join(',') + ')',
            ids,
          )
        ).rows.map(([id]) => String(id)),
      );
      const missing: Hit[] = [];
      while (cursor.pending.length && missing.length < (segment ? 20 : 8)) {
        const hit = cursor.pending.shift()!;
        const id = a.email + ':' + hit.id;
        if (cached.has(id)) state.matches.set(id, null);
        else if (!state.matches.has(id)) missing.push(hit);
      }
      await mapWithConcurrency(missing, 4, async (hit) => {
        if (activeSearch !== state || cursor.failed) return;
        try {
          const thread = await request<{ messages: Message[] }>(
            '/threads/' + hit.id + '?format=metadata&metadataHeaders=Subject&metadataHeaders=From',
          );
          const messages = thread.messages.filter(visibleMessage);
          const latest = messages.at(-1);
          if (!latest) return;
          const id = a.email + ':' + hit.id;
          const from = messages.flatMap((m) =>
            parseAddresses(m.id, m.payload?.headers ?? []).flatMap((addr) =>
              addr.kind === 'from' && addr.address ? [addr.address.toLowerCase()] : [],
            ),
          );
          state.matches.set(id, {
            id,
            accountId: a.email,
            threadId: hit.id,
            from,
            subject: header(messages[0].payload?.headers, 'Subject') || '(No subject)',
            sender: header(latest.payload?.headers, 'From'),
            snippet: stripHtml(hit.snippet || latest.snippet || ''),
            preview: '',
            receivedAt: Number(latest.internalDate),
            unread: messages.some((m) => m.labelIds?.includes('UNREAD')),
            done: false,
            pinned: false,
            messageCount: messages.length,
            hasAttachments: /(^|\s)(has:attachment|filename:)/i.test(q),
            category: mailCategoryForLabels(latest.labelIds ?? []),
          });
        } catch (error) {
          if (!(error instanceof GmailError && error.status === 404)) cursor.failed = true;
        }
      });
    } catch {
      cursor.failed = true;
    }
  });
  result.revision = ++searchRevision;
  result.incomplete = state.cursors.some((c) => c.failed);
  result.more = state.cursors.some((c) => !c.failed && (c.pending.length || c.token !== undefined));
  return result;
}

function visibleMessage(m: Message) {
  return !m.labelIds?.some((l) => l === 'SPAM' || l === 'TRASH');
}

export async function download(
  db: Database,
  a: Account,
  request: Request,
  threadId: string,
  autoAttachments: boolean,
  fromSearch = false,
) {
  const id = a.email + ':' + threadId;
  let messages: Message[];
  try {
    const thread = await request<{ messages: Message[] }>('/threads/' + threadId + '?format=full');
    messages = thread.messages.filter(visibleMessage);
  } catch (error) {
    if (!(error instanceof GmailError && error.status === 404)) throw error;
    messages = [];
  }
  const inbox = messages.filter((m) => m.labelIds?.includes('INBOX'));
  const outsideInbox = !inbox.length;
  // History updates for a previously opened sent or archived conversation
  // should refresh its offline copy without importing unrelated history.
  const keep =
    outsideInbox &&
    messages.length &&
    (fromSearch ||
      (
        await db.query(
          "SELECT id FROM threads WHERE id=? AND json_extract(summary,'$.outsideInbox')=1",
          [id],
        )
      ).rows.length);
  const latest = keep ? messages.at(-1) : inbox.at(-1);
  if (!latest) {
    await removeThread(db, id);
    return { count: 0, notice: undefined };
  }
  const letters: Letter[] = [];
  for (const m of messages)
    letters.push(await letter(db, id, request, m, a.email, autoAttachments));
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
    outsideInbox,
    unread: (outsideInbox ? messages : inbox).some((m) => m.labelIds?.includes('UNREAD')),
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
  searchIndex.delete(id);
  const notify =
    !outsideInbox &&
    summary.unread &&
    summary.receivedAt >= a.since &&
    (!previous || Number(previous[0]) < summary.receivedAt);
  return { count: inbox.length, notice: notify ? summary : undefined };
}

export function pendingEmails(a: Account, ids: string[]) {
  return ids.reduce((sum, id) => sum + (a.emailCounts?.[id] ?? 1), 0);
}

// List message references so a single thread can contribute several inbox emails.
// Fetch the full conversation only once, keeping the existing 1,000-thread limit.
async function baseline(request: Request, a: Account) {
  const profile = await request<{ historyId: string }>('/profile');
  const counts = new Map<string, number>();
  const seen = new Set<string>();
  let page = '';
  do {
    const result = await request<{
      messages?: { id: string; threadId: string }[];
      nextPageToken?: string;
    }>('/messages?labelIds=INBOX&maxResults=500' + page);
    for (const { id, threadId } of result.messages ?? []) {
      if (seen.has(id) || (counts.size >= 1000 && !counts.has(threadId))) continue;
      seen.add(id);
      counts.set(threadId, (counts.get(threadId) ?? 0) + 1);
    }
    page = result.nextPageToken ? '&pageToken=' + encodeURIComponent(result.nextPageToken) : '';
  } while (page && counts.size < 1000);
  a.queue = [...counts.keys()];
  a.emailCounts = Object.fromEntries(counts);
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
export async function sync(
  db: Database,
  store: OAuthStore,
  a: Account,
  resuming: boolean,
  autoAttachments: boolean,
) {
  const request = client(a, store);
  // Retry interrupted work once on resume. Failed items wait for the next
  // sync so one bad thread cannot starve the rest of this download.
  if (resuming && a.queue.length && a.retry?.length) {
    a.queue = [...new Set([...a.retry, ...a.queue])];
    a.retry = [];
  }
  if (!a.queue.length) {
    await changes(db, request, a);
    // Merge retries after new mail so a bad conversation never holds up history.
    a.queue = [...new Set([...a.queue, ...(a.retry ?? [])])];
    a.retry = [];
    a.total = pendingEmails(a, a.queue);
    if (!a.total) a.initial = false;
    await saveAccount(db, a);
  }
  a.total ??= pendingEmails(a, a.queue);
  const notices: string[] = [];
  if (!a.queue.length) return { notices, error: '' };
  const blocked = new Set(
    (await db.query("SELECT email FROM decisions WHERE status='blocked'")).rows.map(([email]) =>
      String(email),
    ),
  );
  const batch = a.queue.slice(0, 8);
  const results = await mapWithConcurrency(batch, 2, async (id) => {
    try {
      return { ok: true as const, id, ...(await download(db, a, request, id, autoAttachments)) };
    } catch (error) {
      return { ok: false as const, id, error };
    }
  });
  let error = '';
  let backOff = false;
  let networkFailures = 0;
  for (const result of results) {
    if (!result.ok) {
      const cause = result.error;
      error ||= messageFor(cause);
      (a.retry ??= []).push(result.id);
      if (cause instanceof OAuthError || (cause instanceof GmailError && cause.status >= 500)) {
        networkFailures++;
      }
      // One timeout or server error can be specific to a single large thread.
      // Stop immediately for an expired session or a quota refusal.
      if (
        (cause instanceof OAuthError && cause.signedOut) ||
        (cause instanceof GmailError && [401, 403, 429].includes(cause.status))
      )
        backOff = true;
      continue;
    }
    // Reconcile messages added or removed since listing, including history updates.
    a.total += result.count - (a.emailCounts?.[result.id] ?? 1);
    if (a.emailCounts) delete a.emailCounts[result.id];
    const item = result.notice;
    if (item && !a.initial && !item.from.some((email) => blocked.has(email)))
      notices.push(item.sender + ' · ' + item.subject);
  }
  a.queue.splice(0, batch.length);
  if (backOff || networkFailures === batch.length) {
    a.retry = [...a.queue, ...(a.retry ?? [])];
    a.queue = [];
  } else if (!a.queue.length) {
    a.initial = false;
  }
  await saveAccount(db, a);
  return { notices, error };
}

// Snapshot Gmail's candidates before moving anything. Trashing during pagination
// would change the result set, and a new message must still reach Gatekeeper.
export async function trashSender(
  db: Database,
  list: Account[],
  store: OAuthStore,
  address: string,
  cutoff: number,
) {
  if (
    !/^[^\s<>@"]+@[^\s<>@"]+$/.test(address) ||
    list.some((a) => a.email.toLowerCase() === address)
  ) {
    throw Error('Choose a sender other than your own account.');
  }
  const targets: { account: Account; id: string; threadId: string }[] = [];
  for (const account of list) {
    const request = client(account, store);
    const q = encodeURIComponent('from:"' + address + '" before:' + Math.ceil(cutoff / 1000));
    let token = '';
    do {
      const page = await request<{
        messages?: { id: string; threadId: string }[];
        nextPageToken?: string;
      }>(
        '/messages?maxResults=500&q=' +
          q +
          (token ? '&pageToken=' + encodeURIComponent(token) : ''),
      );
      for (const hit of page.messages ?? []) targets.push({ account, ...hit });
      token = page.nextPageToken ?? '';
    } while (token);
  }

  const changed = new Map<string, (typeof targets)[number]>();
  let failed = false;
  await mapWithConcurrency(targets, 3, async (target) => {
    if (failed) return;
    const { account, id, threadId } = target;
    const request = client(account, store);
    try {
      // Gmail's from: can match display names and aliases. Verify the actual
      // From header and move just this message, never the entire conversation.
      const m = await request<Message>('/messages/' + id + '?format=metadata&metadataHeaders=From');
      const from = parseAddresses(id, m.payload?.headers ?? []).filter((a) => a.kind === 'from');
      if (
        from.length !== 1 ||
        from[0].address?.toLowerCase() !== address ||
        !visibleMessage(m) ||
        m.labelIds?.includes('DRAFT') ||
        !(Number(m.internalDate) <= cutoff)
      )
        return;
      await request('/messages/' + id + '/trash', {});
      changed.set(account.email + ':' + threadId, target);
    } catch (error) {
      if (!(error instanceof GmailError && error.status === 404)) failed = true;
    }
  });

  // Reconcile partial successes too. Keep other people's replies and avoid
  // downloading archived conversations that weren't cached in the first place.
  for (const [key, { account, threadId }] of changed) {
    if (!(await db.query('SELECT id FROM threads WHERE id=?', [key])).rows.length) continue;
    try {
      await download(db, account, client(account, store), threadId, false);
    } catch {
      const current = (await accounts(db)).find((a) => a.email === account.email);
      if (current) {
        current.retry = [...new Set([...(current.retry ?? []), threadId])];
        await saveAccount(db, current);
      }
      failed = true;
    }
  }
  if (failed) throw Error('Some messages could not be moved or refreshed. Sync and try again.');
  if (!changed.size)
    throw Error('No matching messages were found in Gmail. Refresh your inbox and try again.');
}
