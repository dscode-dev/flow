package participation

import (
	"context"
	"encoding/json"
	"errors"
	"net/mail"
	"slices"
	"strings"
	"time"

	"flow.local/backend/internal/identity"
	"flow.local/backend/internal/platform/database/dbgen"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/nyaruka/phonenumbers"
)

const (
	maxGuests = 5000
	maxSeats  = 50
	maxNames  = 100
)

type GuestInput struct {
	ID       string `json:"id,omitempty"`
	Name     string `json:"name"`
	AgeGroup string `json:"age_group,omitempty"`
}

// PartyInput is a full replacement on update. Only one name is required: label,
// seats and moments have defaults so a simple list needs nothing else.
type PartyInput struct {
	Label        string       `json:"label,omitempty"`
	GroupLabel   string       `json:"group_label,omitempty"`
	Seats        int32        `json:"seats,omitempty"`
	ContactPhone *string      `json:"contact_phone"`
	ContactEmail *string      `json:"contact_email"`
	RespondBy    *time.Time   `json:"respond_by"`
	MomentIDs    []string     `json:"moment_ids,omitempty"`
	Guests       []GuestInput `json:"guests"`
}

// NamesInput adds simple invitations, one per name, without contact or companions.
type NamesInput struct {
	Names      []string `json:"names"`
	GroupLabel string   `json:"group_label,omitempty"`
	MomentIDs  []string `json:"moment_ids,omitempty"`
}
type AnswerInput struct {
	MomentID string `json:"moment_id"`
	Answer   string `json:"answer"`
}
type GuestReply struct {
	ID      string        `json:"id"`
	Name    *string       `json:"name,omitempty"`
	Answers []AnswerInput `json:"answers"`
}
type CompanionInput struct {
	Name     string        `json:"name"`
	AgeGroup string        `json:"age_group,omitempty"`
	Answers  []AnswerInput `json:"answers"`
}
type ReplyInput struct {
	Guests     []GuestReply     `json:"guests,omitempty"`
	Companions []CompanionInput `json:"companions,omitempty"`
}

