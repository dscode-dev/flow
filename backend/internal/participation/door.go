package participation

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"flow.local/backend/internal/identity"
	"flow.local/backend/internal/platform/database/dbgen"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

// The team marks who it sees, so the window only prevents marks on the wrong
// day. It does not depend on the shorter window of the participant's own code.
const (
	doorLead  = 3 * time.Hour
	doorGrace = 6 * time.Hour
	// A line of guests needs more writes per minute than any other screen.
	doorRateFactor = 4
)

func canWorkDoor(role string) bool { return canManageList(role) || role == roleDoor }

type DoorCompanion struct {
	Name     string `json:"name"`
	AgeGroup string `json:"age_group,omitempty"`
}

// ArrivalInput is one entry of the door: people of one invitation, or one
// confirmed account that is not on the list.
type ArrivalInput struct {
	MomentID   string          `json:"moment_id,omitempty"`
	PartyID    string          `json:"party_id,omitempty"`
	GuestIDs   []string        `json:"guest_ids,omitempty"`
	Companions []DoorCompanion `json:"companions,omitempty"`
	UserID     string          `json:"user_id,omitempty"`
}
type ArrivalUndo struct {
	MomentID string `json:"moment_id,omitempty"`
	GuestID  string `json:"guest_id,omitempty"`
	UserID   string `json:"user_id,omitempty"`
}

// DoorMoment has no ID when the event never used a guest list.
type DoorMoment struct {
	MomentID *string    `json:"moment_id"`
	Title    string     `json:"title"`
	Main     bool       `json:"main"`
	StartsAt *time.Time `json:"starts_at"`
	Timezone *string    `json:"timezone"`
	Open     bool       `json:"open"`
	OpensAt  *time.Time `json:"opens_at"`
	ClosesAt *time.Time `json:"closes_at"`
	Invited  int64      `json:"invited"`
	Expected int64      `json:"expected"`
	Arrived  int64      `json:"arrived"`
	Waiting  int64      `json:"waiting"`
}

func (in *ArrivalInput) normalize() error {
	if in.MomentID != "" && !id(in.MomentID).Valid || (in.PartyID == "") == (in.UserID == "") {
		return ErrInvalid
	}
	if in.UserID != "" {
		if !id(in.UserID).Valid || len(in.GuestIDs)+len(in.Companions) > 0 {
			return ErrInvalid
		}
		in.UserID = str(id(in.UserID))
		return nil
	}
	if n := len(in.GuestIDs) + len(in.Companions); !id(in.PartyID).Valid || n < 1 || n > maxSeats {
		return ErrInvalid
	}
	seen := map[string]bool{}
	for i, g := range in.GuestIDs {
		if !id(g).Valid {
			return ErrInvalid
		}
		g = str(id(g))
		if seen[g] {
			return ErrInvalid
		}
		seen[g], in.GuestIDs[i] = true, g
	}
	for i := range in.Companions {
		c := &in.Companions[i]
		var err error
		if c.Name, err = line(c.Name, 1, 120); err != nil {
			return err
		}
		if c.AgeGroup, err = ageGroup(c.AgeGroup); err != nil {
			return err
		}
	}
	return nil
}

// doorHours is nil while the event has no date.
func (s state) doorHours(m Moment) (opens, closes *time.Time) {
	start, end := m.StartsAt, m.EndsAt
	if start == nil {
		start, end = s.e.StartsAt, s.e.EndsAt
	} else if end == nil {
		end = s.e.EndsAt
	}
	if start == nil {
		return nil, nil
	}
	a, b := start.Add(-doorLead), start.Add(12*time.Hour)
	if end != nil && end.After(*start) {
		b = *end
	}
	b = b.Add(doorGrace)
	return &a, &b
}

// doorOpen outlives the end of the event: parties run late and marks are fixed
// after the last guest.
func (s state) doorOpen(m Moment) bool {
	opens, closes := s.doorHours(m)
	return opens != nil && s.e.Status == "PUBLISHED" && s.moderation == "VISIBLE" && s.creatorActive && !s.now.Before(*opens) && s.now.Before(*closes)
}

