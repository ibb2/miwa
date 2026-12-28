-- Synthetic, paused mailbox. The optimized first launch creates the schema on connect.
BEGIN;
CREATE TABLE IF NOT EXISTS accounts(email TEXT PRIMARY KEY,state TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY,email TEXT,received INTEGER,summary TEXT,fields TEXT,letters TEXT,pinned INTEGER DEFAULT 0,done INTEGER DEFAULT 0);
INSERT INTO accounts VALUES ('reader@example.org',json_object('email','reader@example.org','slot',0,'paused',json('true'),'since',0,'queue',json('[]'),'cursor','','initial',json('false')));
WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<1000),
mail AS (
  SELECT i, 'sender'||(i%12)||'@example.org' sender, 'Project update '||i subject,
    1797350400000-i*60000 stamp, 'reader@example.org' account, 'Next week we will review the draft.' body
  FROM seq
)
INSERT INTO threads(id,email,received,summary,fields,letters,pinned)
SELECT account||':'||i,account,stamp,
  json_object('id',account||':'||i,'threadId',printf('%d',i),'sender',sender,'from',json_array(sender),
    'accountId',account,'subject',subject,'receivedAt',stamp,'unread',json(iif(i%2,'true','false')),
    'messageCount',1,'snippet',body,'hasAttachments',json('false')),
  json_object('sender',sender,'subject',subject,'body',body,'attachment',''),
  json_array(json_object('id',printf('%d',i),'sender',sender,'from',sender,'recipients',account,'body',body,
    'html','<p>'||body||'</p>','sent',stamp,'reply',json_array(sender),'all',json_array(sender),'files',json('[]'))),
  i%10=0 FROM mail;
COMMIT;
