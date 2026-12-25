//go:build integration

package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"flow.local/backend/internal/experiences"
	"flow.local/backend/internal/participation"
	"github.com/google/uuid"
	"github.com/santhosh-tekuri/jsonschema/v6"
)

type doc = map[string]any
type listGuest struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	AgeGroup string `json:"age_group"`
	AddedBy  string `json:"added_by"`
	Linked   bool   `json:"linked"`
	Replies  []struct {
		MomentID  string `json:"moment_id"`
		Answer    string `json:"answer"`
		Reconfirm bool   `json:"reconfirm"`
		By        string `json:"answered_by"`
	} `json:"replies"`
}
type listParty struct {
	ID           string      `json:"id"`
	Label        string      `json:"label"`
	Seats        int         `json:"seats"`
	ContactPhone *string     `json:"contact_phone"`
	Version      int64       `json:"version"`
	MomentIDs    []string    `json:"moment_ids"`
	Guests       []listGuest `json:"guests"`
}
type listTotals struct {
	Role     string `json:"role"`
	CanEdit  bool   `json:"can_edit"`
	CanSend  bool   `json:"can_send"`
	Parties  int    `json:"parties"`
	Guests   int    `json:"guests"`
	Children int    `json:"children"`
	Seats    int    `json:"seats"`
	Occupied int    `json:"occupied"`
	Moments  []struct {
		MomentID  string `json:"moment_id"`
		Main      bool   `json:"main"`
		Invited   int    `json:"invited"`
		Going     int    `json:"going"`
		Maybe     int    `json:"maybe"`
		Declined  int    `json:"declined"`
		Pending   int    `json:"pending"`
		Reconfirm int    `json:"reconfirm"`
	} `json:"moments"`
}

func read[T any](t *testing.T, r result) T {
	t.Helper()
	var out T
	if err := json.Unmarshal(r.raw, &out); err != nil {
		t.Fatal(err)
	}
	return out
}
func versioned(v int64) map[string]string {
	h := pkey()
	h["If-Match"] = fmt.Sprintf("\"%d\"", v)
	return h
}
func bearer(token string, write bool) map[string]string {
	h := map[string]string{}
	if write {
		h = pkey()
	}
	h["Invite-Token"] = token
	return h
}
func addParty(t *testing.T, h *harness, a actor, e experiences.Experience, body doc) listParty {
	t.Helper()
	return read[listParty](t, h.call(t, "POST", pbase(e)+"/guest-list/parties", a, body, pkey(), 200))
}
func partyPath(e experiences.Experience, p listParty) string {
	return pbase(e) + "/guest-list/parties/" + p.ID
}
func link(t *testing.T, h *harness, a actor, e experiences.Experience, p listParty) string {
	t.Helper()
	return read[struct {
		Token string `json:"token"`
	}](t, h.call(t, "GET", partyPath(e, p)+"/link", a, nil, nil, 200)).Token
}
func totals(t *testing.T, h *harness, a actor, e experiences.Experience) listTotals {
	t.Helper()
	return read[listTotals](t, h.call(t, "GET", pbase(e)+"/guest-list/summary", a, nil, nil, 200))
}
func answers(guest string, values ...string) doc {
	out := []doc{}
	for i := 0; i < len(values); i += 2 {
		out = append(out, doc{"moment_id": values[i], "answer": values[i+1]})
	}
	return doc{"id": guest, "answers": out}
}
func names(list ...string) []doc {
	out := []doc{}
	for _, n := range list {
		out = append(out, doc{"name": n})
	}
	return out
}
func joinTeam(t *testing.T, h *harness, host actor, who actor, e experiences.Experience, role string) {
	t.Helper()
	h.call(t, "POST", pbase(e)+"/team", host, doc{"user_id": who.user, "role": role}, pkey(), 200)
	h.call(t, "POST", pbase(e)+"/team/accept", who, struct{}{}, pkey(), 200)
}

