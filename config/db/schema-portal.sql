-- The kids' portal: signing in as yourself.
--
-- Until now the portal knew a child by the address of the device making the
-- request (whoIs() in dashboard/portal.mjs, matched against
-- devices.reserved_ip). That is a good property and it is why earning cannot
-- be farmed: a POST that credits minutes is refused unless the device really
-- belongs to that child.
--
-- It is not an identity, though. A shared family iPad belongs to whoever is
-- holding it, a child on a new device is nobody at all, and "you are whatever
-- you are holding" stops being good enough the moment the portal holds a
-- learning record and a tutor conversation rather than just a clock.
-- docs/KIDS-PORTAL.md has the reasoning.

-- THE PIN IS SEPARATE FROM THE CLAIM PIN, ON PURPOSE.
--
-- children.claim_pin (schema-claim.sql) answers "may this device be bound to
-- this child immediately, or does it wait for a parent". It exists only when
-- device claiming is switched on, which is off by default, and NULL there
-- means "claim without a PIN", an open door by design.
--
-- This one answers "is the person holding this device that child". NULL here
-- means the opposite: no PIN, so no sign-in, so this child cannot sign in at
-- all. Two questions, two defaults, two columns. Sharing one column would have
-- meant that turning on device claiming quietly handed out portal sign-in, or
-- that clearing one revoked the other.
--
-- Stored as salt:sha256(salt:pin), never as a number. The adversary here is a
-- clever child with time and access to the house, so a plain PIN in a column
-- somebody can read over a shoulder is not good enough.
ALTER TABLE children ADD COLUMN IF NOT EXISTS portal_pin text;
COMMENT ON COLUMN children.portal_pin IS
  'salt:sha256 digest of the child''s portal sign-in PIN. NULL = cannot sign in.';

-- Wrong PINs, so guessing can be slowed down.
--
-- Four digits is ten thousand combinations, which a bored child with a browser
-- and an evening will happily walk through. The portal counts failures per
-- source address and refuses to check any more once there have been too many
-- in the window, which turns an evening into several years.
--
-- Keyed on the address rather than the child on purpose: the attacker picks
-- which name to guess at, so counting per child would let them cycle through
-- siblings to keep every counter low. The device cannot be changed as easily
-- as the name being guessed.
CREATE TABLE IF NOT EXISTS portal_pin_attempts (
  id     bigserial   PRIMARY KEY,
  ip     inet        NOT NULL,
  child  text,                        -- the name that was tried, for the audit
  ts     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS portal_pin_attempts_ip_idx ON portal_pin_attempts (ip, ts DESC);
COMMENT ON TABLE portal_pin_attempts IS
  'Failed portal PIN attempts, per source address. Read to rate limit, pruned nightly.';

-- One row, holding the secret that signs a sign-in cookie.
--
-- It lives in the database rather than in the environment so that the host
-- copy of the portal and the container copy agree, and so a restart does not
-- sign every child out. The portal generates it on first use with Node's
-- randomBytes and writes it here with ON CONFLICT DO NOTHING, which is why
-- there is no default: a random default would need pgcrypto, and a predictable
-- one would be worse than none.
CREATE TABLE IF NOT EXISTS portal_settings (
  only_row       boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  session_secret text    NOT NULL,
  -- How long a sign-in lasts. A child's own device should not ask every time;
  -- a shared iPad should not stay signed in as one child for a fortnight.
  session_hours  integer NOT NULL DEFAULT 12 CHECK (session_hours BETWEEN 1 AND 720),
  -- Whether a PIN session alone may EARN minutes, or whether earning still
  -- needs the device to belong to that child. Default false, which is the
  -- rule docs/KIDS-PORTAL.md argues for: siblings learn each other's PINs, and
  -- a PIN that can earn is a PIN that can farm a brother's minutes.
  pin_may_earn   boolean NOT NULL DEFAULT false
);
COMMENT ON TABLE portal_settings IS
  'One row. Signing secret and sign-in policy for the kids portal.';

-- What a child is allowed to see about themselves, ready to render.
--
-- Per child, per day, per category, for the last four weeks, with the day's
-- general budget alongside so the page can say "30 of your 90 minutes" rather
-- than a bare number. The privacy charter (P11) already promises a child their
-- own data; this is the view that keeps that promise honest, because it can
-- only ever return ONE child's rows and the portal passes the child it
-- authenticated.
--
-- 'download' is present but is never screen time: the meter counts bytes for
-- it and deliberately never charges or enforces it (METERING.md). A page that
-- showed it beside gaming would be telling a child that a system update was
-- their afternoon.
CREATE OR REPLACE VIEW child_day_usage AS
SELECT c.id                       AS child_id,
       d.day,
       COALESCE(u.category, 'other') AS category,
       COALESCE(u.used_min, 0)    AS used_min,
       COALESCE(l.budget_min, 0)  AS budget_min,
       COALESCE(l.bonus_min, 0)   AS bonus_min,
       COALESCE(l.used_min, 0)    AS total_used_min
  FROM children c
  CROSS JOIN LATERAL (
        SELECT generate_series(CURRENT_DATE - 27, CURRENT_DATE, '1 day')::date AS day
  ) d
  LEFT JOIN time_ledger    l ON l.child_id = c.id AND l.day = d.day
  LEFT JOIN category_usage u ON u.child_id = c.id AND u.day = d.day
 WHERE c.kind IN ('child', 'guest-child');
COMMENT ON VIEW child_day_usage IS
  'One child''s own four weeks: category minutes and the day''s budget. Portal reads it.';
