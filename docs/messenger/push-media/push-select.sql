SELECT p.id FROM packets p JOIN mailboxes m ON p.mailbox=m.id
WHERE p.mailbox=?1 AND p.body IS NOT NULL AND p.expires>?2 AND m.lease>?2
ORDER BY p.rowid LIMIT 512
