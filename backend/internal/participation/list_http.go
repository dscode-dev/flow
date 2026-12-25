package participation

import (
	"net/http"
	"strconv"

	identityhttp "flow.local/backend/internal/identity/transport"
	"flow.local/backend/internal/platform/httpapi"
	"github.com/go-chi/chi/v5"
)

const (
	listBody  = 32 << 10
	namesBody = 64 << 10
)

var listNulls = map[string]bool{"starts_at": true, "ends_at": true, "timezone": true, "location": true, "contact_phone": true, "contact_email": true, "respond_by": true}

func ifMatch(w http.ResponseWriter, r *http.Request) (int64, bool) {
	raw := r.Header.Get("If-Match")
	if raw == "" {
		respond(w, nil, ErrPrecondition, r)
		return 0, false
	}
	if len(raw) > 2 && raw[0] == '"' && raw[len(raw)-1] == '"' {
		if n, err := strconv.ParseInt(raw[1:len(raw)-1], 10, 64); err == nil && n > 0 && `"`+strconv.FormatInt(n, 10)+`"` == raw {
			return n, true
		}
	}
	respond(w, nil, ErrInvalid, r)
	return 0, false
}

// The invitation credential travels in its own header so it never reaches paths,
// queries, access logs or Referer.
func inviteToken(r *http.Request) string { return r.Header.Get("Invite-Token") }

