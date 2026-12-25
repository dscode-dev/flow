package participation

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"flow.local/backend/internal/identity"
	"flow.local/backend/internal/platform/database"
	"flow.local/backend/internal/platform/database/dbgen"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
)

const linkPrefix = "fi_"

// linkToken is derived, never stored: copying it again returns the same link, and
// rotating link_version invalidates every previous one.
func (s *Service) linkToken(party pgtype.UUID, version int32) string {
	m := hmac.New(sha256.New, s.config.Key)
	fmt.Fprintf(m, "guest-link:%s:%d", str(party), version)
	return linkPrefix + base64.RawURLEncoding.EncodeToString(append(append([]byte{}, party.Bytes[:]...), m.Sum(nil)...))
}
func parseLink(token string) (pgtype.UUID, bool) {
	raw, ok := strings.CutPrefix(token, linkPrefix)
	if !ok || len(raw) != 64 {
		return pgtype.UUID{}, false
	}
	b, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil || len(b) != 48 {
		return pgtype.UUID{}, false
	}
	return pgtype.UUID{Bytes: uuid.UUID(b[:16]), Valid: true}, true
}

// Link returns the credential only to who can manage the list, and only while the
// invitation can really be opened.
func (s *Service) Link(ctx context.Context, a *identity.Session, eid, pid string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, "", "party.link", "", nil, false, canManageList, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		p, err := findParty(ctx, q, eid, pid)
		if err != nil {
			return nil, err
		}
		if !c.open() {
			return nil, ErrState
		}
		token := s.linkToken(p.ID, p.LinkVersion)
		var address *string // Null until the public origin is configured.
		if s.config.InviteOrigin != "" {
			v := s.config.InviteOrigin + "/convite#" + token
			address = &v
		}
		return map[string]any{"party_id": pid, "token": token, "url": address}, nil
	})
}

// RotateLink keeps no credential in its receipt; the new one is read with Link.
func (s *Service) RotateLink(ctx context.Context, a *identity.Session, eid, pid, key, request string) (json.RawMessage, error) {
	if !id(pid).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "party.rotate_link", request, pid, true, canManageList, func(ctx context.Context, q *dbgen.Queries, _ state, _ string) (any, error) {
		p, err := findParty(ctx, q, eid, pid)
		if err != nil {
			return nil, err
		}
		if p, err = q.RotatePartyLink(ctx, p.ID); err != nil {
			return nil, err
		}
		if err = emitList(ctx, q, eid, "TEAM", a.UserID, "guest_list.link_rotated", pid, p.Version, "ACTIVE"); err != nil {
			return nil, err
		}
		return partyResult(ctx, q, eid, p.ID, true)
	})
}

type InviteGuest struct {
	ID       string        `json:"id"`
	Name     string        `json:"name"`
	AgeGroup string        `json:"age_group"`
	CanEdit  bool          `json:"can_edit_name"`
	Linked   bool          `json:"linked"`
	Replies  []InviteReply `json:"replies"`
}
type InviteReply struct {
	MomentID  string `json:"moment_id"`
	Answer    string `json:"answer"`
	Reconfirm bool   `json:"reconfirm"`
}

// Invite is everything the link shows: this invitation only. No other guests,
// totals, contacts, group, team or account identifiers.
type Invite struct {
	ExperienceID string        `json:"experience_id"`
	Title        string        `json:"title"`
	Description  string        `json:"description"`
	Status       string        `json:"status"`
	HostName     string        `json:"host_name"`
	Label        string        `json:"label"`
	Seats        int32         `json:"seats"`
	OpenSeats    int32         `json:"open_seats"`
	RespondBy    *time.Time    `json:"respond_by"`
	CanReply     bool          `json:"can_reply"`
	Moments      []Moment      `json:"moments"`
	Guests       []InviteGuest `json:"guests"`
	AsOf         time.Time     `json:"as_of"`
}

