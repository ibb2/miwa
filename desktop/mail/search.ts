import type { MailThreadSummary } from './types';

type Fields = NonNullable<MailThreadSummary['searchFields']>;
type Field = keyof Fields;
type Term = { field?: Field; text: string; fuzzy: boolean; exclude: boolean };
type SearchEntry = { fields: Fields; words: string[]; bodyText: string };
type Match = { score: number; preview?: string };

function normalize(text = '') {
  return text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase().replace(/\s+/g, ' ').trim();
}

export function indexThread(thread: MailThreadSummary, fields = thread.searchFields): SearchEntry {
  const subject = normalize(fields?.subject || thread.subject);
  const sender = normalize(fields?.sender || thread.sender);
  const attachment = normalize(fields?.attachment ?? '');
  const bodyText = (fields?.body || thread.preview || thread.snippet || '')
    .replace(/\s+/g, ' ')
    .trim();
  const body = normalize(bodyText);
  return {
    bodyText,
    fields: { subject, sender, body, attachment },
    words: [subject, sender, attachment].join(' ').match(/[\p{L}\p{N}]+/gu) ?? [],
  };
}

// A single edit or swapped pair in a name, subject or filename. Avoid doing
// edit-distance work on every word in every message body.
function near(word: string, term: string) {
  if (Math.abs(word.length - term.length) > 1) return false;
  let i = 0;
  while (i < word.length && word[i] === term[i]) i++;
  if (word.length !== term.length) {
    return word.length > term.length
      ? word.slice(i + 1) === term.slice(i)
      : word.slice(i) === term.slice(i + 1);
  }
  return (
    word.slice(i + 1) === term.slice(i + 1) ||
    (word[i] === term[i + 1] && word[i + 1] === term[i] && word.slice(i + 2) === term.slice(i + 2))
  );
}

const flags = new Map<string, (thread: MailThreadSummary) => boolean>([
  ['is:read', (t) => !t.unread],
  ['is:unread', (t) => t.unread],
  ['is:pinned', (t) => t.pinned],
  ['has:attachment', (t) => t.hasAttachments],
]);

function parseQuery(query: string) {
  const terms: Term[] = [];
  const filters: ((thread: MailThreadSummary) => boolean)[] = [];
  const pattern =
    /(-?)(?:(subject|sender|from|attachment|filename|body):\s*)?(?:"([^"]*)"?|([^\s"]+))/gi;
  for (const match of query.matchAll(pattern)) {
    const text = normalize(match[3] ?? match[4] ?? '');
    if (!text) continue;
    const exclude = match[1] === '-';
    const prefix = match[2]?.toLowerCase();
    const field = (prefix === 'from' ? 'sender' : prefix === 'filename' ? 'attachment' : prefix) as
      Field | undefined;
    const literal = match[3] !== undefined || !!field;
    const flag = !literal && flags.get(text);
    if (flag) {
      filters.push(exclude ? (t) => !flag(t) : flag);
    } else {
      terms.push({ text, field, exclude, fuzzy: !literal && !exclude && text.length >= 4 });
    }
  }
  return { terms, filters };
}

const weights: [Field, number][] = [
  ['sender', 8],
  ['subject', 7],
  ['attachment', 5],
  ['body', 3],
];

export function compileSearch(query: string) {
  const { terms, filters } = parseQuery(query);
  return {
    needsText: terms.length > 0,
    matches(thread: MailThreadSummary, entry?: SearchEntry): Match | undefined {
      if (!filters.every((filter) => filter(thread))) return;
      let score = 0;
      let preview: string | undefined;
      for (const term of terms) {
        if (!entry) return;
        let points = 0;
        for (const [field, weight] of weights) {
          if (term.field && term.field !== field) continue;
          const value = entry.fields[field];
          const at = value.indexOf(term.text);
          if (at < 0) continue;
          if (!term.exclude && !preview && field === 'body') {
            const start = Math.max(0, at - 36);
            preview = (start ? '…' : '') + entry.bodyText.slice(start, start + 180);
          }
          if (!term.exclude && !preview && field === 'attachment') {
            preview = entry.fields.attachment;
          }
          points = weight + (at === 0 ? 1 : 0);
          break;
        }
        if (!points && term.fuzzy && entry.words.some((word) => near(word, term.text))) points = 1;
        if (term.exclude ? points > 0 : !points) return;
        score += points;
      }
      return { score, preview };
    },
  };
}

export function createMailSearch(threads: readonly MailThreadSummary[]) {
  const index = new Map(threads.map((thread) => [thread, indexThread(thread)]));
  return (query: string, candidates: readonly MailThreadSummary[]) => {
    const search = compileSearch(query);
    return candidates
      .flatMap((thread) => {
        const match = search.matches(thread, index.get(thread));
        return match ? [{ thread, score: match.score }] : [];
      })
      .sort((a, b) => b.score - a.score)
      .map((hit) => hit.thread);
  };
}