func ageGroup(v string) (string, error) {
	switch v {
	case "":
		return "ADULT", nil
	case "ADULT", "CHILD":
		return v, nil
	}
	return "", ErrInvalid
}
func (in *PartyInput) normalize() error {
	var err error
	if len(in.Guests) < 1 || len(in.Guests) > maxSeats || len(in.MomentIDs) > maxMoments {
		return ErrInvalid
	}
	seen := map[string]bool{}
	for i := range in.Guests {
		g := &in.Guests[i]
		if g.Name, err = line(g.Name, 1, 120); err != nil {
			return err
		}
		if g.AgeGroup, err = ageGroup(g.AgeGroup); err != nil {
			return err
		}
		if g.ID != "" {
			if !id(g.ID).Valid || seen[g.ID] {
				return ErrInvalid
			}
			g.ID = str(id(g.ID))
			seen[g.ID] = true
		}
	}
	if in.Label == "" {
		in.Label = in.Guests[0].Name
	}
	if in.Label, err = line(in.Label, 1, 120); err != nil {
		return err
	}
	if in.GroupLabel, err = line(in.GroupLabel, 0, 60); err != nil {
		return err
	}
	if in.Seats == 0 {
		in.Seats = int32(len(in.Guests))
	}
	if in.Seats < 1 || in.Seats > maxSeats {
		return ErrInvalid
	}
	if int(in.Seats) < len(in.Guests) {
		return ErrSeats
	}
	if in.ContactPhone != nil {
		// Contacts are typed by the team; a number without country is Brazilian.
		n, err := phonenumbers.Parse(*in.ContactPhone, "BR")
		if len(*in.ContactPhone) > 40 || err != nil || !phonenumbers.IsValidNumber(n) {
			return ErrInvalid
		}
		v := phonenumbers.Format(n, phonenumbers.E164)
		in.ContactPhone = &v
	}
	if in.ContactEmail != nil {
		v := strings.TrimSpace(*in.ContactEmail)
		m, err := mail.ParseAddress(v)
		if err != nil || m.Address != v || len(v) > 254 {
			return ErrInvalid
		}
		in.ContactEmail = &v
	}
	if err = utc(in.RespondBy); err != nil {
		return err
	}
	for i, m := range in.MomentIDs {
		if !id(m).Valid {
			return ErrInvalid
		}
		in.MomentIDs[i] = str(id(m))
	}
	slices.Sort(in.MomentIDs)
	in.MomentIDs = slices.Compact(in.MomentIDs)
	return nil
}
func (in *ReplyInput) normalize() error {
	if len(in.Guests)+len(in.Companions) < 1 || len(in.Guests) > maxSeats || len(in.Companions) > maxSeats {
		return ErrInvalid
	}
	answers := func(all []AnswerInput) error {
		seen := map[string]bool{}
		for i := range all {
			if !id(all[i].MomentID).Valid {
				return ErrInvalid
			}
			all[i].MomentID = str(id(all[i].MomentID))
			if seen[all[i].MomentID] || all[i].Answer != "GOING" && all[i].Answer != "MAYBE" && all[i].Answer != "DECLINED" {
				return ErrInvalid
			}
			seen[all[i].MomentID] = true
		}
		return nil
	}
	seen := map[string]bool{}
	for i := range in.Guests {
		g := &in.Guests[i]
		if !id(g.ID).Valid {
			return ErrInvalid
		}
		g.ID = str(id(g.ID))
		if seen[g.ID] || len(g.Answers) == 0 && g.Name == nil {
			return ErrInvalid
		}
		seen[g.ID] = true
		if g.Name != nil {
			v, err := line(*g.Name, 1, 120)
			if err != nil {
				return err
			}
			g.Name = &v
		}
		if err := answers(g.Answers); err != nil {
			return err
		}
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
		if len(c.Answers) == 0 {
			return ErrInvalid
		}
		if err = answers(c.Answers); err != nil {
			return err
		}
	}
	return nil
}
func partyResult(ctx context.Context, q *dbgen.Queries, eid string, party pgtype.UUID, contacts bool) (json.RawMessage, error) {
	rows, err := q.ListParties(ctx, dbgen.ListPartiesParams{Contacts: contacts, ExperienceID: id(eid), AfterID: id("00000000-0000-0000-0000-000000000000"), OnlyID: party, PageLimit: 1})
	if err != nil {
		return nil, err
	}
	if len(rows) == 0 {
		return nil, identity.ErrNotFound
	}
	return rows[0], nil
}

// findParty never reveals that an ID belongs to another Experience.
func findParty(ctx context.Context, q *dbgen.Queries, eid, pid string) (dbgen.ParticipationParty, error) {
	p, err := q.GetParty(ctx, id(pid))
	if errors.Is(err, pgx.ErrNoRows) || err == nil && str(p.ExperienceID) != eid {
		return p, identity.ErrNotFound
	}
	return p, err
}