// doorMoment resolves the part of the event being received. An event without a
// list has only its accounts, represented by a main moment without ID.
func doorMoment(ctx context.Context, q *dbgen.Queries, c state, mid string) (Moment, error) {
	all, err := moments(ctx, q, c.e.ID, pgtype.UUID{})
	if err != nil {
		return Moment{}, err
	}
	if mid != "" {
		m, ok := findMoment(all, str(id(mid)))
		if !ok {
			return m, identity.ErrNotFound
		}
		return m, nil
	}
	if len(all) > 0 {
		return all[0], nil
	}
	return Moment{Main: true, MomentInput: MomentInput{Title: defaultMainTitle, StartsAt: c.e.StartsAt, EndsAt: c.e.EndsAt, Timezone: c.e.Timezone}}, nil
}
func doorEntry(ctx context.Context, q *dbgen.Queries, eid string, m Moment, entry string) (map[string]any, error) {
	rows, err := q.ListDoor(ctx, dbgen.ListDoorParams{MomentID: id(m.ID), ExperienceID: id(eid), Accounts: m.Main, OnlyID: id(entry), AfterID: id("00000000-0000-0000-0000-000000000000"), PageLimit: 1})
	if err != nil {
		return nil, err
	}
	if len(rows) == 0 {
		return nil, identity.ErrNotFound
	}
	var out map[string]any
	if err = json.Unmarshal(rows[0], &out); err != nil {
		return nil, err
	}
	delete(out, "sort_key")
	return out, nil
}

func (s *Service) Door(ctx context.Context, a *identity.Session, eid, mid, status, search, raw string, limit int) (json.RawMessage, error) {
	if status != "" && status != "WAITING" && status != "ARRIVED" || mid != "" && !id(mid).Valid || limit < 1 || limit > 50 {
		return nil, ErrInvalid
	}
	search, err := line(search, 0, 60)
	if err != nil {
		return nil, err
	}
	if a == nil {
		return nil, identity.ErrUnauthorized
	}
	scope, _ := json.Marshal([]any{a.UserID, eid, "door", mid, status, search, limit})
	cur, err := s.cursor(raw, string(scope))
	if err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, "", "door", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		m, err := doorMoment(ctx, q, c, mid)
		if err != nil {
			return nil, err
		}
		rows, err := q.ListDoor(ctx, dbgen.ListDoorParams{MomentID: id(m.ID), ExperienceID: id(eid), Accounts: m.Main, StatusFilter: status, Search: search, AfterKey: cur.Key, AfterID: id(cur.ID), PageLimit: int32(limit + 1)})
		if err != nil {
			return nil, err
		}
		return s.page(rows, limit, cur, "id", c.now)
	})
}
func (s *Service) DoorSummary(ctx context.Context, a *identity.Session, eid string) (json.RawMessage, error) {
	return s.runAs(ctx, a, eid, "", "door.summary", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, c state, role string) (any, error) {
		all, err := moments(ctx, q, eid, pgtype.UUID{})
		if err != nil {
			return nil, err
		}
		if len(all) == 0 {
			m, err := doorMoment(ctx, q, c, "")
			if err != nil {
				return nil, err
			}
			all = []Moment{m}
		}
		rows, err := q.DoorTotals(ctx, id(eid))
		if err != nil {
			return nil, err
		}
		accounts, err := q.DoorAccountTotals(ctx, id(eid))
		if err != nil {
			return nil, err
		}
		out := make([]DoorMoment, 0, len(all))
		for _, m := range all {
			d := DoorMoment{Title: m.Title, Main: m.Main, StartsAt: m.StartsAt, Timezone: m.Timezone, Open: c.doorOpen(m)}
			d.OpensAt, d.ClosesAt = c.doorHours(m)
			if m.ID != "" {
				v := m.ID
				d.MomentID = &v
			}
			for _, r := range rows {
				if r.ID == id(m.ID) {
					d.Invited, d.Expected, d.Arrived, d.Waiting = r.Invited, r.Expected, r.Arrived, r.Waiting
				}
			}
			if m.Main {
				d.Invited += accounts.Expected
				d.Expected += accounts.Expected
				d.Arrived += accounts.Arrived
				d.Waiting += accounts.Expected - accounts.Arrived
			}
			out = append(out, d)
		}
		return map[string]any{"role": role, "can_mark": canWorkDoor(role), "can_edit": canManageList(role) && c.plannable(), "moments": out, "as_of": c.now}, nil
	})
}

