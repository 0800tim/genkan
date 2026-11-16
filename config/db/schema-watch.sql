-- The watch: turning "something has quietly stopped" into one message a
-- parent reads (2026-10-16).
--
-- Until now the only thing that checked the whole box was genkan-health, and
-- nothing ran it. From 2026-10-10 to 10-16 the kids' network card was gone,
-- the gateway sat waiting for it with the firewall unloaded, every timer
-- reported success, and not one alert was raised. bin/genkan-watch runs every
-- five minutes (kids-watch.timer), asks genkan-health and systemd, and keeps
-- here how long each problem has lasted, so that it can follow the household
-- alerting rules rather than shout on every run:
--
--   * a FAIL has to last two runs (ten minutes) before it raises an urgent
--     alert, and while it lasts it is repeated at most once a day;
--   * a WARN never alerts by itself: it waits for the 07:30 digest
--     (kids-watch-digest.timer), one message listing what needs a parent;
--   * "back to normal" is said only about something that was alerted on;
--   * anything that clears inside ten minutes is logged and nothing more.
--
-- The alerts land in `alerts` like every other, so genkan-notify carries them
-- by whatever routes the household has set, and the dashboard shows them.

CREATE TABLE IF NOT EXISTS watch_state (
  check_key   text PRIMARY KEY,               -- genkan-health's key, or the watch's own
  status      text NOT NULL CHECK (status IN ('ok','warn','fail')),
  since       timestamptz NOT NULL DEFAULT now(),   -- when it entered this status
  streak      int  NOT NULL DEFAULT 1,              -- consecutive runs in this status
  headline    text,
  detail      text,
  alerted_at  timestamptz,                    -- the last urgent alert for the current failure
  digested_at timestamptz,                    -- the last digest that named it (a WARN is named at most weekly)
  updated     timestamptz NOT NULL DEFAULT now()
);

-- One row: when the watch last ran and last sent its digest. The dashboard's
-- footer reads the heartbeat file the watch writes, not this, because the
-- footer has no database handle; this is for genkan-health and for people.
CREATE TABLE IF NOT EXISTS watch_runs (
  only_row    boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  last_run    timestamptz,
  last_digest date
);
INSERT INTO watch_runs (only_row) VALUES (true) ON CONFLICT DO NOTHING;

-- The words that reach a phone. Detail is allowed (it is about the box, never
-- about a child), names are not needed.
INSERT INTO notify_wording(category, title, body_one, body_many, name_ok, detail_ok, priority, tags) VALUES
 ('watch', 'Genkan needs you',
  'Something on the Genkan box has stopped working and has not come back by itself. The detail is on the dashboard at home.',
  'Several things on the Genkan box have stopped working and have not come back by themselves. The detail is on the dashboard at home.',
  false, true, 5, 'house'),
 ('watch-digest', 'Genkan: worth a look today',
  'One thing on the Genkan box has been less than right for a while. Nothing is down. The detail is on the dashboard at home.',
  'A few things on the Genkan box have been less than right for a while. Nothing is down. The detail is on the dashboard at home.',
  false, true, 3, 'house'),
 ('watch-clear', 'Genkan: back to normal',
  'The problem Genkan told you about has cleared by itself.',
  'The problems Genkan told you about have cleared by themselves.',
  false, true, 2, 'house')
ON CONFLICT (category) DO NOTHING;

GRANT SELECT ON watch_state, watch_runs TO kids_app;