// partyMoments resolves which moments an invitation covers. Omitted means the main one.
func partyMoments(all []Moment, wanted []string) ([]pgtype.UUID, error) {
	if len(wanted) == 0 {
		return []pgtype.UUID{id(all[0].ID)}, nil
	}
	out := make([]pgtype.UUID, 0, len(wanted))
	for _, m := range wanted {
		if _, ok := findMoment(all, m); !ok {
			return nil, ErrInvalid
		}
		out = append(out, id(m))
	}
	return out, nil
}
func (s *Service) AddParty(ctx context.Context, a *identity.Session, eid, key string, in PartyInput, request string) (json.RawMessage, error) {
	if err := in.normalize(); err != nil {
		return nil, err
	}
	for _, g := range in.Guests {
		if g.ID != "" {
			return nil, ErrInvalid
		}
	}
	return s.runAs(ctx, a, eid, key, "party.create", request, in, true, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		if !c.plannable() {
			return nil, ErrState
		}
		if in.RespondBy != nil && !in.RespondBy.After(c.now) {
			return nil, ErrInvalid
		}
		all, err := planned(ctx, q, eid)
		if err != nil {
			return nil, err
		}
		covered, err := partyMoments(all, in.MomentIDs)
		if err != nil {
			return nil, err
		}
		if err = guestLimit(ctx, q, eid, len(in.Guests)); err != nil {
			return nil, err
		}
		party, err := insertParty(ctx, q, eid, a.UserID, in, covered)
		if err != nil {
			return nil, err
		}
		return partyResult(ctx, q, eid, party, true)
	})
}
func insertParty(ctx context.Context, q *dbgen.Queries, eid, actor string, in PartyInput, covered []pgtype.UUID) (pgtype.UUID, error) {
	p, err := q.InsertParty(ctx, dbgen.InsertPartyParams{ID: newID(), ExperienceID: id(eid), Label: in.Label, GroupLabel: in.GroupLabel, Seats: in.Seats, ContactPhone: text(in.ContactPhone), ContactEmail: text(in.ContactEmail), RespondBy: instant(in.RespondBy), CreatedBy: id(actor)})
	if err != nil {
		return p.ID, err
	}
	for _, m := range covered {
		if err = q.AddPartyMoment(ctx, dbgen.AddPartyMomentParams{PartyID: p.ID, MomentID: m, ExperienceID: id(eid)}); err != nil {
			return p.ID, err
		}
	}
	for _, g := range in.Guests {
		if _, err = q.InsertGuest(ctx, dbgen.InsertGuestParams{ID: newID(), PartyID: p.ID, ExperienceID: id(eid), Name: g.Name, AgeGroup: g.AgeGroup, AddedBy: "TEAM"}); err != nil {
			return p.ID, err
		}
	}
	return p.ID, emitList(ctx, q, eid, "TEAM", actor, "guest_list.party_created", str(p.ID), p.Version, "ACTIVE")
}

// AddNames creates one invitation per name, all or nothing: a pasted list costs
// one write instead of exhausting the per-minute limit.
func (s *Service) AddNames(ctx context.Context, a *identity.Session, eid, key string, in NamesInput, request string) (json.RawMessage, error) {
	if len(in.Names) < 1 || len(in.Names) > maxNames {
		return nil, ErrInvalid
	}
	all := make([]PartyInput, 0, len(in.Names))
	for _, name := range in.Names {
		p := PartyInput{GroupLabel: in.GroupLabel, MomentIDs: slices.Clone(in.MomentIDs), Guests: []GuestInput{{Name: name}}}
		if err := p.normalize(); err != nil {
			return nil, err
		}
		all = append(all, p)
	}
	return s.runAs(ctx, a, eid, key, "party.create_names", request, all, true, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		if !c.plannable() {
			return nil, ErrState
		}
		existing, err := planned(ctx, q, eid)
		if err != nil {
			return nil, err
		}
		covered, err := partyMoments(existing, all[0].MomentIDs)
		if err != nil {
			return nil, err
		}
		if err = guestLimit(ctx, q, eid, len(all)); err != nil {
			return nil, err
		}
		for _, p := range all {
			if _, err = insertParty(ctx, q, eid, a.UserID, p, covered); err != nil {
				return nil, err
			}
		}
		return map[string]any{"created": len(all)}, nil
	})
}
func guestLimit(ctx context.Context, q *dbgen.Queries, eid string, adding int) error {
	n, err := q.CountExperienceGuests(ctx, id(eid))
	if err == nil && n+int64(adding) > maxGuests {
		return ErrListLimit
	}
	return err
}

