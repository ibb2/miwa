import { call } from './mail/platform';
import { answer } from './mailbox';
import type { Database, Storage, Store } from './mail/runtime';

declare function finishMail(id: number, error: string, result: string): void;
const db: Database = {
  async query(sql, params = []) {
    return { rows: call('query', { sql, params }) };
  },
  async execute(sql, params = []) {
    call('execute', { sql, params });
  },
  async transaction(commands) {
    call('transaction', commands);
  },
  async close() {
    call('close', null);
  },
};
const storage: Storage = {
  sqlite: {
    async open() {
      call('open', null);
      return db;
    },
  },
  fs: {
    async mkdir(path) {
      call('mkdir', path);
    },
    async atomicWriteFile(path, bytes) {
      call('save', { path, bytes });
    },
  },
};
const store: Store = {
  get: (key) => call('get', key),
  set: (key, value) => call('set', { key, value }),
  forget: (key) => call('forget', key),
};
Object.assign(globalThis, {
  async invokeMail(
    id: number,
    source: Parameters<typeof answer>[0],
    args: Parameters<typeof answer>[1],
  ) {
    try {
      const result = await answer(source, args, store, storage);
      finishMail(id, '', JSON.stringify(result));
    } catch (error) {
      finishMail(id, String(error), '');
    }
  },
});