// recordPresence is the presence of an account at the main moment, whether it was
// proved by code or seen by the team.
func (s *Service) recordPresence(ctx context.Context, q *dbgen.Queries, eid, actor, user string) (dbgen.ParticipationCheckin, error) {
	ci, err := q.SaveParticipationCheckin(ctx, dbgen.SaveParticipationCheckinParams{ID: newID(), ExperienceID: id(eid), UserID: id(user), CheckedBy: id(actor)})
	if err != nil {
		return ci, err
	}
	if err = q.ArriveLinkedGuest(ctx, dbgen.ArriveLinkedGuestParams{ExperienceID: id(eid), UserID: id(user)}); err != nil {
		return ci, err
	}
	return ci, emit(ctx, q, eid, actor, user, "checkin.completed", ci.Version, str(ci.ID), "CHECKED_IN", map[string]any{})
}

// seePerson records an account that is present. False means it already was.
func (s *Service) seePerson(ctx context.Context, q *dbgen.Queries, eid, actor, user string) (bool, error) {
	prior, err := q.GetParticipationCheckin(ctx, dbgen.GetParticipationCheckinParams{ExperienceID: id(eid), UserID: id(user)})
	if err == nil && !prior.RevokedAt.Valid {
		return false, nil
	}
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return false, err
	}
	_, err = s.recordPresence(ctx, q, eid, actor, user)
	return err == nil, err
}