// UpdateParty keeps the answers of everyone who stays. People missing from the
// new document leave the list and free their seat.
func (s *Service) UpdateParty(ctx context.Context, a *identity.Session, eid, pid, key string, expected int64, in PartyInput, request string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	if err := in.normalize(); err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, key, "party.update", request, []any{pid, expected, in}, true, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		p, err := findParty(ctx, q, eid, pid)
		if err != nil {
			return nil, err
		}
		if !c.plannable() {
			return nil, ErrState
		}
		if p.Version != expected {
			return nil, ErrVersion
		}
		if in.RespondBy != nil && !in.RespondBy.After(c.now) && !(p.RespondBy.Valid && p.RespondBy.Time.Equal(*in.RespondBy)) {
			return nil, ErrInvalid
		}
		all, err := planned(ctx, q, eid)
		if err != nil {
			return nil, err
		}
		covered, err := partyMoments(all, in.MomentIDs)
		if err != nil {
			return nil, err
		}
		current, err := q.ListPartyGuests(ctx, p.ID)
		if err != nil {
			return nil, err
		}
		existing := map[string]dbgen.ParticipationGuest{}
		for _, g := range current {
			existing[str(g.ID)] = g
		}
		kept := map[string]bool{}
		for _, g := range in.Guests {
			if g.ID == "" {
				continue
			}
			if _, ok := existing[g.ID]; !ok {
				return nil, ErrInvalid
			}
			kept[g.ID] = true
		}
		coversMain := slices.Contains(covered, id(all[0].ID))
		for _, g := range current {
			if !kept[str(g.ID)] || !coversMain {
				if err = s.releaseLinked(ctx, q, c, a.UserID, g); err != nil {
					return nil, err
				}
			}
			if !kept[str(g.ID)] {
				if err = q.DeleteGuest(ctx, g.ID); err != nil {
					return nil, err
				}
			}
		}
		if err = guestLimit(ctx, q, eid, len(in.Guests)-len(kept)); err != nil {
			return nil, err
		}
		for _, m := range covered {
			if err = q.AddPartyMoment(ctx, dbgen.AddPartyMomentParams{PartyID: p.ID, MomentID: m, ExperienceID: id(eid)}); err != nil {
				return nil, err
			}
		}
		if err = q.KeepPartyMoments(ctx, dbgen.KeepPartyMomentsParams{PartyID: p.ID, Keep: covered}); err != nil {
			return nil, err
		}
		for _, g := range in.Guests {
			if g.ID == "" {
				_, err = q.InsertGuest(ctx, dbgen.InsertGuestParams{ID: newID(), PartyID: p.ID, ExperienceID: id(eid), Name: g.Name, AgeGroup: g.AgeGroup, AddedBy: "TEAM"})
			} else if old := existing[g.ID]; old.Name != g.Name || old.AgeGroup != g.AgeGroup {
				err = q.UpdateGuest(ctx, dbgen.UpdateGuestParams{ID: old.ID, Name: g.Name, AgeGroup: g.AgeGroup})
			}
			if err != nil {
				return nil, err
			}
		}
		p, err = q.UpdateParty(ctx, dbgen.UpdatePartyParams{ID: p.ID, ExperienceID: id(eid), Label: in.Label, GroupLabel: in.GroupLabel, Seats: in.Seats, ContactPhone: text(in.ContactPhone), ContactEmail: text(in.ContactEmail), RespondBy: instant(in.RespondBy)})
		if err != nil {
			return nil, err
		}
		if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.party_updated", pid, p.Version, "ACTIVE"); err != nil {
			return nil, err
		}
		return partyResult(ctx, q, eid, p.ID, true)
	})
}

// RemoveParty erases names, contact and answers. It stays available after the
// event so personal data can always be deleted.
func (s *Service) RemoveParty(ctx context.Context, a *identity.Session, eid, pid, key, request string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "party.remove", request, pid, true, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		p, err := findParty(ctx, q, eid, pid)
		if err != nil {
			return nil, err
		}
		if c.plannable() {
			guests, err := q.ListPartyGuests(ctx, p.ID)
			if err != nil {
				return nil, err
			}
			for _, g := range guests {
				if err = s.releaseLinked(ctx, q, c, a.UserID, g); err != nil {
					return nil, err
				}
			}
		}
		if err = q.DeleteParty(ctx, p.ID); err != nil {
			return nil, err
		}
		if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.party_removed", pid, p.Version+1, "REMOVED"); err != nil {
			return nil, err
		}
		return map[string]any{"id": pid, "removed": true}, nil
	})
}

// releaseLinked runs before a name leaves the list. A participation that never
// came from the main answer belongs to the account and is preserved.
func (s *Service) releaseLinked(ctx context.Context, q *dbgen.Queries, c state, actor string, g dbgen.ParticipationGuest) error {
	if !g.UserID.Valid {
		return nil
	}
	answer, err := q.GuestMainAnswer(ctx, g.ID)
	if err != nil || answer != "GOING" {
		return err
	}
	return s.withdrawLinked(ctx, q, c, actor, g)
}