// The wedding: planned by several people, two places, families, a grandmother
// without a phone and guests who never create an account.
func TestWeddingFromInvitationToReply(t *testing.T) {
	h := newHarness(t)
	bride, groom, planner, door, stranger, guestAccount := user(t, true), user(t, true), user(t, true), user(t, true), user(t, true), user(t, true)
	nobody := actor{}

	// Announced with a title only: date and place are still open.
	wedding := create(t, h, bride, experiences.Input{Title: "Casamento Bia e Caio"})
	h.call(t, "GET", pbase(wedding), groom, nil, nil, 404)
	h.call(t, "POST", pbase(wedding)+"/team", bride, doc{"user_id": groom.user, "role": "HOST"}, pkey(), 200)
	if !bytes.Contains(h.call(t, "GET", "/v1/me/teams", groom, nil, nil, 200).raw, []byte(wedding.ID)) {
		t.Fatal("team invitation not listed")
	}
	h.call(t, "GET", pbase(wedding)+"/guest-list", groom, nil, nil, 404) // Not accepted yet.
	if d := experience(t, h.call(t, "GET", pbase(wedding), groom, nil, nil, 200)); d.Title != wedding.Title || d.DetailsRedacted {
		t.Fatal("invited person cannot see what they are joining")
	}
	h.call(t, "POST", pbase(wedding)+"/team/accept", groom, struct{}{}, pkey(), 200)
	joinTeam(t, h, groom, planner, wedding, "MANAGER")
	joinTeam(t, h, groom, door, wedding, "DOOR")
	if d := experience(t, h.call(t, "GET", pbase(wedding), planner, nil, nil, 200)); d.Title != wedding.Title || d.DetailsRedacted {
		t.Fatal("team cannot plan over the draft")
	}

	partyAt := time.Now().UTC().AddDate(0, 6, 0).Truncate(time.Second)
	feast := read[struct {
		ID string `json:"id"`
	}](t, h.call(t, "POST", pbase(wedding)+"/moments", groom, doc{"title": "Festa", "position": 2, "starts_at": partyAt, "timezone": "America/Recife", "venue_name": "Salão do Clube", "address": "Rua da Festa, 10"}, pkey(), 200)).ID
	list := read[struct {
		Items []struct {
			ID      string `json:"id"`
			Main    bool   `json:"main"`
			Version int64  `json:"version"`
		} `json:"items"`
	}](t, h.call(t, "GET", pbase(wedding)+"/moments", planner, nil, nil, 200))
	if len(list.Items) != 2 || !list.Items[0].Main {
		t.Fatal("moments")
	}
	ceremony := list.Items[0].ID
	h.call(t, "PUT", pbase(wedding)+"/moments/"+ceremony, groom, doc{"title": "Cerimônia"}, versioned(list.Items[0].Version), 200)
	h.call(t, "PUT", pbase(wedding)+"/moments/"+ceremony, groom, doc{"title": "Cerimônia", "venue_name": "Outra igreja"}, versioned(2), 400)
	h.call(t, "POST", pbase(wedding)+"/moments/"+ceremony+"/remove", groom, struct{}{}, pkey(), 409)

	// A family with a child and one seat to be named by them; an elderly aunt.
	family := addParty(t, h, planner, wedding, doc{"label": "Família Souza", "group_label": "Noiva", "seats": 4, "contact_phone": "(81) 98888-7777", "moment_ids": []string{ceremony, feast},
		"guests": []doc{{"name": "Marcos Souza"}, {"name": "Lúcia Souza"}, {"name": "Pedro Souza", "age_group": "CHILD"}}})
	grandma := addParty(t, h, planner, wedding, doc{"guests": names("Vó Zefa"), "moment_ids": []string{ceremony}})
	if family.ContactPhone == nil || *family.ContactPhone != "+5581988887777" || grandma.Label != "Vó Zefa" || grandma.Seats != 1 {
		t.Fatal("party defaults")
	}
	code(t, h.call(t, "GET", partyPath(wedding, family)+"/link", planner, nil, nil, 409), "participation_transition")
	wedding = publish(t, h, bride, wedding)
	if wedding.StartsAt != nil || wedding.PublishedAt == nil {
		t.Fatal("undated publication")
	}

	// The invitation opens without an account and shows only this family.
	token := link(t, h, planner, wedding, family)
	if token != link(t, h, bride, wedding, family) {
		t.Fatal("copying the link again changed it")
	}
	opened := h.call(t, "GET", "/v1/guest-invite", nobody, nil, bearer(token, false), 200)
	for _, private := range []string{"Zefa", "8888", grandma.ID, planner.user, bride.user, "Noiva"} {
		if bytes.Contains(opened.raw, []byte(private)) {
			t.Fatal("invitation leaked", private)
		}
	}
	view := read[participation.Invite](t, opened)
	if view.OpenSeats != 1 || !view.CanReply || len(view.Moments) != 2 || view.Moments[0].StartsAt != nil || view.Moments[1].VenueName != "Salão do Clube" {
		t.Fatal("invitation content")
	}
	marcos, lucia, pedro := view.Guests[0].ID, view.Guests[1].ID, view.Guests[2].ID
	body := doc{"guests": []doc{answers(marcos, ceremony, "GOING", feast, "GOING"), answers(lucia, ceremony, "MAYBE", feast, "GOING"), answers(pedro, ceremony, "GOING", feast, "DECLINED")},
		"companions": []doc{{"name": "Dona Rita", "answers": []doc{{"moment_id": ceremony, "answer": "GOING"}}}}}
	retry := bearer(token, true)
	first := h.call(t, "POST", "/v1/guest-invite/replies", nobody, body, retry, 200)
	if again := h.call(t, "POST", "/v1/guest-invite/replies", nobody, body, retry, 200); !sameJSON(first.raw, again.raw) {
		t.Fatal("reply repeated")
	}
	view = read[participation.Invite](t, first)
	if len(view.Guests) != 4 || view.OpenSeats != 0 || !view.Guests[3].CanEdit || view.Guests[0].CanEdit {
		t.Fatal("companion")
	}
	code(t, h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"companions": []doc{{"name": "Mais um", "answers": []doc{{"moment_id": ceremony, "answer": "GOING"}}}}}, bearer(token, true), 409), "party_seats_exceeded")
	rename := answers(marcos, ceremony, "GOING")
	rename["name"] = "Outro nome"
	h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"guests": []doc{rename}}, bearer(token, true), 400)
	// One family cannot answer for another, nor for a moment it was not invited to.
	zefa := grandma.Guests[0].ID
	h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"guests": []doc{answers(zefa, ceremony, "DECLINED")}}, bearer(token, true), 400)

	// She answered by phone and the planner registers it.
	answered := read[listParty](t, h.call(t, "POST", partyPath(wedding, grandma)+"/replies", planner, doc{"guests": []doc{answers(zefa, ceremony, "GOING")}}, pkey(), 200))
	if answered.Guests[0].Replies[0].By != "TEAM" {
		t.Fatal("answer origin")
	}
	h.call(t, "POST", partyPath(wedding, grandma)+"/replies", planner, doc{"guests": []doc{answers(zefa, feast, "GOING")}}, pkey(), 400)
	sum := totals(t, h, bride, wedding)
	if sum.Parties != 2 || sum.Guests != 5 || sum.Children != 1 || sum.Seats != 5 || sum.Occupied != 4 || sum.Role != "OWNER" {
		t.Fatalf("totals %+v", sum)
	}
	if m := sum.Moments[0]; !m.Main || m.Going != 4 || m.Maybe != 1 || m.Pending != 0 {
		t.Fatalf("ceremony %+v", m)
	}
	if m := sum.Moments[1]; m.Invited != 4 || m.Going != 2 || m.Declined != 1 || m.Pending != 1 {
		t.Fatalf("feast %+v", m)
	}
	pending := h.call(t, "GET", pbase(wedding)+"/guest-list?answer=PENDING", planner, nil, nil, 200)
	if !bytes.Contains(pending.raw, []byte(family.ID)) || bytes.Contains(pending.raw, []byte(grandma.ID)) {
		t.Fatal("pending filter")
	}

	// Roles: the door sees names, never contacts, and changes nothing.
	seen := h.call(t, "GET", pbase(wedding)+"/guest-list", door, nil, nil, 200)
	if !bytes.Contains(seen.raw, []byte("Marcos Souza")) || bytes.Contains(seen.raw, []byte("8888")) {
		t.Fatal("door access")
	}
	for _, who := range []actor{door, stranger} {
		h.call(t, "GET", partyPath(wedding, family)+"/link", who, nil, nil, 404)
		h.call(t, "POST", pbase(wedding)+"/guest-list/parties", who, doc{"guests": names("X")}, pkey(), 404)
		h.call(t, "POST", pbase(wedding)+"/reschedule", who, doc{"starts_at": nil, "ends_at": nil, "timezone": nil, "location": nil, "venue_name": "", "address": ""}, match(wedding), 404)
	}
	h.call(t, "GET", pbase(wedding)+"/guest-list", stranger, nil, nil, 404)
	h.call(t, "POST", pbase(wedding)+"/moments", planner, doc{"title": "Brunch"}, pkey(), 404)
	h.call(t, "POST", pbase(wedding)+"/team", planner, doc{"user_id": stranger.user, "role": "VIEWER"}, pkey(), 404)
	h.call(t, "POST", pbase(wedding)+"/team", groom, doc{"user_id": stranger.user, "role": "HOST"}, pkey(), 404)
	h.call(t, "POST", pbase(wedding)+"/cancel", groom, struct{}{}, match(wedding), 404)

	// The date is decided by the groom and everybody is asked again.
	start := time.Now().UTC().AddDate(1, 2, 0).Truncate(time.Second)
	end := start.Add(5 * time.Hour)
	move := doc{"starts_at": start, "ends_at": end, "timezone": "America/Recife", "location": doc{"latitude": -8.05, "longitude": -34.9}, "venue_name": "Igreja Matriz", "address": "Praça da Matriz", "ask_reconfirmation": true}
	h.call(t, "PUT", pbase(wedding), bride, doc{"title": wedding.Title, "visibility": "PRIVATE", "starts_at": start, "ends_at": end, "timezone": "America/Recife"}, match(wedding), 409)
	moved := experience(t, h.call(t, "POST", pbase(wedding)+"/reschedule", groom, move, match(wedding), 200))
	h.call(t, "POST", pbase(wedding)+"/reschedule", groom, move, match(wedding), 412)
	if same := experience(t, h.call(t, "POST", pbase(wedding)+"/reschedule", groom, move, match(moved), 200)); same.Version != moved.Version {
		t.Fatal("unchanged reschedule created a version")
	}
	wedding = moved
	view = read[participation.Invite](t, h.call(t, "GET", "/v1/guest-invite", nobody, nil, bearer(token, false), 200))
	if view.Moments[0].StartsAt == nil || !view.Moments[0].StartsAt.Equal(start) || view.Moments[0].VenueName != "Igreja Matriz" || !view.Guests[0].Replies[0].Reconfirm && !view.Guests[0].Replies[1].Reconfirm {
		t.Fatal("guests do not see the new date")
	}
	if sum = totals(t, h, bride, wedding); sum.Moments[0].Reconfirm != 5 || sum.Moments[1].Reconfirm != 0 || sum.Occupied != 4 {
		t.Fatalf("reconfirmation %+v", sum)
	}
	h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"guests": []doc{answers(marcos, ceremony, "GOING")}}, bearer(token, true), 200)
	if totals(t, h, bride, wedding).Moments[0].Reconfirm != 4 {
		t.Fatal("reconfirmed answer still pending")
	}
	if !bytes.Contains(h.call(t, "GET", pbase(wedding)+"/changes", planner, nil, nil, 200).raw, []byte(`"schedule_changed":true`)) {
		t.Fatal("history")
	}

	// Lúcia creates an account, claims her name and enters the event space.
	h.call(t, "GET", pbase(wedding), guestAccount, nil, nil, 404)
	h.call(t, "POST", "/v1/guest-invite/claim", nobody, doc{"guest_id": lucia}, bearer(token, false), 401)
	h.call(t, "POST", "/v1/guest-invite/claim", bride, doc{"guest_id": lucia}, bearer(token, false), 409)
	h.call(t, "POST", "/v1/guest-invite/claim", guestAccount, doc{"guest_id": lucia}, bearer(token, false), 200)
	h.call(t, "POST", "/v1/guest-invite/claim", guestAccount, doc{"guest_id": lucia}, bearer(token, false), 200)
	code(t, h.call(t, "POST", "/v1/guest-invite/claim", stranger, doc{"guest_id": lucia}, bearer(token, false), 409), "guest_already_linked")
	code(t, h.call(t, "POST", "/v1/guest-invite/claim", guestAccount, doc{"guest_id": marcos}, bearer(token, false), 409), "guest_already_linked")
	h.call(t, "GET", pbase(wedding), guestAccount, nil, nil, 200)
	h.call(t, "GET", pbase(wedding)+"/space/chat", guestAccount, nil, nil, 404) // MAYBE does not enter.
	h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"guests": []doc{answers(lucia, ceremony, "GOING")}}, bearer(token, true), 200)
	h.call(t, "GET", pbase(wedding)+"/space/chat", guestAccount, nil, nil, 200)
	if totals(t, h, bride, wedding).Occupied != 5 {
		t.Fatal("linked guest counted twice")
	}
	// Cancelling in the app is the same answer seen by the planner.
	h.call(t, "POST", pbase(wedding)+"/participation/cancel", guestAccount, struct{}{}, pkey(), 200)
	if s := totals(t, h, bride, wedding); s.Occupied != 4 || s.Moments[0].Declined != 1 {
		t.Fatalf("list and account disagree %+v", s)
	}

	// A leaked link is replaced; the old one stops working immediately.
	h.call(t, "POST", partyPath(wedding, family)+"/link/rotate", planner, struct{}{}, pkey(), 200)
	code(t, h.call(t, "GET", "/v1/guest-invite", nobody, nil, bearer(token, false), 404), "not_found")
	token = link(t, h, planner, wedding, family)

	// Deadline: guests stop, the team continues.
	if _, err := pool.Exec(context.Background(), "UPDATE participation.parties SET respond_by=now()-interval '1 minute' WHERE id=$1", family.ID); err != nil {
		t.Fatal(err)
	}
	code(t, h.call(t, "POST", "/v1/guest-invite/replies", nobody, doc{"guests": []doc{answers(marcos, ceremony, "DECLINED")}}, bearer(token, true), 409), "reply_deadline_passed")
	h.call(t, "POST", partyPath(wedding, family)+"/replies", planner, doc{"guests": []doc{answers(marcos, ceremony, "DECLINED")}}, pkey(), 200)

	// Leaving the team ends access; cancelling keeps only the fact on the link.
	h.call(t, "POST", pbase(wedding)+"/team/"+planner.user+"/remove", planner, struct{}{}, pkey(), 200)
	h.call(t, "GET", pbase(wedding)+"/guest-list", planner, nil, nil, 404)
	h.call(t, "POST", pbase(wedding)+"/cancel", bride, struct{}{}, match(wedding), 200)
	closed := h.call(t, "GET", "/v1/guest-invite", nobody, nil, bearer(token, false), 200)
	if !bytes.Contains(closed.raw, []byte(`"CANCELLED"`)) || bytes.Contains(closed.raw, []byte("Marcos")) || bytes.Contains(closed.raw, []byte("Matriz")) {
		t.Fatal("cancelled invitation")
	}
	h.call(t, "POST", partyPath(wedding, family)+"/remove", bride, struct{}{}, pkey(), 200)
	h.call(t, "GET", "/v1/guest-invite", nobody, nil, bearer(token, false), 404)
	assertListTrail(t, wedding.ID, "Souza", "Zefa", "8888", "Lúcia")
}

