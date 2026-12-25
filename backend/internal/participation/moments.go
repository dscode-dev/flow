package participation

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"flow.local/backend/internal/experiences"
	"flow.local/backend/internal/identity"
	"flow.local/backend/internal/platform/database/dbgen"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"golang.org/x/text/unicode/norm"
)

const (
	maxMoments       = 20
	defaultMainTitle = "Encontro"
)

// MomentInput is a full replacement. The main moment accepts title and position
// only: its schedule and place are always the Experience's.
type MomentInput struct {
	Title     string                `json:"title"`
	Position  int32                 `json:"position"`
	StartsAt  *time.Time            `json:"starts_at"`
	EndsAt    *time.Time            `json:"ends_at"`
	Timezone  *string               `json:"timezone"`
	VenueName string                `json:"venue_name"`
	Address   string                `json:"address"`
	Location  *experiences.Location `json:"location"`
}
type Moment struct {
	ID string `json:"id"`
	MomentInput
	Main    bool  `json:"main"`
	Version int64 `json:"version"`
}

// line normalizes one line of text typed by a person.
func line(v string, minimum, maximum int) (string, error) {
	if !utf8.ValidString(v) {
		return "", ErrInvalid
	}
	v = norm.NFC.String(strings.TrimSpace(v))
	if n := utf8.RuneCountInString(v); n < minimum || n > maximum {
		return "", ErrInvalid
	}
	for _, r := range v {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) && r != '\u200d' {
			return "", ErrInvalid
		}
	}
	return v, nil
}
func text(v *string) pgtype.Text {
	if v == nil {
		return pgtype.Text{}
	}
	return pgtype.Text{String: *v, Valid: true}
}
func instant(v *time.Time) pgtype.Timestamptz {
	if v == nil {
		return pgtype.Timestamptz{}
	}
	return ts(*v)
}
func utc(v *time.Time) error {
	if v == nil {
		return nil
	}
	if _, off := v.Zone(); off != 0 || v.Year() < 2000 || v.Year() > 2200 {
		return ErrInvalid
	}
	*v = v.UTC().Truncate(time.Microsecond)
	return nil
}
func (in *MomentInput) normalize() error {
	var err error
	if in.Title, err = line(in.Title, 1, 120); err != nil {
		return err
	}
	if in.VenueName, err = line(in.VenueName, 0, 160); err != nil {
		return err
	}
	if in.Address, err = line(in.Address, 0, 300); err != nil {
		return err
	}
	if in.Position < 0 || in.Position > 1000 {
		return ErrInvalid
	}
	if err = errors.Join(utc(in.StartsAt), utc(in.EndsAt)); err != nil {
		return ErrInvalid
	}
	if in.EndsAt != nil && (in.StartsAt == nil || !in.EndsAt.After(*in.StartsAt)) || in.StartsAt != nil && in.Timezone == nil {
		return ErrInvalid
	}
	if in.Timezone != nil {
		v := strings.TrimSpace(*in.Timezone)
		if v == "" || v == "Local" || len(v) > 100 || !strings.Contains(v, "/") && v != "UTC" {
			return ErrInvalid
		}
		if _, err = time.LoadLocation(v); err != nil {
			return ErrInvalid
		}
		in.Timezone = &v
	}
	if l := in.Location; l != nil {
		if math.IsNaN(l.Latitude) || math.IsNaN(l.Longitude) || math.Abs(l.Latitude) > 90 || math.Abs(l.Longitude) > 180 {
			return ErrInvalid
		}
	}
	return nil
}
func (in MomentInput) coordinates() (longitude, latitude pgtype.Float8) {
	if in.Location != nil {
		longitude, latitude = pgtype.Float8{Float64: in.Location.Longitude, Valid: true}, pgtype.Float8{Float64: in.Location.Latitude, Valid: true}
	}
	return
}
func moments(ctx context.Context, q *dbgen.Queries, eid string, party pgtype.UUID) ([]Moment, error) {
	rows, err := q.ListMoments(ctx, dbgen.ListMomentsParams{ExperienceID: id(eid), PartyID: party})
	if err != nil {
		return nil, err
	}
	out := make([]Moment, 0, len(rows))
	for _, r := range rows {
		var m Moment
		if err = json.Unmarshal(r, &m); err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, nil
}

// planned returns the moments, creating the main one on first use. Reads never
// call it: an event that does not use the list keeps no rows here.
func planned(ctx context.Context, q *dbgen.Queries, eid string) ([]Moment, error) {
	out, err := moments(ctx, q, eid, pgtype.UUID{})
	if err != nil || len(out) > 0 {
		return out, err
	}
	if _, err = q.InsertMoment(ctx, dbgen.InsertMomentParams{ID: newID(), ExperienceID: id(eid), Main: true, Title: defaultMainTitle}); err != nil {
		return nil, err
	}
	return moments(ctx, q, eid, pgtype.UUID{})
}
func findMoment(all []Moment, mid string) (Moment, bool) {
	for _, m := range all {
		if m.ID == mid {
			return m, true
		}
	}
	return Moment{}, false
}
func (s *Service) Moments(ctx context.Context, a *identity.Session, eid string) (json.RawMessage, error) {
	return s.runAs(ctx, a, eid, "", "moments", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, _ state, _ string) (any, error) {
		out, err := moments(ctx, q, eid, pgtype.UUID{})
		return map[string]any{"items": out}, err
	})
}
func (s *Service) AddMoment(ctx context.Context, a *identity.Session, eid, key string, in MomentInput, request string) (json.RawMessage, error) {
	if err := in.normalize(); err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, key, "moment.create", request, in, true, canManageMoments, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		if !c.plannable() {
			return nil, ErrState
		}
		all, err := planned(ctx, q, eid)
		if err != nil {
			return nil, err
		}
		if len(all) >= maxMoments {
			return nil, ErrListLimit
		}
		lon, lat := in.coordinates()
		row, err := q.InsertMoment(ctx, dbgen.InsertMomentParams{ID: newID(), ExperienceID: id(eid), Title: in.Title, Position: in.Position, StartsAt: instant(in.StartsAt), EndsAt: instant(in.EndsAt), Timezone: text(in.Timezone), VenueName: in.VenueName, Address: in.Address, Longitude: lon, Latitude: lat})
		if err != nil {
			return nil, err
		}
		return momentResult(ctx, q, eid, a.UserID, str(row.ID), "moment.created", row.Version)
	})
}
func momentResult(ctx context.Context, q *dbgen.Queries, eid, actor, mid, action string, version int64) (any, error) {
	if err := emitList(ctx, q, eid, "TEAM", actor, action, mid, version, "ACTIVE"); err != nil {
		return nil, err
	}
	all, err := moments(ctx, q, eid, pgtype.UUID{})
	if err != nil {
		return nil, err
	}
	m, _ := findMoment(all, mid)
	return m, nil
}
func (s *Service) UpdateMoment(ctx context.Context, a *identity.Session, eid, mid, key string, expected int64, in MomentInput, request string) (json.RawMessage, error) {
	if !id(mid).Valid {
		return nil, ErrInvalid
	}
	if err := in.normalize(); err != nil {
		return nil, err
	}
	return s.runAs(ctx, a, eid, key, "moment.update", request, []any{mid, expected, in}, true, canManageMoments, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		if !c.plannable() {
			return nil, ErrState
		}
		all, err := moments(ctx, q, eid, pgtype.UUID{})
		if err != nil {
			return nil, err
		}
		m, ok := findMoment(all, mid)
		if !ok {
			return nil, identity.ErrNotFound
		}
		if m.Version != expected {
			return nil, ErrVersion
		}
		if m.Main && (in.StartsAt != nil || in.EndsAt != nil || in.Timezone != nil || in.Location != nil || in.VenueName != "" || in.Address != "") {
			return nil, ErrInvalid
		}
		lon, lat := in.coordinates()
		row, err := q.UpdateMoment(ctx, dbgen.UpdateMomentParams{ID: id(mid), ExperienceID: id(eid), Title: in.Title, Position: in.Position, StartsAt: instant(in.StartsAt), EndsAt: instant(in.EndsAt), Timezone: text(in.Timezone), VenueName: in.VenueName, Address: in.Address, Longitude: lon, Latitude: lat})
		if err != nil {
			return nil, err
		}
		return momentResult(ctx, q, eid, a.UserID, mid, "moment.updated", row.Version)
	})
}