func deadlinePassed(p dbgen.ParticipationParty, now time.Time) bool {
	return p.RespondBy.Valid && !p.RespondBy.Time.After(now)
}
func invite(ctx context.Context, q *dbgen.Queries, c state, p dbgen.ParticipationParty) (Invite, error) {
	out := Invite{ExperienceID: c.e.ID, Title: c.e.Title, Status: c.e.Status, Label: p.Label, Seats: p.Seats, Moments: []Moment{}, Guests: []InviteGuest{}, AsOf: c.now}
	host, err := q.ParticipationPublicPerson(ctx, id(c.e.CreatorUserID))
	if err != nil {
		return out, err
	}
	out.HostName = host.DisplayName
	if c.e.Status != "PUBLISHED" {
		return out, nil // Cancelled: the fact is enough, places and names are not.
	}
	out.Description = c.e.Description
	if p.RespondBy.Valid {
		v := p.RespondBy.Time.UTC()
		out.RespondBy = &v
	}
	out.CanReply = c.open() && !deadlinePassed(p, c.now)
	if out.Moments, err = moments(ctx, q, c.e.ID, p.ID); err != nil {
		return out, err
	}
	raw, err := partyResult(ctx, q, c.e.ID, p.ID, false)
	if err != nil {
		return out, err
	}
	var doc struct {
		Guests []struct {
			InviteGuest
			AddedBy string `json:"added_by"`
		} `json:"guests"`
	}
	if err = json.Unmarshal(raw, &doc); err != nil {
		return out, err
	}
	for _, g := range doc.Guests {
		g.CanEdit = g.AddedBy == "GUEST"
		out.Guests = append(out.Guests, g.InviteGuest)
	}
	out.OpenSeats = p.Seats - int32(len(out.Guests))
	return out, nil
}

type linkCommand func(context.Context, *dbgen.Queries, state, dbgen.ParticipationParty) (any, error)

func (s *Service) linkedParty(ctx context.Context, q *dbgen.Queries, token string) (dbgen.ParticipationParty, error) {
	pid, ok := parseLink(token)
	if !ok {
		return dbgen.ParticipationParty{}, identity.ErrNotFound
	}
	p, err := q.GetParty(ctx, pid)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, identity.ErrNotFound
	}
	if err == nil && !hmac.Equal([]byte(token), []byte(s.linkToken(p.ID, p.LinkVersion))) {
		return p, identity.ErrNotFound
	}
	return p, err
}

// runLink authorizes by invitation instead of account. The credential is checked
// before spending quota and again after the lock, so a rotation wins the race.
// Reads take no lock: the link is public and must not stall the organizers.
func (s *Service) runLink(ctx context.Context, session *identity.Session, token, key, operation, request string, input any, write bool, fn linkCommand) (json.RawMessage, error) {
	ctx, cancel := context.WithTimeout(context.WithValue(ctx, requestKey{}, request), 5*time.Second)
	defer cancel()
	base := dbgen.New(s.pool)
	known, err := s.linkedParty(ctx, base, token)
	if err != nil {
		return nil, err
	}
	if write {
		n, err := base.ParticipationRate(ctx, known.ID)
		if err != nil {
			return nil, err
		}
		if n > int32(s.config.MutationMinute) {
			return nil, identity.ErrRate
		}
	}
	raw, _ := json.Marshal([]any{str(known.ID), operation, input})
	hash := sha256.Sum256(raw)
	var response json.RawMessage
	err = database.InTransaction(ctx, s.pool, func(tx pgx.Tx) error {
		if session != nil {
			if err := identity.RequireCreator(ctx, tx, session); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, "SET LOCAL lock_timeout='2s'"); err != nil {
			return err
		}
		q := dbgen.New(tx)
		eid := str(known.ExperienceID)
		if write {
			if _, err := q.LockExperience(ctx, known.ExperienceID); err != nil {
				return err
			}
		}
		p, err := s.linkedParty(ctx, q, token)
		if err != nil {
			return err
		}
		c, err := contextFor(ctx, q, eid, "00000000-0000-0000-0000-000000000000")
		if err != nil {
			return err
		}
		if c.moderation != "VISIBLE" || !c.creatorActive || c.e.PublishedAt == nil || c.e.Status != "PUBLISHED" && c.e.Status != "CANCELLED" {
			return identity.ErrNotFound
		}
		if key != "" {
			// The invitation is the actor of its own receipts and quota.
			prior, err := q.ParticipationIdempotency(ctx, dbgen.ParticipationIdempotencyParams{ActorUserID: p.ID, Key: id(key)})
			if err == nil {
				if !bytes.Equal(hash[:], prior.RequestHash) {
					return ErrKey
				}
				response = prior.Response
				return nil
			}
			if !errors.Is(err, pgx.ErrNoRows) {
				return err
			}
		}
		value, err := fn(ctx, q, c, p)
		if err != nil {
			return err
		}
		if response, err = json.Marshal(value); err != nil {
			return err
		}
		if key != "" {
			return q.SaveParticipationIdempotency(ctx, dbgen.SaveParticipationIdempotencyParams{ActorUserID: p.ID, Key: id(key), RequestHash: hash[:], Response: response})
		}
		return nil
	})
	var pe *pgconn.PgError
	if errors.As(err, &pe) && pe.ConstraintName == "participation_capacity" {
		return nil, ErrFull
	}
	if err != nil {
		return nil, err
	}
	return response, nil
}
func (s *Service) OpenInvite(ctx context.Context, token string) (json.RawMessage, error) {
	return s.runLink(ctx, nil, token, "", "invite", "", nil, false, func(ctx context.Context, q *dbgen.Queries, c state, p dbgen.ParticipationParty) (any, error) {
		return invite(ctx, q, c, p)
	})
}
func (s *Service) ReplyInvite(ctx context.Context, token, key string, in ReplyInput, request string) (json.RawMessage, error) {
	if err := in.normalize(); err != nil {
		return nil, err
	}
	if !id(key).Valid {
		return nil, ErrInvalid
	}
	return s.runLink(ctx, nil, token, key, "invite.reply", request, in, true, func(ctx context.Context, q *dbgen.Queries, c state, p dbgen.ParticipationParty) (any, error) {
		if !c.open() {
			return nil, ErrState
		}
		if deadlinePassed(p, c.now) {
			return nil, ErrDeadline
		}
		if err := s.reply(ctx, q, c, p, in, "GUEST", ""); err != nil {
			return nil, err
		}
		return invite(ctx, q, c, p)
	})
}

