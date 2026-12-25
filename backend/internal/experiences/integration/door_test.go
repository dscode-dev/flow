//go:build integration

package integration

import (
	"bytes"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"flow.local/backend/internal/experiences"
	"flow.local/backend/internal/participation"
)

type doorPerson struct {
	ID        string     `json:"id"`
	Name      string     `json:"name"`
	Answer    *string    `json:"answer"`
	Linked    bool       `json:"linked"`
	Blocked   bool       `json:"blocked"`
	ArrivedAt *time.Time `json:"arrived_at"`
}
type doorEntry struct {
	ID        string       `json:"id"`
	Kind      string       `json:"kind"`
	Label     string       `json:"label"`
	OpenSeats int          `json:"open_seats"`
	People    []doorPerson `json:"people"`
}
type doorMark struct {
	Entry   doorEntry `json:"entry"`
	Already []string  `json:"already"`
}
type doorTotals struct {
	Role    string                     `json:"role"`
	CanMark bool                       `json:"can_mark"`
	Moments []participation.DoorMoment `json:"moments"`
}

func doorSummary(t *testing.T, h *harness, a actor, e experiences.Experience) doorTotals {
	t.Helper()
	return read[doorTotals](t, h.call(t, "GET", pbase(e)+"/door/summary", a, nil, nil, 200))
}
func door(t *testing.T, h *harness, a actor, e experiences.Experience, query string) []doorEntry {
	t.Helper()
	return read[struct{ Items []doorEntry }](t, h.call(t, "GET", pbase(e)+"/door"+query, a, nil, nil, 200)).Items
}
func arrive(t *testing.T, h *harness, a actor, e experiences.Experience, body doc) doorMark {
	t.Helper()
	return read[doorMark](t, h.call(t, "POST", pbase(e)+"/door/arrivals", a, body, pkey(), 200))
}
func labels(all []doorEntry) string {
	out := []string{}
	for _, e := range all {
		out = append(out, e.Label)
	}
	return strings.Join(out, "|")
}
func today(visibility string) experiences.Input {
	in := fullInput(visibility)
	start := time.Now().UTC().Add(time.Hour).Truncate(time.Second)
	end := start.Add(4 * time.Hour)
	in.StartsAt, in.EndsAt = &start, &end
	return in
}

