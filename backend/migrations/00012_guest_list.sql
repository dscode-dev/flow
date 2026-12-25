-- Guest list, event moments and team (ADR 0015). Everything belongs to
-- Participation; an Experience that uses none of it keeps the ADR 0011 behaviour.
-- +goose Up
CREATE TABLE participation.team (
 experience_id uuid NOT NULL REFERENCES experiences.experiences(id),
 user_id uuid NOT NULL REFERENCES identity.users(id),
 role text NOT NULL CHECK(role IN ('HOST','MANAGER','DOOR','VIEWER')),
 state text NOT NULL DEFAULT 'INVITED' CHECK(state IN ('INVITED','ACTIVE','DECLINED','REMOVED')),
 invited_by uuid NOT NULL REFERENCES identity.users(id),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(experience_id,user_id)
);
CREATE INDEX participation_team_user ON participation.team(user_id,experience_id) WHERE state IN ('INVITED','ACTIVE');

-- The main moment never copies schedule or place: they stay in the Experience.
CREATE TABLE participation.moments (
 id uuid PRIMARY KEY, experience_id uuid NOT NULL REFERENCES experiences.experiences(id),
 main boolean NOT NULL DEFAULT false,
 title text NOT NULL CHECK(char_length(btrim(title)) BETWEEN 1 AND 120),
 position integer NOT NULL DEFAULT 0 CHECK(position BETWEEN 0 AND 1000),
 starts_at timestamptz, ends_at timestamptz, timezone text CHECK(char_length(timezone) BETWEEN 1 AND 100),
 venue_name text NOT NULL DEFAULT '' CHECK(char_length(venue_name)<=160),
 address text NOT NULL DEFAULT '' CHECK(char_length(address)<=300),
 point geography(Point,4326),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(id,experience_id),
 CHECK(NOT main OR (starts_at IS NULL AND ends_at IS NULL AND timezone IS NULL AND point IS NULL AND venue_name='' AND address='')),
 CHECK(starts_at IS NULL OR timezone IS NOT NULL),
 CHECK(ends_at IS NULL OR (starts_at IS NOT NULL AND ends_at>starts_at))
);
CREATE UNIQUE INDEX participation_main_moment ON participation.moments(experience_id) WHERE main;
CREATE INDEX participation_moments_page ON participation.moments(experience_id,position,id);