// Claim links one name of the invitation to the signed-in account.
func (s *Service) Claim(ctx context.Context, a *identity.Session, token, guest, request string) (json.RawMessage, error) {
	if a == nil {
		return nil, identity.ErrUnauthorized
	}
	if !id(guest).Valid {
		return nil, ErrInvalid
	}
	return s.runLink(ctx, a, token, "", "invite.claim", request, guest, true, func(ctx context.Context, q *dbgen.Queries, c state, p dbgen.ParticipationParty) (any, error) {
		if !c.open() || c.owner(a.UserID) {
			return nil, ErrState
		}
		guests, err := q.ListPartyGuests(ctx, p.ID)
		if err != nil {
			return nil, err
		}
		var g dbgen.ParticipationGuest
		for _, v := range guests {
			if v.ID == id(guest) {
				g = v
			}
		}
		if !g.ID.Valid {
			return nil, identity.ErrNotFound
		}
		if g.UserID.Valid {
			if g.UserID == id(a.UserID) {
				return invite(ctx, q, c, p)
			}
			return nil, ErrClaimed
		}
		if _, err = q.GetLinkedGuest(ctx, dbgen.GetLinkedGuestParams{ExperienceID: id(c.e.ID), UserID: id(a.UserID)}); err == nil {
			return nil, ErrClaimed
		} else if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		m, err := member(ctx, q, c.e.ID, a.UserID)
		if err != nil {
			return nil, err
		}
		if m.Blocked || m.State == "REMOVED" {
			return nil, ErrState
		}
		if err = q.LinkGuest(ctx, dbgen.LinkGuestParams{ID: g.ID, UserID: id(a.UserID)}); err != nil {
			return nil, err
		}
		g.UserID = id(a.UserID)
		if m.State == "CONFIRMED" {
			// Already attending by the account: the list follows it.
			err = q.ConfirmLinkedGuestReply(ctx, dbgen.ConfirmLinkedGuestReplyParams{ExperienceID: id(c.e.ID), UserID: id(a.UserID)})
			if err == nil {
				err = q.ArriveLinkedGuest(ctx, dbgen.ArriveLinkedGuestParams{ExperienceID: id(c.e.ID), UserID: id(a.UserID)})
			}
		} else {
			err = s.syncLinked(ctx, q, c, "GUEST", a.UserID, g)
		}
		if err != nil {
			return nil, err
		}
		if err = emitList(ctx, q, c.e.ID, "GUEST", a.UserID, "guest_list.claimed", str(g.ID), g.Version+1, "ACTIVE"); err != nil {
			return nil, err
		}
		return invite(ctx, q, c, p)
	})
}
