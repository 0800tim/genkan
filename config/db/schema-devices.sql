-- Device classification. Every device falls into one of three CLASSES, which
-- decides how it is treated:
--   personal   a person's phone/tablet/laptop/console. Assignable to a person,
--              filtered and metered by their tier.
--   iot        smart-home kit: cameras, locks, speakers, vacuums, fridges,
--              lights. Belongs to the household, never assigned to a kid, never
--              metered, and NEVER cut by "kids off" (you do not want the front
--              door lock or the security camera going dark at bedtime).
--   infra      the access point, gateway, switches. Not a client at all.
-- `kind` is the specific type (echo, camera, vacuum, phone, ap, ...); `category`
-- is the class above; `vendor` is the manufacturer guessed from the MAC/hostname.
ALTER TABLE devices ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'personal';
  -- personal | iot | infra
ALTER TABLE devices ADD COLUMN IF NOT EXISTS vendor text;
COMMENT ON COLUMN devices.category IS 'personal | iot | infra';

-- FORGETTING HAS TO OUTLIVE THE LEASE.
--
-- `genkan forget` deletes the devices row and releases any static reservation,
-- but AdGuard goes on holding the DYNAMIC lease for that MAC for up to twelve
-- hours, and genkan-devicescan builds the devices table FROM the lease list.
-- So every forgotten row came straight back on the next tick, same MAC, same
-- address, and a parent's cleanup silently undid itself. Observed on
-- 2026-09-04: five rows forgotten by hand were all back within three minutes,
-- and the command had cheerfully reported success on each one.
--
-- AdGuard has no API for dropping a single dynamic lease, and resetting them
-- all would renumber every device in the house, so the memory lives here
-- instead. The database decides what a device is; the lease table does not.
--
-- A tombstone is lifted the moment the device is genuinely on the wire again,
-- REACHABLE in the gateway's neighbour table, which is what "it will come back
-- as a new device if it ever returns" was always meant to mean. A lease that
-- simply has not expired yet is not a return.
CREATE TABLE IF NOT EXISTS forgotten_devices (
  mac          macaddr     PRIMARY KEY,
  forgotten_at timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE forgotten_devices IS
  'MACs a parent forgot. devicescan will not recreate these from a stale lease.';

-- Keep the roster view in step (add category + vendor).
--
-- WARNING, AND IT HAS BITTEN TWICE. This is NOT the final device_roster.
-- schema-shared.sql loads sixteen files later and redefines it with the columns
-- the dashboard actually reads: present_at, active_at, device_tier,
-- filter_tier and the sweep flags. Applying THIS file on its own, the ordinary
-- thing to do after editing it, drops those columns and every dashboard page
-- 500s with column device_tier does not exist. It happened to the live box and
-- both public demos on 2026-09-04.
--
-- So: never load one schema file by hand. Use config/db/load.sh, which is the
-- executable copy of the order. If you must load this one alone, load
-- schema-shared.sql straight after it and check a page before walking away.
DROP VIEW IF EXISTS device_roster;
CREATE VIEW device_roster AS
SELECT d.id, d.label, d.hostname, d.mac::text AS mac, host(d.reserved_ip) AS ip,
       d.kind AS device_kind, d.category, d.vendor, d.is_active, d.last_seen,
       c.id AS person_id, c.name AS person, c.kind AS person_kind, c.policy_tier,
       (c.id IS NULL) AS unassigned
FROM devices d LEFT JOIN children c ON c.id = d.child_id;
GRANT SELECT ON device_roster TO kids_app;
