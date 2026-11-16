-- Weekly goals per child: the one number a parent and a kid agreed on.
--
-- A goal is deliberately small. One line, one metric, one week: "no more than
-- six hours of video", "earn at least an hour through learning". It is a
-- shared target to talk about on a Sunday, NOT an enforcement mechanism: the
-- meter and category_budgets do the enforcing, and nothing in this table ever
-- blocks anything. Missing a goal produces a conversation, not a punishment.
--
-- Everything is measured in MINUTES over a Monday-to-Sunday week, so the goal
-- lines up with bin/genkan-report and the /week digest. Metrics come straight
-- from figures the dashboard already shows, so a goal can never quietly mean
-- something different from the chart above it:
--
--   online   time_ledger.used_min          all metered time online
--   metered  category_usage, all metered   gaming + video + social
--   gaming   category_usage 'gaming'       the meter's gaming minutes
--   video    category_usage 'video'        the meter's video minutes
--   social   category_usage 'social'       the meter's social minutes
--   earned   time_events kind='earn'       quizzes plus approved chores
--   quiz     time_events reason 'quiz:%'   quiz minutes only
--   chore    time_events reason 'task:%'   approved chore minutes only
--
-- Parent bonuses (kind='grant') are never a goal metric: a gift is not
-- something a child earned, and a goal you can be handed is not a goal.
CREATE TABLE IF NOT EXISTS goals (
  id         serial PRIMARY KEY,
  child_id   int NOT NULL REFERENCES children(id) ON DELETE CASCADE,
  metric     text NOT NULL,
  direction  text NOT NULL DEFAULT 'at_most',   -- at_most | at_least
  target_min int NOT NULL,                      -- minutes per week
  active     boolean NOT NULL DEFAULT true,
  note       text,
  set_by     text,
  created_ts timestamptz NOT NULL DEFAULT now(),
  updated_ts timestamptz NOT NULL DEFAULT now(),
  UNIQUE (child_id, metric)
);

-- Guard the vocabulary in the database, not only in the app, so a stray write
-- cannot leave a goal that no view knows how to measure. Added separately and
-- guarded, because ALTER TABLE ADD CONSTRAINT has no IF NOT EXISTS.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goals_metric_ck') THEN
    ALTER TABLE goals ADD CONSTRAINT goals_metric_ck
      CHECK (metric IN ('online','metered','gaming','video','social','earned','quiz','chore'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goals_direction_ck') THEN
    ALTER TABLE goals ADD CONSTRAINT goals_direction_ck
      CHECK (direction IN ('at_most','at_least'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goals_target_ck') THEN
    ALTER TABLE goals ADD CONSTRAINT goals_target_ck
      CHECK (target_min > 0 AND target_min <= 10080);   -- a week has 10080 minutes
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS goals_child_idx ON goals (child_id) WHERE active;

-- The dashboard sets and clears goals as the limited kids_app role, the same
-- way it decides a chore claim. It is the only writer.
GRANT SELECT, INSERT, UPDATE, DELETE ON goals TO kids_app;
GRANT USAGE ON SEQUENCE goals_id_seq TO kids_app;

-- A goal a child suggests, from their own page (/me on the portal). It is a
-- question for a parent and nothing else: it grants nothing, changes no goal
-- and blocks nothing until a parent approves it on the dashboard, which then
-- writes the goal itself, as kids_app, exactly as if the parent had typed it.
-- The same pattern as a chore claim (earn_claims): the child asks, the parent
-- decides.
--
-- The portal may only INSERT the asking columns (config/db/grants.sql), so it
-- cannot write a status, a decision or a goal. `via` records how the child
-- was known when they asked: their own device, or a PIN on another device
-- (only possible where the household lets a PIN earn, portal_settings), so a
-- parent can see a suggestion a sibling might have typed with a borrowed PIN.
-- `note` is the child's own words and is shown escaped on both pages.
CREATE TABLE IF NOT EXISTS goal_proposals (
  id          serial PRIMARY KEY,
  child_id    int NOT NULL REFERENCES children(id) ON DELETE CASCADE,
  metric      text NOT NULL,
  direction   text NOT NULL,
  target_min  int NOT NULL,
  note        text,
  via         text NOT NULL DEFAULT 'device',
  status      text NOT NULL DEFAULT 'pending',
  decided_by  text,
  decided_ts  timestamptz,
  goal_id     int REFERENCES goals(id) ON DELETE SET NULL,
  ts          timestamptz NOT NULL DEFAULT now()
);
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_metric_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_metric_ck
      CHECK (metric IN ('online','metered','gaming','video','social','earned','quiz','chore'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_direction_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_direction_ck
      CHECK (direction IN ('at_most','at_least'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_target_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_target_ck
      CHECK (target_min > 0 AND target_min <= 10080);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_note_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_note_ck
      CHECK (note IS NULL OR length(note) <= 200);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_via_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_via_ck CHECK (via IN ('device','pin'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'goal_proposals_status_ck') THEN
    ALTER TABLE goal_proposals ADD CONSTRAINT goal_proposals_status_ck
      CHECK ((status = 'pending' AND decided_ts IS NULL AND goal_id IS NULL)
          OR (status IN ('approved','declined') AND decided_ts IS NOT NULL));
  END IF;
END $$;
-- One suggestion waiting per thing measured: asking twice for the same goal
-- while the first is still waiting is a nag, not a second question.
CREATE UNIQUE INDEX IF NOT EXISTS goal_proposals_pending_idx
  ON goal_proposals (child_id, metric) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS goal_proposals_child_idx ON goal_proposals (child_id, ts);

-- At most three suggestions a child a day, held by the database rather than
-- by the portal alone, so a second portal process, a retry or a bug in the
-- page cannot get past it. The advisory lock takes one child's suggestions
-- one at a time, so two sent together cannot both count two. SECURITY DEFINER
-- so the count does not depend on what the inserting role may read; it reads
-- one table and writes nothing.
CREATE OR REPLACE FUNCTION goal_proposals_cap() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('goal_proposals'), NEW.child_id);
  IF (SELECT count(*) FROM goal_proposals
       WHERE child_id = NEW.child_id AND ts >= date_trunc('day', now())) >= 3 THEN
    RAISE EXCEPTION 'goal_proposals_cap: three suggestions a day is the most'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION goal_proposals_cap() FROM PUBLIC;
DROP TRIGGER IF EXISTS goal_proposals_cap_trg ON goal_proposals;
CREATE TRIGGER goal_proposals_cap_trg BEFORE INSERT ON goal_proposals
  FOR EACH ROW EXECUTE FUNCTION goal_proposals_cap();

-- The dashboard reads suggestions and records its decision. It never inserts
-- one: a suggestion is a child's.
GRANT SELECT, UPDATE (status, decided_by, decided_ts, goal_id) ON goal_proposals TO kids_app;

-- Acknowledging an alert ("we talked about it") is the dashboard's other write
-- against a table it does not own, so the grant belongs with the schema rather
-- than with a hand-run command on one box.
GRANT SELECT, UPDATE (acknowledged) ON alerts TO kids_app;