// RemoveMoment deletes the answers for that moment. A party never ends up invited
// to nothing: those invitations have to be changed first.
func (s *Service) RemoveMoment(ctx context.Context, a *identity.Session, eid, mid, key, request string) (json.RawMessage, error) {
	if !id(mid).Valid {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "moment.remove", request, mid, true, canManageMoments, func(ctx context.Context, q *dbgen.Queries, c state, _ string) (any, error) {
		if !c.plannable() {
			return nil, ErrState
		}
		all, err := moments(ctx, q, eid, pgtype.UUID{})
		if err != nil {
			return nil, err
		}
		m, ok := findMoment(all, mid)
		if !ok {
			return nil, identity.ErrNotFound
		}
		if m.Main {
			return nil, ErrMoment
		}
		only, err := q.MomentIsOnlyOneOfSomeParty(ctx, id(mid))
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		if only {
			return nil, ErrMoment
		}
		if err = q.DeleteMoment(ctx, dbgen.DeleteMomentParams{ID: id(mid), ExperienceID: id(eid)}); err != nil {
			return nil, err
		}
		if err = emitList(ctx, q, eid, "TEAM", a.UserID, "moment.removed", mid, m.Version+1, "REMOVED"); err != nil {
			return nil, err
		}
		return map[string]any{"id": mid, "removed": true}, nil
	})
}
