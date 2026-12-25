-- Arrivals of people on the guest list, with or without an account (ADR 0016).
-- Accounts outside the list keep participation.checkins only.
-- +goose Up
CREATE TABLE participation.arrivals (
 guest_id uuid NOT NULL, party_id uuid NOT NULL, moment_id uuid NOT NULL,
 arrived_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 recorded_by uuid NOT NULL REFERENCES identity.users(id),
 PRIMARY KEY(guest_id,moment_id),
 FOREIGN KEY(guest_id,party_id) REFERENCES participation.guests(id,party_id) ON DELETE CASCADE,
 FOREIGN KEY(party_id,moment_id) REFERENCES participation.party_moments(party_id,moment_id) ON DELETE CASCADE
);
CREATE INDEX participation_arrivals_moment ON participation.arrivals(moment_id);
-- Presence already confirmed by code stays visible at the door.
INSERT INTO participation.arrivals(guest_id,party_id,moment_id,arrived_at,recorded_by)
SELECT g.id,g.party_id,m.id,c.checked_at,c.checked_by FROM participation.checkins c
JOIN participation.guests g ON g.experience_id=c.experience_id AND g.user_id=c.user_id
JOIN participation.moments m ON m.experience_id=c.experience_id AND m.main
JOIN participation.party_moments pm ON pm.party_id=g.party_id AND pm.moment_id=m.id
WHERE c.revoked_at IS NULL;

-- +goose Down
DROP TABLE participation.arrivals;
