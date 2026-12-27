import type { OAuthStore } from '../vendor/oauth';
export type Store = OAuthStore;
type Value = string | number | null | Uint8Array;
export interface Database {
  query(sql: string, params?: Value[]): Promise<{ rows: Value[][] }>;
  execute(sql: string, params?: Value[]): Promise<void>;
  transaction(commands: { sql: string; params?: Value[] }[]): Promise<void>;
  close(): Promise<void>;
}
export interface Storage {
  sqlite: { open(path: string): Promise<Database> };
  fs: {
    mkdir(path: string): Promise<void>;
    atomicWriteFile(path: string, bytes: Uint8Array): Promise<void>;
  };
}
type Account = {
  email: string;
  slot: number;
  contactPhotos: boolean;
};

type AccountPictures = {
  data: string;
};

type Mailbox = {
  hasMail: boolean;
  needsDownload: boolean;
  hiddenDone: boolean;
  accounts: Account[];
  threadRows: string;
  senderRows: string;
  total: number;
  inbox: number;
  pins: number;
  pendingCount: number;
  blockedCount: number;
};

type FileItem = {
  id: string;
  name: string;
};

type Letter = {
  id: string;
  sender: string;
  name: string;
  initials: string;
  address: string;
  logo: string;
  contacts: string;
  account: string;
  details: string;
  recipients: string;
  date: string;
  body: string;
  html: string;
  reply: string[];
  all: string[];
  quote: string;
  files: FileItem[];
};

type InlineImages = {
  thread: string;
  data: string;
};

type Detail = {
  thread: string;
  needsInline: boolean;
  unread: boolean;
  pinned: boolean;
  done: boolean;
  subject: string;
  messages: Letter[];
};

type ResultInfo = {
  syncUpdate: boolean;
  total: number;
  completed: number;
  error: string;
  status: string;
  more: boolean;
  unread: number;
  notice: string;
  path: string;
};

interface SourceMap {
  mailbox: {
    args: [
      account: string,
      page: string,
      query: string,
      showDone: boolean,
      senderIcons: boolean,
      locale: string,
      zone: string,
      now: number,
    ];
    result: Mailbox;
  };
  accountPictures: { args: [slots: number[]]; result: AccountPictures };
  conversation: {
    args: [id: string, messageId: string, locale: string, zone: string];
    result: Detail;
  };
  portraits: { args: [id: string, senders: string, slots: number[]]; result: InlineImages };
  inlineImages: { args: [id: string, messageId: string, slots: number[]]; result: InlineImages };
  update: {
    args: [
      op: string,
      id: string,
      value: string,
      now: number,
      muted: string[],
      slots: number[],
      autoAttachments: boolean,
    ];
    result: ResultInfo;
  };
}
export type Result<K extends keyof SourceMap> = SourceMap[K]['result'];
type Handler<K extends keyof SourceMap> = (
  args: SourceMap[K]['args'],
  store: Store,
  storage: Storage,
) => Result<K> | Promise<Result<K>>;
export type Sources = { [K in keyof SourceMap]: Handler<K> };
export type Answer = <K extends keyof SourceMap>(
  name: K,
  ...args: Parameters<Handler<K>>
) => ReturnType<Handler<K>>;