// Arrive is a fact seen by the team. It never changes an answer, never takes a
// seat from the capacity and repeating it keeps the first time.
func (s *Service) Arrive(ctx context.Context, a *identity.Session, eid, key string, in ArrivalInput, request string) (json.RawMessage, error) {
	if err := in.normalize(); err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, key, "door.arrive", request, in, true, canWorkDoor, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		m, err := doorMoment(ctx, q, c, in.MomentID)
		if err != nil {
			return nil, err
		}
		if !c.doorOpen(m) {
			return nil, ErrCheckin
		}
		already := []string{}
		if in.UserID != "" {
			if !m.Main {
				return nil, ErrInvalid
			}
			account, err := member(ctx, q, eid, in.UserID)
			if err != nil {
				return nil, err
			}
			if account.State != "CONFIRMED" || account.Blocked {
				return nil, identity.ErrNotFound
			}
			first, err := s.seePerson(ctx, q, eid, a.UserID, in.UserID)
			if err != nil {
				return nil, err
			}
			if !first {
				already = append(already, in.UserID)
			}
			entry, err := doorEntry(ctx, q, eid, m, in.UserID)
			return map[string]any{"entry": entry, "already": already}, err
		}
		p, err := findParty(ctx, q, eid, in.PartyID)
		if err != nil {
			return nil, err
		}
		covered, err := moments(ctx, q, eid, p.ID)
		if err != nil {
			return nil, err
		}
		if _, ok := findMoment(covered, m.ID); !ok {
			return nil, identity.ErrNotFound
		}
		guests, err := q.ListPartyGuests(ctx, p.ID)
		if err != nil {
			return nil, err
		}
		if len(guests)+len(in.Companions) > int(p.Seats) {
			return nil, ErrSeats
		}
		byID := map[string]dbgen.ParticipationGuest{}
		for _, g := range guests {
			byID[str(g.ID)] = g
		}
		present := make([]dbgen.ParticipationGuest, 0, len(in.GuestIDs)+len(in.Companions))
		for _, gid := range in.GuestIDs {
			g, ok := byID[gid]
			if !ok {
				return nil, identity.ErrNotFound
			}
			present = append(present, g)
		}
		if len(in.Companions) > 0 {
			if err = guestLimit(ctx, q, eid, len(in.Companions)); err != nil {
				return nil, err
			}
			for _, v := range in.Companions {
				g, err := q.InsertGuest(ctx, dbgen.InsertGuestParams{ID: newID(), PartyID: p.ID, ExperienceID: id(eid), Name: v.Name, AgeGroup: v.AgeGroup, AddedBy: "TEAM"})
				if err != nil {
					return nil, err
				}
				present = append(present, g)
			}
			// Whoever is editing this invitation must see the new names first.
			if p, err = q.BumpParty(ctx, p.ID); err != nil {
				return nil, err
			}
			if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.party_updated", str(p.ID), p.Version, "ACTIVE"); err != nil {
				return nil, err
			}
		}
		for _, g := range present {
			account := dbgen.ParticipationMember{}
			if g.UserID.Valid {
				if account, err = member(ctx, q, eid, str(g.UserID)); err != nil {
					return nil, err
				}
				if account.Blocked {
					return nil, ErrState
				}
			}
			n, err := q.SaveArrival(ctx, dbgen.SaveArrivalParams{GuestID: g.ID, PartyID: p.ID, MomentID: id(m.ID), RecordedBy: id(a.UserID)})
			if err != nil {
				return nil, err
			}
			if n == 0 {
				already = append(already, str(g.ID))
				continue
			}
			if m.Main && account.State == "CONFIRMED" {
				if _, err = s.seePerson(ctx, q, eid, a.UserID, str(g.UserID)); err != nil {
					return nil, err
				}
			}
			if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.arrived", str(g.ID), g.Version, "ARRIVED"); err != nil {
				return nil, err
			}
		}
		entry, err := doorEntry(ctx, q, eid, m, str(p.ID))
		return map[string]any{"entry": entry, "already": already}, err
	})
}

// UndoArrival fixes a mark made by mistake. Without a mark it changes nothing.
func (s *Service) UndoArrival(ctx context.Context, a *identity.Session, eid, key string, in ArrivalUndo, request string) (json.RawMessage, error) {
	person := in.GuestID + in.UserID
	if in.MomentID != "" && !id(in.MomentID).Valid || in.GuestID != "" && in.UserID != "" || !id(person).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "door.undo", request, in, true, canWorkDoor, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		m, err := doorMoment(ctx, q, c, in.MomentID)
		if err != nil {
			return nil, err
		}
		if !c.doorOpen(m) {
			return nil, ErrCheckin
		}
		user, entry := id(in.UserID), id(in.UserID)
		if in.GuestID != "" {
			g, err := q.GetGuest(ctx, id(in.GuestID))
			if errors.Is(err, pgx.ErrNoRows) || err == nil && str(g.ExperienceID) != eid {
				return nil, identity.ErrNotFound
			}
			if err != nil {
				return nil, err
			}
			user, entry = g.UserID, g.PartyID
			n, err := q.DeleteArrival(ctx, dbgen.DeleteArrivalParams{GuestID: g.ID, MomentID: id(m.ID)})
			if err != nil {
				return nil, err
			}
			if n > 0 {
				if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.arrival_undone", str(g.ID), g.Version, "ACTIVE"); err != nil {
					return nil, err
				}
			}
		}
		if user.Valid && m.Main {
			if err = s.revokePresence(ctx, q, c, a.UserID, str(user)); err != nil {
				return nil, err
			}
		}
		out, err := doorEntry(ctx, q, eid, m, str(entry))
		return map[string]any{"entry": out, "already": []string{}}, err
	})
}
