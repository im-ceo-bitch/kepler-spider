SELECT COALESCE(SUM(CASE WHEN mailbox=?1 THEN length(body) ELSE 0 END),0), COALESCE(SUM(length(body)),0)
FROM packets WHERE body IS NOT NULL