func (h *Handler) registerList(r chi.Router) {
	const base = "/v1/experiences/{experienceId}"
	eid := func(r *http.Request) string { return chi.URLParam(r, "experienceId") }
	req := func(r *http.Request) string { return httpapi.RequestID(r.Context()) }
	// write handles the operations whose only input is the resource itself.
	write := func(fn func(r *http.Request, key string) (any, error)) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in struct{}
			if !decode(w, r, &in) {
				return
			}
			out, err := fn(r, k)
			respond(w, out, err, r)
		}
	}
	r.Group(func(r chi.Router) {
		r.Use(h.auth.Limited, h.auth.Protected)
		r.Get("/v1/me/teams", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.MyTeams(r.Context(), identityhttp.Session(r))
			respond(w, out, err, r)
		})
		r.Get(base+"/team", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.Team(r.Context(), identityhttp.Session(r), eid(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/team", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in TeamInput
			if !decode(w, r, &in, "role") {
				return
			}
			out, err := h.s.AddTeam(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		for path, accept := range map[string]bool{"accept": true, "decline": false} {
			r.Post(base+"/team/"+path, write(func(r *http.Request, k string) (any, error) {
				return h.s.RespondTeam(r.Context(), identityhttp.Session(r), eid(r), k, accept, req(r))
			}))
		}
		r.Post(base+"/team/{userId}/role", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in struct {
				Role string `json:"role"`
			}
			if !decode(w, r, &in, "role") {
				return
			}
			out, err := h.s.ChangeTeam(r.Context(), identityhttp.Session(r), eid(r), chi.URLParam(r, "userId"), k, in.Role, req(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/team/{userId}/remove", write(func(r *http.Request, k string) (any, error) {
			return h.s.RemoveTeam(r.Context(), identityhttp.Session(r), eid(r), chi.URLParam(r, "userId"), k, req(r))
		}))

		r.Get(base+"/moments", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.Moments(r.Context(), identityhttp.Session(r), eid(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/moments", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in MomentInput
			if !decodeBody(w, r, &in, listBody, listNulls, "title") {
				return
			}
			out, err := h.s.AddMoment(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		r.Put(base+"/moments/{momentId}", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			v, ok := ifMatch(w, r)
			if !ok {
				return
			}
			var in MomentInput
			if !decodeBody(w, r, &in, listBody, listNulls, "title") {
				return
			}
			out, err := h.s.UpdateMoment(r.Context(), identityhttp.Session(r), eid(r), chi.URLParam(r, "momentId"), k, v, in, req(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/moments/{momentId}/remove", write(func(r *http.Request, k string) (any, error) {
			return h.s.RemoveMoment(r.Context(), identityhttp.Session(r), eid(r), chi.URLParam(r, "momentId"), k, req(r))
		}))

		r.Get(base+"/guest-list", func(w http.ResponseWriter, r *http.Request) {
			q, n, err := query(r.URL.RawQuery, "answer", "group", "search")
			if err != nil {
				respond(w, nil, err, r)
				return
			}
			out, err := h.s.Parties(r.Context(), identityhttp.Session(r), eid(r), q.Get("answer"), q.Get("group"), q.Get("search"), q.Get("cursor"), n)
			respond(w, out, err, r)
		})
		r.Get(base+"/guest-list/summary", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.ListSummary(r.Context(), identityhttp.Session(r), eid(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/guest-list/parties", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in PartyInput
			if !decodeBody(w, r, &in, listBody, listNulls, "guests") {
				return
			}
			out, err := h.s.AddParty(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/guest-list/names", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in NamesInput
			if !decodeBody(w, r, &in, namesBody, nil, "names") {
				return
			}
			out, err := h.s.AddNames(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		r.Get(base+"/door", func(w http.ResponseWriter, r *http.Request) {
			q, n, err := query(r.URL.RawQuery, "moment_id", "status", "search")
			if err != nil {
				respond(w, nil, err, r)
				return
			}
			out, err := h.s.Door(r.Context(), identityhttp.Session(r), eid(r), q.Get("moment_id"), q.Get("status"), q.Get("search"), q.Get("cursor"), n)
			respond(w, out, err, r)
		})
		r.Get(base+"/door/summary", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.DoorSummary(r.Context(), identityhttp.Session(r), eid(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/door/arrivals", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in ArrivalInput
			if !decodeBody(w, r, &in, listBody, nil) {
				return
			}
			out, err := h.s.Arrive(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		r.Post(base+"/door/arrivals/undo", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in ArrivalUndo
			if !decode(w, r, &in) {
				return
			}
			out, err := h.s.UndoArrival(r.Context(), identityhttp.Session(r), eid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		const party = base + "/guest-list/parties/{partyId}"
		pid := func(r *http.Request) string { return chi.URLParam(r, "partyId") }
		r.Get(party, func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.Party(r.Context(), identityhttp.Session(r), eid(r), pid(r))
			respond(w, out, err, r)
		})
		r.Put(party, func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			v, ok := ifMatch(w, r)
			if !ok {
				return
			}
			var in PartyInput
			if !decodeBody(w, r, &in, listBody, listNulls, "guests") {
				return
			}
			out, err := h.s.UpdateParty(r.Context(), identityhttp.Session(r), eid(r), pid(r), k, v, in, req(r))
			respond(w, out, err, r)
		})
		r.Post(party+"/remove", write(func(r *http.Request, k string) (any, error) {
			return h.s.RemoveParty(r.Context(), identityhttp.Session(r), eid(r), pid(r), k, req(r))
		}))
		r.Post(party+"/replies", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in ReplyInput
			if !decodeBody(w, r, &in, listBody, nil) {
				return
			}
			out, err := h.s.ReplyFor(r.Context(), identityhttp.Session(r), eid(r), pid(r), k, in, req(r))
			respond(w, out, err, r)
		})
		r.Get(party+"/link", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.Link(r.Context(), identityhttp.Session(r), eid(r), pid(r))
			respond(w, out, err, r)
		})
		r.Post(party+"/link/rotate", write(func(r *http.Request, k string) (any, error) {
			return h.s.RotateLink(r.Context(), identityhttp.Session(r), eid(r), pid(r), k, req(r))
		}))
		r.Post("/v1/guest-invite/claim", func(w http.ResponseWriter, r *http.Request) {
			var in struct {
				GuestID string `json:"guest_id"`
			}
			if !decode(w, r, &in, "guest_id") {
				return
			}
			out, err := h.s.Claim(r.Context(), identityhttp.Session(r), inviteToken(r), in.GuestID, req(r))
			respond(w, out, err, r)
		})
	})
	// The only operations without an account: authorization is the invitation.
	r.Group(func(r chi.Router) {
		r.Use(h.auth.Limited)
		r.Get("/v1/guest-invite", func(w http.ResponseWriter, r *http.Request) {
			out, err := h.s.OpenInvite(r.Context(), inviteToken(r))
			respond(w, out, err, r)
		})
		r.Post("/v1/guest-invite/replies", func(w http.ResponseWriter, r *http.Request) {
			k, ok := key(w, r)
			if !ok {
				return
			}
			var in ReplyInput
			if !decodeBody(w, r, &in, listBody, nil) {
				return
			}
			out, err := h.s.ReplyInvite(r.Context(), inviteToken(r), k, in, req(r))
			respond(w, out, err, r)
		})
	})
}