// withdrawLinked ends the participation that came from the list. CANCELLED, not
// REMOVED: leaving a list is not a sanction against the account.
func (s *Service) withdrawLinked(ctx context.Context, q *dbgen.Queries, c state, actor string, g dbgen.ParticipationGuest) error {
	if !g.UserID.Valid {
		return nil
	}
	user := str(g.UserID)
	m, err := member(ctx, q, c.e.ID, user)
	if err != nil || m.State != "CONFIRMED" {
		return err
	}
	m.State = "CANCELLED"
	if m, err = saveMember(ctx, q, m); err != nil {
		return err
	}
	if err = s.revokePresence(ctx, q, c, actor, user); err != nil {
		return err
	}
	return emit(ctx, q, c.e.ID, actor, user, "participation.cancelled", m.Version, str(m.ID), m.State, map[string]any{"via": "guest_list"})
}

// syncLinked makes the account follow the main answer in the same transaction.
// The link never undoes a removal decided by the organizer; the team may.
func (s *Service) syncLinked(ctx context.Context, q *dbgen.Queries, c state, by, actor string, g dbgen.ParticipationGuest) error {
	if !g.UserID.Valid {
		return nil
	}
	answer, err := q.GuestMainAnswer(ctx, g.ID)
	if err != nil || answer == "" {
		return err
	}
	if answer != "GOING" {
		return s.withdrawLinked(ctx, q, c, actor, g)
	}
	user := str(g.UserID)
	m, err := member(ctx, q, c.e.ID, user)
	if err != nil || m.State == "CONFIRMED" {
		return err
	}
	if m.Blocked || m.State == "REMOVED" && by == "GUEST" {
		return ErrState
	}
	m.State = "CONFIRMED"
	if m, err = saveMember(ctx, q, m); err != nil {
		return err
	}
	return emit(ctx, q, c.e.ID, actor, user, "participation.confirmed", m.Version, str(m.ID), m.State, map[string]any{"via": "guest_list"})
}