// A wedding door: nobody needs an account, a family arrives in parts and two
// people work the entrance at the same time.
func TestDoorReceivesGuestsWithoutAccount(t *testing.T) {
	h := newHarness(t)
	host, porter, helper, viewer, stranger := user(t, true), user(t, true), user(t, true), user(t, true), user(t, true)
	in := today("PRIVATE")
	seats := int32(4)
	in.Capacity = &seats
	e := publish(t, h, host, create(t, h, host, in))
	joinTeam(t, h, host, porter, e, "DOOR")
	joinTeam(t, h, host, helper, e, "MANAGER")
	joinTeam(t, h, host, viewer, e, "VIEWER")
	late := in.StartsAt.Add(20 * time.Hour)
	feast := read[struct{ ID string }](t, h.call(t, "POST", pbase(e)+"/moments", host, doc{"title": "Festa", "starts_at": late, "timezone": "America/Recife"}, pkey(), 200)).ID
	main := totals(t, h, host, e).Moments[0].MomentID
	family := addParty(t, h, host, e, doc{"label": "Família Souza", "seats": 4, "contact_phone": "81988887777", "moment_ids": []string{main, feast}, "guests": names("Marcos", "Rita", "Bia")})
	aunt := addParty(t, h, host, e, doc{"guests": names("Tia Lúcia")})
	addParty(t, h, host, e, doc{"guests": names("Ágata")})
	h.call(t, "POST", partyPath(e, family)+"/replies", host, doc{"guests": []doc{answers(family.Guests[0].ID, main, "GOING"), answers(family.Guests[1].ID, main, "GOING"), answers(family.Guests[2].ID, main, "DECLINED")}}, pkey(), 200)

	s := doorSummary(t, h, porter, e)
	if s.Role != "DOOR" || !s.CanMark || len(s.Moments) != 2 || !s.Moments[0].Open || s.Moments[1].Open || s.Moments[0].Invited != 5 || s.Moments[0].Expected != 2 || s.Moments[0].Waiting != 2 || s.Moments[0].Arrived != 0 {
		t.Fatalf("summary %+v", s)
	}
	list := h.call(t, "GET", pbase(e)+"/door", porter, nil, nil, 200)
	if bytes.Contains(list.raw, []byte("988887777")) || bytes.Contains(list.raw, []byte("sort_key")) {
		t.Fatal("door leaks contacts or internals")
	}
	if got := labels(door(t, h, porter, e, "")); got != "Ágata|Família Souza|Tia Lúcia" {
		t.Fatal("order", got)
	}
	for query, want := range map[string]string{"?search=rita": "Família Souza", "?search=lucia": "Tia Lúcia", "?search=" + url.QueryEscape("souza"): "Família Souza", "?search=zz": "", "?status=WAITING": "Família Souza", "?status=ARRIVED": "", "?moment_id=" + feast: "Família Souza"} {
		if got := labels(door(t, h, porter, e, query)); got != want {
			t.Fatalf("%s: %q", query, got)
		}
	}
	first := h.call(t, "GET", pbase(e)+"/door?limit=2", porter, nil, nil, 200)
	next := read[struct {
		NextCursor string `json:"next_cursor"`
	}](t, first).NextCursor
	if got := labels(door(t, h, porter, e, "?limit=2&cursor="+url.QueryEscape(next))); got != "Tia Lúcia" {
		t.Fatal("page", got)
	}
	h.call(t, "GET", pbase(e)+"/door?limit=2&status=ARRIVED&cursor="+url.QueryEscape(next), porter, nil, nil, 400)

	// Marcos arrives; later the whole family is marked by another person.
	marcos, rita, bia := family.Guests[0].ID, family.Guests[1].ID, family.Guests[2].ID
	key := pkey()
	body := doc{"party_id": family.ID, "guest_ids": []string{marcos}}
	one := h.call(t, "POST", pbase(e)+"/door/arrivals", porter, body, key, 200)
	if !sameJSON(one.raw, h.call(t, "POST", pbase(e)+"/door/arrivals", porter, body, key, 200).raw) {
		t.Fatal("receipt")
	}
	since := *read[doorMark](t, one).Entry.People[0].ArrivedAt
	got := arrive(t, h, helper, e, doc{"moment_id": main, "party_id": family.ID, "guest_ids": []string{marcos, rita, bia}, "companions": []doc{{"name": "Davi", "age_group": "CHILD"}}})
	if len(got.Already) != 1 || got.Already[0] != marcos || len(got.Entry.People) != 4 || got.Entry.OpenSeats != 0 || !got.Entry.People[0].ArrivedAt.Equal(since) {
		t.Fatalf("family %+v", got)
	}
	if p := got.Entry.People; *p[2].Answer != "DECLINED" || p[2].ArrivedAt == nil || p[3].Answer != nil || p[3].ArrivedAt == nil {
		t.Fatal("arrival is a fact, not an answer")
	}
	code(t, h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"party_id": family.ID, "companions": names("Mais um")}, pkey(), 409), "party_seats_exceeded")
	h.call(t, "PUT", partyPath(e, family), host, doc{"guests": names("Outra lista")}, versioned(family.Version+1), 412) // Names added at the door are not lost.
	if s = doorSummary(t, h, porter, e); s.Moments[0].Arrived != 4 || s.Moments[0].Waiting != 0 || s.Moments[0].Expected != 2 || s.Moments[1].Arrived != 0 {
		t.Fatalf("after family %+v", s.Moments)
	}
	if v := totals(t, h, host, e); v.Occupied != 2 || v.Moments[0].Going != 2 {
		t.Fatal("door changed capacity or answers", v)
	}

	// Two phones, one person: a single arrival and nobody gets an error.
	var wg sync.WaitGroup
	var mu sync.Mutex
	repeated := 0
	for _, who := range []actor{porter, helper} {
		wg.Go(func() {
			m := arrive(t, h, who, e, doc{"party_id": aunt.ID, "guest_ids": []string{aunt.Guests[0].ID}})
			mu.Lock()
			repeated += len(m.Already)
			mu.Unlock()
		})
	}
	wg.Wait()
	if repeated != 1 {
		t.Fatal("simultaneous doors", repeated)
	}
	for range 2 { // Undoing twice is harmless.
		undone := read[doorMark](t, h.call(t, "POST", pbase(e)+"/door/arrivals/undo", porter, doc{"guest_id": aunt.Guests[0].ID}, pkey(), 200))
		if undone.Entry.People[0].ArrivedAt != nil {
			t.Fatal("undo")
		}
	}

	// Wrong day, wrong moment, wrong people.
	code(t, h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"moment_id": feast, "party_id": family.ID, "guest_ids": []string{marcos}}, pkey(), 409), "checkin_unavailable")
	h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"party_id": aunt.ID, "guest_ids": []string{marcos}}, pkey(), 404)
	h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"user_id": stranger.user}, pkey(), 404)
	h.call(t, "GET", pbase(e)+"/door", viewer, nil, nil, 200)
	for _, who := range []actor{viewer, stranger} {
		h.call(t, "POST", pbase(e)+"/door/arrivals", who, doc{"party_id": aunt.ID, "guest_ids": []string{aunt.Guests[0].ID}}, pkey(), 404)
		h.call(t, "POST", pbase(e)+"/door/arrivals/undo", who, doc{"guest_id": marcos}, pkey(), 404)
	}
	h.call(t, "GET", pbase(e)+"/door", stranger, nil, nil, 404)
	h.call(t, "GET", pbase(e)+"/door/summary", stranger, nil, nil, 404)
	other := publish(t, h, stranger, create(t, h, stranger, today("PRIVATE")))
	addParty(t, h, stranger, other, doc{"guests": names("Eva")})
	h.call(t, "POST", pbase(other)+"/door/arrivals", stranger, doc{"party_id": family.ID, "guest_ids": []string{marcos}}, pkey(), 404)
	h.call(t, "POST", pbase(other)+"/door/arrivals/undo", stranger, doc{"guest_id": marcos}, pkey(), 404)
	for _, bad := range []doc{{}, {"party_id": family.ID}, {"party_id": family.ID, "user_id": host.user, "guest_ids": []string{marcos}}, {"user_id": host.user, "guest_ids": []string{marcos}}, {"party_id": family.ID, "guest_ids": []string{marcos, marcos}}, {"party_id": family.ID, "companions": names(" ")}, {"party_id": "x", "guest_ids": []string{marcos}}} {
		h.call(t, "POST", pbase(e)+"/door/arrivals", porter, bad, pkey(), 400)
	}
	h.call(t, "POST", pbase(e)+"/door/arrivals/undo", porter, doc{"guest_id": marcos, "user_id": host.user}, pkey(), 400)
	assertListTrail(t, e.ID, "Marcos", "Davi", "Tia Lúcia")

	// The party runs late; the next day the door is closed.
	exec(t, "UPDATE experiences.experiences SET starts_at=now()-interval '6 hours',ends_at=now()-interval '1 hour' WHERE id=$1", e.ID)
	arrive(t, h, porter, e, doc{"party_id": aunt.ID, "guest_ids": []string{aunt.Guests[0].ID}})
	exec(t, "UPDATE experiences.experiences SET starts_at=now()-interval '20 hours',ends_at=now()-interval '10 hours' WHERE id=$1", e.ID)
	h.call(t, "POST", pbase(e)+"/door/arrivals/undo", porter, doc{"guest_id": aunt.Guests[0].ID}, pkey(), 409)
	if s = doorSummary(t, h, porter, e); s.Moments[0].Open || s.Moments[0].Arrived != 5 {
		t.Fatal("history after closing", s.Moments[0])
	}
}