CREATE TABLE participation.parties (
 id uuid PRIMARY KEY, experience_id uuid NOT NULL REFERENCES experiences.experiences(id),
 label text NOT NULL CHECK(char_length(btrim(label)) BETWEEN 1 AND 120),
 group_label text NOT NULL DEFAULT '' CHECK(char_length(group_label)<=60),
 seats integer NOT NULL CHECK(seats BETWEEN 1 AND 50),
 contact_phone text CHECK(contact_phone ~ '^[+][1-9][0-9]{7,14}$'),
 contact_email text CHECK(char_length(contact_email) BETWEEN 3 AND 254),
 respond_by timestamptz,
 link_version integer NOT NULL DEFAULT 1 CHECK(link_version>0),
 last_reply_at timestamptz,
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 created_by uuid NOT NULL REFERENCES identity.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(id,experience_id)
);
CREATE INDEX participation_parties_page ON participation.parties(experience_id,id);
-- Composite keys make it impossible to mix records from two Experiences.
CREATE TABLE participation.party_moments (
 party_id uuid NOT NULL, moment_id uuid NOT NULL, experience_id uuid NOT NULL,
 PRIMARY KEY(party_id,moment_id),
 FOREIGN KEY(party_id,experience_id) REFERENCES participation.parties(id,experience_id) ON DELETE CASCADE,
 FOREIGN KEY(moment_id,experience_id) REFERENCES participation.moments(id,experience_id) ON DELETE CASCADE
);
CREATE INDEX participation_party_moments_moment ON participation.party_moments(moment_id);
CREATE TABLE participation.guests (
 id uuid PRIMARY KEY, party_id uuid NOT NULL, experience_id uuid NOT NULL,
 name text NOT NULL CHECK(char_length(btrim(name)) BETWEEN 1 AND 120),
 age_group text NOT NULL DEFAULT 'ADULT' CHECK(age_group IN ('ADULT','CHILD')),
 added_by text NOT NULL CHECK(added_by IN ('TEAM','GUEST')),
 user_id uuid REFERENCES identity.users(id),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(id,party_id),
 FOREIGN KEY(party_id,experience_id) REFERENCES participation.parties(id,experience_id) ON DELETE CASCADE
);
CREATE INDEX participation_guests_party ON participation.guests(party_id,id);
CREATE INDEX participation_guests_experience ON participation.guests(experience_id,id);
CREATE UNIQUE INDEX participation_guests_user ON participation.guests(experience_id,user_id) WHERE user_id IS NOT NULL;
CREATE TABLE participation.replies (
 guest_id uuid NOT NULL, party_id uuid NOT NULL, moment_id uuid NOT NULL,
 answer text NOT NULL CHECK(answer IN ('GOING','MAYBE','DECLINED')),
 reconfirm boolean NOT NULL DEFAULT false,
 answered_by text NOT NULL CHECK(answered_by IN ('GUEST','TEAM')),
 answered_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(guest_id,moment_id),
 FOREIGN KEY(guest_id,party_id) REFERENCES participation.guests(id,party_id) ON DELETE CASCADE,
 FOREIGN KEY(party_id,moment_id) REFERENCES participation.party_moments(party_id,moment_id) ON DELETE CASCADE
);
CREATE INDEX participation_replies_moment ON participation.replies(moment_id,answer);
-- Subjects may have no account, so this trail is separate from participation.audit.
-- IDs, versions and states only: never names, contacts or answers' free text.
CREATE TABLE participation.list_audit (
 id uuid PRIMARY KEY, experience_id uuid NOT NULL, actor_kind text NOT NULL CHECK(actor_kind IN ('TEAM','GUEST')),
 actor_user_id uuid, resource_id uuid NOT NULL, action text NOT NULL, resource_version bigint NOT NULL,
 state text NOT NULL, request_id text NOT NULL, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX participation_list_audit_resource ON participation.list_audit(experience_id,created_at,id);
CREATE INDEX participation_list_audit_retention ON participation.list_audit(created_at,id);

CREATE TABLE experiences.changes (
 id uuid PRIMARY KEY, experience_id uuid NOT NULL REFERENCES experiences.experiences(id),
 actor_user_id uuid NOT NULL, version bigint NOT NULL,
 schedule_changed boolean NOT NULL, place_changed boolean NOT NULL, reconfirmation boolean NOT NULL,
 previous_starts_at timestamptz, previous_ends_at timestamptz, previous_timezone text, previous_venue_name text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(), UNIQUE(experience_id,version), CHECK(schedule_changed OR place_changed)
);
CREATE INDEX experiences_changes_retention ON experiences.changes(created_at);
-- PRIVATE may be announced before date and place exist. Discovery keeps every
-- requirement because Home, Radar and Explore depend on them.
ALTER TABLE experiences.experiences DROP CONSTRAINT experiences_check1;
ALTER TABLE experiences.experiences ADD CONSTRAINT experiences_publishable CHECK(published_at IS NULL OR
 (visibility='PRIVATE' AND char_length(btrim(title))>=3 AND (starts_at IS NULL)=(ends_at IS NULL) AND (starts_at IS NULL OR timezone IS NOT NULL)) OR
 (char_length(btrim(title))>=3 AND char_length(btrim(description))>=10 AND category_id IS NOT NULL AND starts_at IS NOT NULL AND ends_at IS NOT NULL AND timezone IS NOT NULL AND point IS NOT NULL AND char_length(btrim(venue_name))>=2));

-- The only definition of an occupied seat. A linked guest whose account is
-- already CONFIRMED is the same person and is never counted twice.
-- +goose StatementBegin
CREATE FUNCTION participation.occupied(eid uuid,except_user uuid,except_guest uuid) RETURNS bigint LANGUAGE sql STABLE AS $$
 SELECT (SELECT count(*) FROM participation.members m WHERE m.experience_id=eid AND m.state='CONFIRMED' AND m.user_id IS DISTINCT FROM except_user)
 +(SELECT count(*) FROM participation.moments mo JOIN participation.replies r ON r.moment_id=mo.id AND r.answer='GOING' JOIN participation.guests g ON g.id=r.guest_id
  WHERE mo.experience_id=eid AND mo.main AND g.id IS DISTINCT FROM except_guest
  AND (g.user_id IS NULL OR (g.user_id IS DISTINCT FROM except_user
   AND NOT EXISTS(SELECT FROM participation.members c WHERE c.experience_id=eid AND c.user_id=g.user_id AND c.state='CONFIRMED'))))
$$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.enforce_seats() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE maximum integer;
BEGIN
 IF NEW.state='CONFIRMED' THEN
  IF TG_OP='UPDATE' THEN
   IF OLD.state='CONFIRMED' THEN RETURN NEW; END IF;
  END IF;
  SELECT capacity INTO maximum FROM experiences.experiences WHERE id=NEW.experience_id FOR UPDATE;
  IF maximum IS NOT NULL AND participation.occupied(NEW.experience_id,NEW.user_id,NULL)>=maximum THEN
   RAISE EXCEPTION 'capacity exceeded' USING ERRCODE='23514', CONSTRAINT='participation_capacity';
  END IF;
 END IF;
 RETURN NEW;
END $$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE FUNCTION participation.enforce_reply_seats() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE maximum integer; eid uuid; linked uuid;
BEGIN
 IF NEW.answer='GOING' THEN
  IF TG_OP='UPDATE' THEN
   IF OLD.answer='GOING' THEN RETURN NEW; END IF;
  END IF;
  SELECT experience_id INTO eid FROM participation.moments WHERE id=NEW.moment_id AND main;
  IF eid IS NULL THEN RETURN NEW; END IF;
  SELECT capacity INTO maximum FROM experiences.experiences WHERE id=eid FOR UPDATE;
  SELECT user_id INTO linked FROM participation.guests WHERE id=NEW.guest_id;
  IF maximum IS NOT NULL AND participation.occupied(eid,linked,NEW.guest_id)>=maximum THEN
   RAISE EXCEPTION 'capacity exceeded' USING ERRCODE='23514', CONSTRAINT='participation_capacity';
  END IF;
 END IF;
 RETURN NEW;
END $$;
-- +goose StatementEnd
CREATE TRIGGER participation_reply_seats BEFORE INSERT OR UPDATE OF answer ON participation.replies FOR EACH ROW EXECUTE FUNCTION participation.enforce_reply_seats();
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.enforce_capacity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.capacity IS NOT NULL AND NEW.capacity IS DISTINCT FROM OLD.capacity AND NEW.capacity<participation.occupied(NEW.id,NULL,NULL) THEN
  RAISE EXCEPTION 'capacity below confirmations' USING ERRCODE='23514', CONSTRAINT='participation_capacity';
 END IF;
 RETURN NEW;
END $$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE FUNCTION participation.team_role(eid uuid,viewer uuid) RETURNS text LANGUAGE sql STABLE AS $$
 SELECT CASE WHEN e.creator_user_id=viewer THEN 'OWNER' ELSE
  COALESCE((SELECT t.role FROM participation.team t WHERE t.experience_id=e.id AND t.user_id=viewer AND t.state='ACTIVE'
   AND NOT EXISTS(SELECT FROM participation.members b WHERE b.experience_id=e.id AND b.user_id=viewer AND b.blocked)),'') END
 FROM experiences.experiences e WHERE e.id=eid
$$;
-- +goose StatementEnd
-- Team reads drafts to plan together. A person linked to the guest list keeps the
-- reading right that the invitation link already gives.
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.can_access(eid uuid, viewer uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT EXISTS(SELECT FROM experiences.experiences e JOIN identity.users creator ON creator.id=e.creator_user_id AND creator.status='active'
 WHERE e.id=eid AND (e.creator_user_id=viewer OR
  (e.moderation_status='VISIBLE'
   AND NOT EXISTS(SELECT FROM participation.members b WHERE b.experience_id=e.id AND b.user_id=viewer AND b.blocked)
   AND (EXISTS(SELECT FROM participation.team t WHERE t.experience_id=e.id AND t.user_id=viewer AND t.state IN ('INVITED','ACTIVE'))
    OR (e.published_at IS NOT NULL AND (e.visibility<>'PRIVATE'
     OR EXISTS(SELECT FROM participation.members m WHERE m.experience_id=e.id AND m.user_id=viewer AND m.state='CONFIRMED')
     OR (EXISTS(SELECT FROM participation.guests g WHERE g.experience_id=e.id AND g.user_id=viewer)
      AND NOT EXISTS(SELECT FROM participation.members m WHERE m.experience_id=e.id AND m.user_id=viewer AND m.state='REMOVED'))
     OR EXISTS(SELECT FROM participation.invitations i WHERE i.experience_id=e.id AND i.invitee_user_id=viewer AND i.state='PENDING' AND i.expires_at>now())))))))
$$;
-- +goose StatementEnd
-- An event without a date has not ended: its space stays writable.
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION event_space.can_write(eid uuid,viewer uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT event_space.can_read(eid,viewer) AND EXISTS(SELECT FROM experiences.experiences e WHERE e.id=eid AND e.status='PUBLISHED' AND (e.ends_at IS NULL OR e.ends_at>now())
 AND NOT EXISTS(SELECT FROM event_space.settings s WHERE s.experience_id=e.id AND s.paused)
 AND NOT EXISTS(SELECT FROM event_space.restrictions r WHERE r.experience_id=e.id AND r.user_id=viewer AND r.restricted))
$$;
-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION event_space.can_write(eid uuid,viewer uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT event_space.can_read(eid,viewer) AND EXISTS(SELECT FROM experiences.experiences e WHERE e.id=eid AND e.status='PUBLISHED' AND e.ends_at>now()
 AND NOT EXISTS(SELECT FROM event_space.settings s WHERE s.experience_id=e.id AND s.paused)
 AND NOT EXISTS(SELECT FROM event_space.restrictions r WHERE r.experience_id=e.id AND r.user_id=viewer AND r.restricted))
$$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.can_access(eid uuid, viewer uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT EXISTS(SELECT FROM experiences.experiences e JOIN identity.users creator ON creator.id=e.creator_user_id AND creator.status='active'
 WHERE e.id=eid AND (e.creator_user_id=viewer OR
  (e.published_at IS NOT NULL AND e.moderation_status='VISIBLE'
   AND NOT EXISTS(SELECT FROM participation.members b WHERE b.experience_id=e.id AND b.user_id=viewer AND b.blocked)
   AND (e.visibility<>'PRIVATE'
    OR EXISTS(SELECT FROM participation.members m WHERE m.experience_id=e.id AND m.user_id=viewer AND m.state='CONFIRMED')
    OR EXISTS(SELECT FROM participation.invitations i WHERE i.experience_id=e.id AND i.invitee_user_id=viewer AND i.state='PENDING' AND i.expires_at>now())))))
$$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.enforce_capacity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.capacity IS NOT NULL AND NEW.capacity IS DISTINCT FROM OLD.capacity AND
  NEW.capacity<(SELECT count(*) FROM participation.members WHERE experience_id=NEW.id AND state='CONFIRMED') THEN
  RAISE EXCEPTION 'capacity below confirmations' USING ERRCODE='23514', CONSTRAINT='participation_capacity';
 END IF;
 RETURN NEW;
END $$;
-- +goose StatementEnd
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION participation.enforce_seats() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE maximum integer; occupied bigint;
BEGIN
 IF NEW.state='CONFIRMED' THEN
  IF TG_OP='UPDATE' THEN
   IF OLD.state='CONFIRMED' THEN RETURN NEW; END IF;
  END IF;
  SELECT capacity INTO maximum FROM experiences.experiences WHERE id=NEW.experience_id FOR UPDATE;
  SELECT count(*) INTO occupied FROM participation.members WHERE experience_id=NEW.experience_id AND state='CONFIRMED' AND id<>NEW.id;
  IF maximum IS NOT NULL AND occupied>=maximum THEN
   RAISE EXCEPTION 'capacity exceeded' USING ERRCODE='23514', CONSTRAINT='participation_capacity';
  END IF;
 END IF;
 RETURN NEW;
END $$;
-- +goose StatementEnd
DROP FUNCTION participation.team_role(uuid,uuid);
DROP TABLE participation.replies;
DROP FUNCTION participation.enforce_reply_seats();
DROP FUNCTION participation.occupied(uuid,uuid,uuid);
DROP TABLE participation.guests;
DROP TABLE participation.party_moments;
DROP TABLE participation.parties;
DROP TABLE participation.moments;
DROP TABLE participation.team;
DROP TABLE participation.list_audit;
DROP TABLE experiences.changes;
ALTER TABLE experiences.experiences DROP CONSTRAINT experiences_publishable;
-- NOT VALID: undated PRIVATE rows published meanwhile are preserved, not rewritten.
ALTER TABLE experiences.experiences ADD CONSTRAINT experiences_check1 CHECK(published_at IS NULL OR (char_length(btrim(title))>=3 AND char_length(btrim(description))>=10 AND category_id IS NOT NULL AND starts_at IS NOT NULL AND ends_at IS NOT NULL AND timezone IS NOT NULL AND point IS NOT NULL AND char_length(btrim(venue_name))>=2)) NOT VALID;