// reply is shared by the team and by the invitation link. Seats released in the
// same request are available to it: answers that are not GOING are saved first.
func (s *Service) reply(ctx context.Context, q *dbgen.Queries, c state, p dbgen.ParticipationParty, in ReplyInput, by, actor string) error {
	eid := str(p.ExperienceID)
	covered, err := moments(ctx, q, eid, p.ID)
	if err != nil {
		return err
	}
	guests, err := q.ListPartyGuests(ctx, p.ID)
	if err != nil {
		return err
	}
	if len(guests)+len(in.Companions) > int(p.Seats) {
		return ErrSeats
	}
	byID := map[string]dbgen.ParticipationGuest{}
	for _, g := range guests {
		byID[str(g.ID)] = g
	}
	type pending struct {
		guest  dbgen.ParticipationGuest
		answer AnswerInput
	}
	var all []pending
	touched := []dbgen.ParticipationGuest{}
	for _, item := range in.Guests {
		g, ok := byID[item.ID]
		if !ok {
			return ErrInvalid
		}
		if item.Name != nil && *item.Name != g.Name {
			// The link only renames companions it added; the team owns other names.
			if by == "GUEST" && g.AddedBy != "GUEST" {
				return ErrInvalid
			}
			if err = q.UpdateGuest(ctx, dbgen.UpdateGuestParams{ID: g.ID, Name: *item.Name, AgeGroup: g.AgeGroup}); err != nil {
				return err
			}
		}
		touched = append(touched, g)
		for _, v := range item.Answers {
			all = append(all, pending{g, v})
		}
	}
	if err = guestLimit(ctx, q, eid, len(in.Companions)); err != nil {
		return err
	}
	for _, item := range in.Companions {
		g, err := q.InsertGuest(ctx, dbgen.InsertGuestParams{ID: newID(), PartyID: p.ID, ExperienceID: p.ExperienceID, Name: item.Name, AgeGroup: item.AgeGroup, AddedBy: by})
		if err != nil {
			return err
		}
		for _, v := range item.Answers {
			all = append(all, pending{g, v})
		}
	}
	save := func(going bool) error {
		for _, v := range all {
			if (v.answer.Answer == "GOING") != going {
				continue
			}
			if _, ok := findMoment(covered, v.answer.MomentID); !ok {
				return ErrInvalid
			}
			if err := q.SaveReply(ctx, dbgen.SaveReplyParams{GuestID: v.guest.ID, PartyID: p.ID, MomentID: id(v.answer.MomentID), Answer: v.answer.Answer, AnsweredBy: by}); err != nil {
				return err
			}
		}
		// Accounts that stop attending release the seat before others take it.
		for _, g := range touched {
			answer, err := q.GuestMainAnswer(ctx, g.ID)
			if err != nil {
				return err
			}
			if (answer == "GOING") == going {
				who := actor
				if who == "" && g.UserID.Valid {
					who = str(g.UserID)
				}
				if err = s.syncLinked(ctx, q, c, by, who, g); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if err = save(false); err != nil {
		return err
	}
	if err = save(true); err != nil {
		return err
	}
	p, err = q.TouchParty(ctx, p.ID)
	if err != nil {
		return err
	}
	kind := "TEAM"
	if by == "GUEST" {
		kind = "GUEST"
	}
	return emitList(ctx, q, eid, kind, actor, "guest_list.replied", str(p.ID), p.Version, "ACTIVE")
}

// ReplyFor records an answer received by phone or in person. The guests' own
// deadline does not restrict the team.
func (s *Service) ReplyFor(ctx context.Context, a *identity.Session, eid, pid, key string, in ReplyInput, request string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	if err := in.normalize(); err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, key, "party.reply", request, []any{pid, in}, true, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		p, err := findParty(ctx, q, eid, pid)
		if err != nil {
			return nil, err
		}
		if !c.plannable() {
			return nil, ErrState
		}
		if err = s.reply(ctx, q, c, p, in, "TEAM", a.UserID); err != nil {
			return nil, err
		}
		return partyResult(ctx, q, eid, p.ID, true)
	})
}
func (s *Service) Party(ctx context.Context, a *identity.Session, eid, pid string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, "", "party", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, _ state, role string) (any, error) {
		return partyResult(ctx, q, eid, id(pid), canManageList(role))
	})
}
func (s *Service) Parties(ctx context.Context, a *identity.Session, eid, answer, group, search, raw string, limit int) (json.RawMessage, error) {
	switch answer {
	case "", "PENDING", "GOING", "MAYBE", "DECLINED", "RECONFIRM":
	default:
		return nil, ErrInvalid
	}
	group, err := line(group, 0, 60)
	if err != nil || limit < 1 || limit > 50 {
		return nil, ErrInvalid
	}
	if search, err = line(search, 0, 60); err != nil {
		return nil, err
	}
	if a == nil {
		return nil, identity.ErrUnauthorized
	}
	scope, _ := json.Marshal([]any{a.UserID, eid, "guest-list", answer, group, search, limit})
	cur, err := s.cursor(raw, string(scope))
	if err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, "", "parties", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, c state, role string) (any, error) {
		rows, err := q.ListParties(ctx, dbgen.ListPartiesParams{Contacts: canManageList(role), ExperienceID: id(eid), AfterID: id(cur.ID), GroupFilter: group, AnswerFilter: answer, Search: search, PageLimit: int32(limit + 1)})
		if err != nil {
			return nil, err
		}
		return s.page(rows, limit, cur, "id", c.now)
	})
}
func (s *Service) ListSummary(ctx context.Context, a *identity.Session, eid string) (json.RawMessage, error) {
	return s.runAs(ctx, a, eid, "", "guest-list.summary", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, c state, role string) (any, error) {
		raw, err := q.GuestListSummary(ctx, id(eid))
		if err != nil {
			return nil, err
		}
		var out map[string]any
		if err = json.Unmarshal(raw, &out); err != nil {
			return nil, err
		}
		out["role"], out["capacity"], out["occupied"] = role, c.e.Capacity, c.count
		// What this person can do now, so clients do not repeat lifecycle rules.
		out["can_edit"], out["can_send"] = canManageList(role) && c.plannable(), canManageList(role) && c.open()
		return out, nil
	})
}