// The beach meet-up: the simple path keeps working and pays nothing for the list.
func TestBeachMeetupStaysSimple(t *testing.T) {
	h := newHarness(t)
	host, a, b := user(t, true), user(t, true), user(t, true)
	in := fullInput("PUBLIC")
	in.Title = "Papo na praia"
	e := publish(t, h, host, create(t, h, host, in))
	h.call(t, "GET", pbase(e)+"/moments", host, nil, nil, 200)
	h.call(t, "GET", pbase(e)+"/guest-list", host, nil, nil, 200)
	for _, who := range []actor{a, b} {
		h.call(t, "POST", pbase(e)+"/participation/confirm", who, struct{}{}, pkey(), 200)
	}
	if s := psummary(t, h.call(t, "GET", pbase(e)+"/participation", a, nil, nil, 200)); s.ConfirmedCount != 2 || s.State != "CONFIRMED" {
		t.Fatal("open confirmation")
	}
	var rows int
	if err := pool.QueryRow(context.Background(), "SELECT (SELECT count(*) FROM participation.moments WHERE experience_id=$1)+(SELECT count(*) FROM participation.parties WHERE experience_id=$1)+(SELECT count(*) FROM participation.team WHERE experience_id=$1)", e.ID).Scan(&rows); err != nil || rows != 0 {
		t.Fatal("reading created list rows", rows, err)
	}
	// Rain: moves to tomorrow. A PUBLIC event still needs its date and place.
	start, end := in.StartsAt.Add(24*time.Hour), in.EndsAt.Add(24*time.Hour)
	move := doc{"starts_at": start, "ends_at": end, "timezone": *in.Timezone, "location": in.Location, "venue_name": in.VenueName, "address": in.Address}
	e = experience(t, h.call(t, "POST", pbase(e)+"/reschedule", host, move, match(e), 200))
	if !e.StartsAt.Equal(start) {
		t.Fatal("reschedule")
	}
	move["starts_at"], move["ends_at"] = nil, nil
	code(t, h.call(t, "POST", pbase(e)+"/reschedule", host, move, match(e), 422), "experience_invalid")
	// A friend who is not on the app joins with a single name.
	p := addParty(t, h, host, e, doc{"guests": names("Tio Beto")})
	h.call(t, "POST", partyPath(e, p)+"/replies", host, doc{"guests": []doc{answers(p.Guests[0].ID, p.MomentIDs[0], "GOING")}}, pkey(), 200)
	if s := psummary(t, h.call(t, "GET", pbase(e)+"/participation", a, nil, nil, 200)); s.ConfirmedCount != 3 {
		t.Fatal("total without account")
	}
	draft := create(t, h, host, experiences.Input{Title: "Sem data", Visibility: "PUBLIC"})
	code(t, h.call(t, "POST", pbase(draft)+"/publish", host, struct{}{}, match(draft), 422), "experience_invalid")
}

