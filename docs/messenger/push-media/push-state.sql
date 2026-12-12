PRAGMA journal_mode=WAL;
PRAGMA synchronous=FULL;
PRAGMA secure_delete=ON;
CREATE TABLE IF NOT EXISTS seen(device TEXT NOT NULL,mailbox BLOB NOT NULL,packet BLOB NOT NULL,expires INTEGER NOT NULL,PRIMARY KEY(device,mailbox,packet));
CREATE INDEX IF NOT EXISTS seen_expiry ON seen(expires);
CREATE TABLE IF NOT EXISTS devices(device TEXT PRIMARY KEY NOT NULL,next_ms INTEGER NOT NULL);
