-- A fourth device class: the appliance.
--
-- Some devices are not a person's and are not smart-home kit either: an SMS
-- gateway phone, a build agent, a media server. They need ordinary internet,
-- they should never be caught by a time limit or a "kids off", and calling
-- them "infrastructure" is misleading, because infrastructure means the
-- network's own equipment (the access point, the gateway) which nothing
-- should ever touch.
--
--   personal   belongs to a person, filtered and metered by their tier
--   iot        smart home: locked down, vendor cloud only, never cut
--   appliance  unrestricted device: full internet, no person, no time limits
--   infra      the network's own equipment, never touched by any control
-- Only on a database that has no such constraint yet. schema-shared.sql, later
-- in the load order, replaces it with a wider list (adding 'shared'), so
-- dropping and re-adding this narrower one on a second load failed on any
-- household with a shared device, and load.sh reported the whole load FAILED
-- (found 2026-10-20 by the backup plan's restore drill; test/schema-test.sh).
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'devices_category_check' AND conrelid = 'devices'::regclass) THEN
    ALTER TABLE devices ADD CONSTRAINT devices_category_check
      CHECK (category IN ('personal','iot','appliance','infra'));
  END IF;
END $$;
COMMENT ON COLUMN devices.category IS 'personal | iot | appliance | infra';