// An open meetup has no guest list: the door receives the confirmed accounts,
// and presence is the same fact by code, by hand and by a name on the list.
func TestDoorAccountsAndCode(t *testing.T) {
	h := newHarness(t)
	host, porter, ana, bruno, caio := user(t, true), user(t, true), user(t, true), user(t, true), user(t, true)
	e := publish(t, h, host, create(t, h, host, today("PUBLIC")))
	joinTeam(t, h, host, porter, e, "DOOR")
	for _, who := range []actor{ana, bruno, caio} {
		h.call(t, "POST", pbase(e)+"/participation/confirm", who, struct{}{}, pkey(), 200)
	}
	s := doorSummary(t, h, porter, e)
	if len(s.Moments) != 1 || s.Moments[0].MomentID != nil || s.Moments[0].Expected != 3 || s.Moments[0].Waiting != 3 {
		t.Fatalf("no list %+v", s)
	}
	if got := door(t, h, porter, e, "?status=WAITING"); len(got) != 3 || got[0].Kind != "ACCOUNT" {
		t.Fatal("accounts", got)
	}
	checked := func(a actor) bool {
		return psummary(t, h.call(t, "GET", pbase(e)+"/participation", a, nil, nil, 200)).CheckedIn
	}
	if m := arrive(t, h, porter, e, doc{"user_id": ana.user}); m.Entry.People[0].ArrivedAt == nil || !checked(ana) {
		t.Fatal("by hand")
	}
	if m := arrive(t, h, host, e, doc{"user_id": ana.user}); len(m.Already) != 1 {
		t.Fatal("already in")
	}
	if n := doorSummary(t, h, porter, e).Moments[0]; n.Arrived != 1 || n.Waiting != 2 {
		t.Fatal("reading must not create the list", n)
	}

	// Bruno claims his name on the list; Caio stays only with the account.
	party := addParty(t, h, host, e, doc{"guests": names("Bruno do trabalho")})
	h.call(t, "POST", "/v1/guest-invite/claim", bruno, doc{"guest_id": party.Guests[0].ID}, bearer(link(t, h, host, e, party), false), 200)
	if n := doorSummary(t, h, porter, e).Moments[0]; n.Expected != 3 || n.Arrived != 1 {
		t.Fatal("one person counted twice", n)
	}
	// 30 minutes before the start the participant's own code also works.
	exec(t, "UPDATE experiences.experiences SET starts_at=now()+interval '10 minutes' WHERE id=$1", e.ID)
	credential := read[participation.Credential](t, h.call(t, "POST", pbase(e)+"/check-in-credential", bruno, struct{}{}, nil, 200))
	h.call(t, "POST", pbase(e)+"/check-ins/validate", caio, doc{"code": credential.Code}, pkey(), 404)
	h.call(t, "POST", pbase(e)+"/check-ins/validate", porter, doc{"code": credential.Code}, pkey(), 200)
	if m := arrive(t, h, porter, e, doc{"party_id": party.ID, "guest_ids": []string{party.Guests[0].ID}}); len(m.Already) != 1 || !m.Entry.People[0].Linked {
		t.Fatal("code not visible at the door", m)
	}
	h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"user_id": bruno.user}, pkey(), 404) // Received by the name on the list.
	h.call(t, "POST", pbase(e)+"/door/arrivals/undo", porter, doc{"guest_id": party.Guests[0].ID}, pkey(), 200)
	if checked(bruno) {
		t.Fatal("undo left the account present")
	}
	arrive(t, h, porter, e, doc{"party_id": party.ID, "guest_ids": []string{party.Guests[0].ID}})
	if !checked(bruno) {
		t.Fatal("name on the list did not check the account in")
	}
	// Claiming after entering by code keeps the presence.
	later := addParty(t, h, host, e, doc{"guests": names("Caio")})
	arrive(t, h, porter, e, doc{"user_id": caio.user})
	h.call(t, "POST", "/v1/guest-invite/claim", caio, doc{"guest_id": later.Guests[0].ID}, bearer(link(t, h, host, e, later), false), 200)
	if got := door(t, h, porter, e, "?search=caio"); len(got) != 1 || got[0].Kind != "PARTY" || got[0].People[0].ArrivedAt == nil {
		t.Fatal("claim after presence", got)
	}
	h.call(t, "POST", pbase(e)+"/participation/cancel", caio, struct{}{}, pkey(), 200)
	if got := door(t, h, porter, e, "?search=caio"); got[0].People[0].ArrivedAt != nil {
		t.Fatal("cancelled presence stayed")
	}
	h.call(t, "POST", pbase(e)+"/participants/"+bruno.user+"/block", host, struct{}{}, pkey(), 200)
	if got := door(t, h, porter, e, "?search=bruno"); !got[0].People[0].Blocked || got[0].People[0].ArrivedAt != nil {
		t.Fatal("block", got)
	}
	h.call(t, "POST", pbase(e)+"/door/arrivals", porter, doc{"party_id": party.ID, "guest_ids": []string{party.Guests[0].ID}}, pkey(), 409)
	if n := doorSummary(t, h, porter, e).Moments[0]; n.Arrived != 1 || n.Expected != 1 {
		t.Fatal("final totals", n)
	}

	undated := publish(t, h, host, create(t, h, host, experiences.Input{Title: "Praia sem data"}))
	alone := addParty(t, h, host, undated, doc{"guests": names("Zé")})
	if m := doorSummary(t, h, host, undated).Moments[0]; m.Open || m.OpensAt != nil {
		t.Fatal("undated door")
	}
	h.call(t, "POST", pbase(undated)+"/door/arrivals", host, doc{"party_id": alone.ID, "guest_ids": []string{alone.Guests[0].ID}}, pkey(), 409)
}
