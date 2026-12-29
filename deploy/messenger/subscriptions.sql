PRAGMA journal_mode=WAL;
PRAGMA synchronous=FULL;
PRAGMA secure_delete=ON;
PRAGMA foreign_keys=ON;

CREATE TABLE settings(
  id INTEGER PRIMARY KEY CHECK(id=1),
  version INTEGER NOT NULL CHECK(version=1),
  environment TEXT NOT NULL CHECK(environment IN ('sandbox','production')),
  topic TEXT NOT NULL CHECK(topic='com.spyder.wallet'),
  origin TEXT NOT NULL,
  mailbox_path TEXT NOT NULL
);

-- Each operator grant authorizes a single installation and a fixed set of
-- mailbox IDs. No read capabilities, Spyder IDs or bearer secrets live here.
CREATE TABLE grants(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  credential BLOB NOT NULL UNIQUE CHECK(length(credential)=32),
  lease INTEGER NOT NULL CHECK(lease>0),
  sequence INTEGER NOT NULL DEFAULT 0 CHECK(sequence>=0),
  subscribed INTEGER NOT NULL DEFAULT 0 CHECK(subscribed IN (0,1)),
  token TEXT UNIQUE,
  invalidated BLOB CHECK(invalidated IS NULL OR length(invalidated)=32),
  expires INTEGER NOT NULL DEFAULT 0 CHECK(expires>=0 AND expires<=lease),
  CHECK((token IS NULL AND expires=0) OR
        (subscribed=1 AND token IS NOT NULL AND length(token) BETWEEN 32 AND 256 AND expires>0))
);
CREATE TABLE assignments(
  mailbox BLOB PRIMARY KEY NOT NULL CHECK(length(mailbox)=32),
  grant_id INTEGER NOT NULL REFERENCES grants(id) ON DELETE CASCADE
);
CREATE INDEX assignments_by_grant ON assignments(grant_id);
