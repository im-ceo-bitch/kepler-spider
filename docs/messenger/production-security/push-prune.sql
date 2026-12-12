DELETE FROM seen WHERE NOT EXISTS (SELECT 1 FROM active_routes a WHERE a.device=seen.device AND a.mailbox=seen.mailbox);
DELETE FROM devices WHERE NOT EXISTS (SELECT 1 FROM active_routes a WHERE a.device=devices.device);
DROP TABLE active_routes;
