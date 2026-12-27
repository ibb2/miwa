import type { Database } from '../app.contract.d.ts';

// A card and all of its actions refer to one mailbox and one sender.
export function senderKey(account: string, email: string) {
  return account + '\n' + email;
}

export async function senderDecisions(db: Database) {
  // Existing sender decisions remain defaults until a mailbox overrides them.
  const rows = await db.query(
    "SELECT '',email,status FROM decisions UNION ALL SELECT account,email,status FROM account_decisions",
  );
  const rules = new Map<string, string>();
  for (const [account, email, status] of rows.rows)
    rules.set(senderKey(String(account), String(email)), String(status));
  return {
    status(account: string, email: string) {
      return rules.get(senderKey(account, email)) ?? rules.get(senderKey('', email));
    },
    globalBlock(email: string) {
      return rules.get(senderKey('', email)) === 'blocked';
    },
  };
}

export async function decideSender(db: Database, account: string, email: string, action: string) {
  if (action === 'blockAll') {
    await db.transaction([
      { sql: 'DELETE FROM account_decisions WHERE email=?', params: [email] },
      {
        sql: "INSERT OR REPLACE INTO decisions(email,status) VALUES(?,'blocked')",
        params: [email],
      },
    ]);
  } else if (action === 'unblockAll') {
    await db.transaction([
      { sql: 'DELETE FROM decisions WHERE email=?', params: [email] },
      {
        sql: "INSERT OR REPLACE INTO account_decisions(account,email,status) SELECT email,?,'approved' FROM accounts",
        params: [email],
      },
    ]);
  } else if (action === 'approved' || action === 'blocked') {
    await db.execute(
      'INSERT OR REPLACE INTO account_decisions(account,email,status) VALUES(?,?,?)',
      [account, email, action],
    );
  } else {
    throw Error('Unknown sender action.');
  }
}