// The last seat is one seat, whoever asks for it: account or invitation link.
func TestGuestListSharesCapacity(t *testing.T) {
	h := newHarness(t)
	host, account, linked := user(t, true), user(t, true), user(t, true)
	for round := range 6 {
		e := publish(t, h, host, create(t, h, host, fullInput("UNLISTED")))
		pconfig(t, h, host, e, "FREE", 1)
		p := addParty(t, h, host, e, doc{"guests": names("Convidado sem conta")})
		token := link(t, h, host, e, p)
		raw, _ := json.Marshal(doc{"guests": []doc{answers(p.Guests[0].ID, p.MomentIDs[0], "GOING")}})
		start := make(chan struct{})
		codes := make([]int, 2)
		var wg sync.WaitGroup
		send := func(i int, path string, body []byte, headers map[string]string) {
			defer wg.Done()
			<-start
			req, _ := http.NewRequest("POST", h.server.URL+path, bytes.NewReader(body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("Idempotency-Key", uuid.NewString())
			for k, v := range headers {
				req.Header.Set(k, v)
			}
			res, err := h.server.Client().Do(req)
			if err != nil {
				return
			}
			defer res.Body.Close()
			_, _ = io.Copy(io.Discard, res.Body)
			codes[i] = res.StatusCode
		}
		wg.Add(2)
		go send(0, "/v1/guest-invite/replies", raw, map[string]string{"Invite-Token": token})
		go send(1, pbase(e)+"/participation/confirm", []byte(`{}`), map[string]string{"Authorization": "Bearer " + account.token})
		close(start)
		wg.Wait()
		if codes[0]+codes[1] != 609 || codes[0] != 200 && codes[1] != 200 {
			t.Fatal("last seat", round, codes)
		}
		if n := totals(t, h, host, e).Occupied; n != 1 {
			t.Fatal("overbooked", n)
		}
	}
	// Claiming with a full house neither consumes nor needs a second seat.
	e := publish(t, h, host, create(t, h, host, fullInput("UNLISTED")))
	pconfig(t, h, host, e, "FREE", 1)
	p := addParty(t, h, host, e, doc{"guests": names("Ana", "Leo")})
	token, main := link(t, h, host, e, p), p.MomentIDs[0]
	ana, leo := p.Guests[0].ID, p.Guests[1].ID
	h.call(t, "POST", "/v1/guest-invite/replies", actor{}, doc{"guests": []doc{answers(ana, main, "GOING")}}, bearer(token, true), 200)
	code(t, h.call(t, "POST", "/v1/guest-invite/replies", actor{}, doc{"guests": []doc{answers(leo, main, "GOING")}}, bearer(token, true), 409), "capacity_full")
	h.call(t, "POST", "/v1/guest-invite/claim", linked, doc{"guest_id": ana}, bearer(token, false), 200)
	if s := psummary(t, h.call(t, "GET", pbase(e)+"/participation", linked, nil, nil, 200)); s.State != "CONFIRMED" || s.ConfirmedCount != 1 {
		t.Fatal("claimed seat", s.State, s.ConfirmedCount)
	}
	// Swapping seats inside one reply works even with the event full.
	h.call(t, "POST", "/v1/guest-invite/replies", actor{}, doc{"guests": []doc{answers(leo, main, "GOING"), answers(ana, main, "DECLINED")}}, bearer(token, true), 200)
	if s := psummary(t, h.call(t, "GET", pbase(e)+"/participation", linked, nil, nil, 200)); s.State != "CANCELLED" || s.ConfirmedCount != 1 {
		t.Fatal("swapped seat", s.State, s.ConfirmedCount)
	}
	cfg := h.call(t, "GET", pbase(e)+"/participation-settings", host, nil, nil, 200)
	h.call(t, "PUT", pbase(e)+"/participation-settings", host, doc{"mode": "FREE", "capacity": 2}, map[string]string{"If-Match": cfg.header.Get("ETag")}, 200)
	h.call(t, "POST", "/v1/guest-invite/replies", actor{}, doc{"guests": []doc{answers(ana, main, "GOING")}}, bearer(token, true), 200)
	cfg = h.call(t, "GET", pbase(e)+"/participation-settings", host, nil, nil, 200)
	code(t, h.call(t, "PUT", pbase(e)+"/participation-settings", host, doc{"mode": "FREE", "capacity": 1}, map[string]string{"If-Match": cfg.header.Get("ETag")}, 409), "capacity_below_confirmed")

	// Editing keeps answers of who stays; who leaves the list leaves the event.
	current := read[listParty](t, h.call(t, "GET", partyPath(e, p), host, nil, nil, 200))
	h.call(t, "PUT", partyPath(e, p), host, doc{"guests": names("X")}, versioned(current.Version-1), 412)
	edited := read[listParty](t, h.call(t, "PUT", partyPath(e, p), host, doc{"label": "Leo e par", "seats": 2, "guests": []doc{{"id": leo, "name": "Leonardo"}, {"name": "Nova pessoa"}}}, versioned(current.Version), 200))
	if len(edited.Guests) != 2 || edited.Guests[0].Name != "Leonardo" || len(edited.Guests[0].Replies) != 1 {
		t.Fatal("answers lost while editing")
	}
	if s := psummary(t, h.call(t, "GET", pbase(e)+"/participation", linked, nil, nil, 200)); s.State != "CANCELLED" || s.ConfirmedCount != 1 {
		t.Fatal("removed guest", s.State, s.ConfirmedCount)
	}
	// The link cannot undo a removal; the team can, on purpose.
	private := publish(t, h, host, create(t, h, host, fullInput("PRIVATE")))
	q := addParty(t, h, host, private, doc{"guests": names("Removida", "Irmã")})
	secret, first := link(t, h, host, private, q), q.MomentIDs[0]
	going := doc{"guests": []doc{answers(q.Guests[0].ID, first, "GOING")}}
	h.call(t, "POST", "/v1/guest-invite/replies", actor{}, going, bearer(secret, true), 200)
	h.call(t, "POST", "/v1/guest-invite/claim", account, doc{"guest_id": q.Guests[0].ID}, bearer(secret, false), 200)
	h.call(t, "GET", pbase(private), account, nil, nil, 200)
	h.call(t, "POST", pbase(private)+"/participants/"+account.user+"/remove", host, struct{}{}, pkey(), 200)
	h.call(t, "GET", pbase(private), account, nil, nil, 404)
	code(t, h.call(t, "POST", "/v1/guest-invite/replies", actor{}, going, bearer(secret, true), 409), "participation_transition")
	if n := totals(t, h, host, private).Occupied; n != 0 {
		t.Fatal("removed account returned through the link", n)
	}
	h.call(t, "POST", partyPath(private, q)+"/replies", host, going, pkey(), 200)
	h.call(t, "GET", pbase(private), account, nil, nil, 200)

	// Blocking the account wins over the link and over the team.
	joinTeam(t, h, host, linked, e, "VIEWER")
	h.call(t, "POST", pbase(e)+"/participants/"+linked.user+"/block", host, struct{}{}, pkey(), 200)
	h.call(t, "GET", pbase(e)+"/guest-list", linked, nil, nil, 404)
	h.call(t, "POST", "/v1/guest-invite/claim", linked, doc{"guest_id": edited.Guests[1].ID}, bearer(token, false), 409)
}

func TestGuestInviteCredentialAndInput(t *testing.T) {
	h := newHarness(t)
	host, other := user(t, true), user(t, true)
	e := publish(t, h, host, create(t, h, host, fullInput("PRIVATE")))
	foreign := publish(t, h, other, create(t, h, other, fullInput("PRIVATE")))
	p := addParty(t, h, host, e, doc{"guests": names("Convidada")})
	token := link(t, h, host, e, p)
	tampered := token[:len(token)-2] + "AA"
	if tampered == token {
		tampered = token[:len(token)-2] + "BA"
	}
	for _, bad := range []string{"", "fi_", token + "A", tampered, "fi_" + strings.Repeat("A", 64)} {
		headers := map[string]string{"Idempotency-Key": uuid.NewString()}
		if bad != "" {
			headers["Invite-Token"] = bad
		}
		code(t, h.call(t, "GET", "/v1/guest-invite", actor{}, nil, headers, 404), "not_found")
		h.call(t, "POST", "/v1/guest-invite/replies", actor{}, doc{"guests": []doc{answers(p.Guests[0].ID, p.MomentIDs[0], "GOING")}}, headers, 404)
	}
	// Another organizer cannot reach this party through their own event.
	h.call(t, "GET", partyPath(foreign, p), other, nil, nil, 404)
	h.call(t, "GET", partyPath(foreign, p)+"/link", other, nil, nil, 404)
	h.call(t, "POST", partyPath(foreign, p)+"/remove", other, struct{}{}, pkey(), 404)
	for _, bad := range []doc{
		{"guests": []doc{}}, {"guests": names("")}, {"guests": names("linha\nquebrada")}, {"guests": names("A", "B"), "seats": 0, "contact_phone": "123"},
		{"guests": names("A"), "contact_email": "sem arroba"}, {"guests": names("A"), "seats": 51}, {"guests": names("A"), "moment_ids": []string{uuid.NewString()}}, {"guests": names("A"), "diet": "x"},
	} {
		h.call(t, "POST", pbase(e)+"/guest-list/parties", host, bad, pkey(), 400)
	}
	code(t, h.call(t, "POST", pbase(e)+"/guest-list/parties", host, doc{"guests": names("A", "B"), "seats": 1}, pkey(), 409), "party_seats_exceeded")
	h.call(t, "POST", pbase(e)+"/guest-list/parties", host, doc{"guests": names("A")}, nil, 400)
	h.call(t, "PUT", partyPath(e, p), host, doc{"guests": names("A")}, pkey(), 428)
	// Pages neither repeat nor skip.
	for i := range 4 {
		addParty(t, h, host, e, doc{"guests": names(fmt.Sprint("Pessoa ", i))})
	}
	seen, next := map[string]bool{}, ""
	for range 5 {
		page := read[struct {
			Items []listParty `json:"items"`
			Next  *string     `json:"next_cursor"`
		}](t, h.call(t, "GET", pbase(e)+"/guest-list?limit=2"+next, host, nil, nil, 200))
		for _, item := range page.Items {
			if seen[item.ID] {
				t.Fatal("repeated")
			}
			seen[item.ID] = true
		}
		if page.Next == nil {
			break
		}
		next = "&cursor=" + *page.Next
	}
	if len(seen) != 5 {
		t.Fatal("pagination", len(seen))
	}
	// Moderation and an inactive organizer close the invitation.
	if _, err := pool.Exec(context.Background(), "UPDATE experiences.experiences SET moderation_status='WITHHELD' WHERE id=$1", e.ID); err != nil {
		t.Fatal(err)
	}
	h.call(t, "GET", "/v1/guest-invite", actor{}, nil, bearer(token, false), 404)
	assertListTrail(t, e.ID, "Convidada", "Pessoa")
}

// assertListTrail checks every list fact against its public schema and proves
// that the trail and the outbox carry no personal data.
func assertListTrail(t *testing.T, eid string, private ...string) {
	t.Helper()
	raw, err := os.ReadFile("../../../../contracts/events/guest-list-payload.schema.json")
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := jsonschema.UnmarshalJSON(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	c := jsonschema.NewCompiler()
	c.AssertFormat()
	if err = c.AddResource("urn:test:guest-list", parsed); err != nil {
		t.Fatal(err)
	}
	schema, err := c.Compile("urn:test:guest-list")
	if err != nil {
		t.Fatal(err)
	}
	rows, err := pool.Query(context.Background(), "SELECT payload FROM integration.outbox WHERE aggregate_id=$1 AND (event_type LIKE 'guest_list.%' OR event_type LIKE 'team.%' OR event_type LIKE 'moment.%')", eid)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	n := 0
	for rows.Next() {
		var payload []byte
		if err = rows.Scan(&payload); err != nil {
			t.Fatal(err)
		}
		v, _ := jsonschema.UnmarshalJSON(bytes.NewReader(payload))
		if err = schema.Validate(v); err != nil {
			t.Fatal(err)
		}
		n++
	}
	var audited int
	if err = pool.QueryRow(context.Background(), "SELECT count(*) FROM participation.list_audit WHERE experience_id=$1", eid).Scan(&audited); err != nil || audited != n || n == 0 {
		t.Fatal("list audit/outbox", audited, n, err)
	}
	for _, word := range private {
		var leaked bool
		if err = pool.QueryRow(context.Background(), "SELECT EXISTS(SELECT FROM participation.list_audit a WHERE a.experience_id=$1 AND a::text LIKE '%'||$2||'%') OR EXISTS(SELECT FROM participation.audit a WHERE a.experience_id=$1 AND a::text LIKE '%'||$2||'%') OR EXISTS(SELECT FROM integration.outbox o WHERE o.aggregate_id=$1 AND o.payload::text LIKE '%'||$2||'%')", eid, word).Scan(&leaked); err != nil || leaked {
			t.Fatal("personal data in the trail", err)
		}
	}
}

// A pasted list is one operation, and anyone can be found by part of the name.
func TestGuestListNamesAndSearch(t *testing.T) {
	h := newHarness(t)
	host, other := user(t, true), user(t, true)
	e := create(t, h, host, experiences.Input{Title: "Aniversário"})
	path := pbase(e) + "/guest-list"
	headers := pkey()
	body := doc{"names": []string{"Lúcia Souza", " João Pedro ", "Zé"}, "group_label": "Família"}
	for range 2 { // The repeated intent returns the receipt instead of duplicating.
		if n := read[struct{ Created int }](t, h.call(t, "POST", path+"/names", host, body, headers, 200)).Created; n != 3 {
			t.Fatal("created", n)
		}
	}
	addParty(t, h, host, e, doc{"label": "Família 100%", "guests": names("Ana", "Conceição")})
	if s := totals(t, h, host, e); s.Parties != 4 || s.Guests != 5 || s.Moments[0].Pending != 5 || !s.CanEdit || s.CanSend {
		t.Fatal("totals", s)
	}
	find := func(search string) []string {
		out := []string{}
		for _, p := range read[struct{ Items []listParty }](t, h.call(t, "GET", path+"?search="+url.QueryEscape(search), host, nil, nil, 200)).Items {
			out = append(out, p.Label)
		}
		return out
	}
	for search, want := range map[string]string{"lucia": "Lúcia Souza", "JOAO": "João Pedro", "conceicao": "Família 100%", "zé": "Zé", "100%": "Família 100%", "%": "Família 100%", "_": "", "ninguém": ""} {
		if got := strings.Join(find(search), "|"); got != want {
			t.Fatalf("search %q: %q", search, got)
		}
	}
	many := make([]string, 101)
	for i := range many {
		many[i] = fmt.Sprint("Nome ", i)
	}
	for _, bad := range []doc{{"names": []string{}}, {"names": many}, {"names": []string{"Bom", ""}}, {"names": []string{"A"}, "moment_ids": []string{uuid.NewString()}}, {"names": []string{"A"}, "contact_phone": "1"}} {
		h.call(t, "POST", path+"/names", host, bad, pkey(), 400)
	}
	h.call(t, "POST", path+"/names", other, doc{"names": []string{"Intruso"}}, pkey(), 404)
	h.call(t, "GET", path+"?search="+strings.Repeat("a", 61), host, nil, nil, 400)
	h.call(t, "POST", path+"/names", host, doc{"names": many[:100]}, pkey(), 200)
	if s := totals(t, h, host, e); s.Parties != 104 {
		t.Fatal("nothing partial", s.Parties)
	}
	joinTeam(t, h, host, other, e, "VIEWER")
	e = publish(t, h, host, e)
	if s := totals(t, h, host, e); !s.CanEdit || !s.CanSend {
		t.Fatal("published list", s.CanEdit, s.CanSend)
	}
	if s := totals(t, h, other, e); s.CanEdit || s.CanSend {
		t.Fatal("viewer cannot manage")
	}
}
