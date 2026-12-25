package participation

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"flow.local/backend/internal/identity"
	"flow.local/backend/internal/platform/database"
	"flow.local/backend/internal/platform/database/dbgen"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

// Roles are explicit per Experience. OWNER is the creator and has no team row.
const (
	roleOwner   = "OWNER"
	roleHost    = "HOST"
	roleManager = "MANAGER"
	roleDoor    = "DOOR"
	roleViewer  = "VIEWER"
	maxTeam     = 30
)

func canManageTeam(role string) bool    { return role == roleOwner || role == roleHost }
func canManageMoments(role string) bool { return role == roleOwner || role == roleHost }
func canManageList(role string) bool {
	return role == roleOwner || role == roleHost || role == roleManager
}
func validRole(role string) bool {
	return role == roleHost || role == roleManager || role == roleDoor || role == roleViewer
}

// Only the creator appoints, changes or removes co-hosts.
func canAssign(actor, role string) bool {
	return actor == roleOwner || actor == roleHost && role != roleHost
}

type TeamInput struct {
	UserID string `json:"user_id,omitempty"`
	Handle string `json:"handle,omitempty"`
	Role   string `json:"role"`
}
type TeamMember struct {
	UserID  string `json:"user_id"`
	Role    string `json:"role"`
	State   string `json:"state"`
	Version int64  `json:"version"`
}

func teamMember(t dbgen.ParticipationTeam) TeamMember {
	return TeamMember{str(t.UserID), t.Role, t.State, t.Version}
}

// roleOf runs inside the Experience lock. People who only follow the event get
// the same uniform 404 used for owner-only operations.
func roleOf(ctx context.Context, q *dbgen.Queries, eid, user string) (string, error) {
	return q.ParticipationRole(ctx, dbgen.ParticipationRoleParams{ExperienceID: id(eid), Viewer: id(user)})
}
func (s *Service) runAs(ctx context.Context, a *identity.Session, eid, key, operation, request string, input any, write bool, allowed func(string) bool, fn func(context.Context, *dbgen.Queries, state, string) (any, error)) (json.RawMessage, error) {
	return s.run(ctx, a, eid, key, operation, request, input, write, func(ctx context.Context, _ pgx.Tx, q *dbgen.Queries, c state) (any, error) {
		role, err := roleOf(ctx, q, eid, a.UserID)
		if err != nil {
			return nil, err
		}
		if role == "" || !allowed(role) {
			return nil, identity.ErrNotFound
		}
		return fn(ctx, q, c, role)
	})
}
func anyRole(string) bool { return true }

// emitList records IDs, versions and states only. Guests may have no account, so
// this trail and payload never carry a subject, name or contact.
func emitList(ctx context.Context, q *dbgen.Queries, eid, actorKind, actor, action, resource string, version int64, state string) error {
	if err := q.InsertListAudit(ctx, dbgen.InsertListAuditParams{ID: newID(), ExperienceID: id(eid), ActorKind: actorKind, ActorUserID: id(actor), ResourceID: id(resource), Action: action, ResourceVersion: version, State: state, RequestID: requestID(ctx)}); err != nil {
		return err
	}
	payload, _ := json.Marshal(map[string]any{"experience_id": eid, "resource_id": resource, "version": version, "state": state})
	return q.AppendOutbox(ctx, dbgen.AppendOutboxParams{EventID: newID(), EventType: action, SchemaVersion: 1, AggregateID: id(eid), OccurredAt: ts(time.Now()), Payload: payload})
}
func documents(rows [][]byte) map[string]any {
	items := make([]json.RawMessage, 0, len(rows))
	for _, r := range rows {
		items = append(items, r)
	}
	return map[string]any{"items": items}
}

func (s *Service) Team(ctx context.Context, a *identity.Session, eid string) (json.RawMessage, error) {
	return s.runAs(ctx, a, eid, "", "team", "", nil, false, anyRole, func(ctx context.Context, q *dbgen.Queries, _ state, role string) (any, error) {
		rows, err := q.ListTeam(ctx, id(eid))
		if err != nil {
			return nil, err
		}
		out := documents(rows)
		out["role"] = role
		return out, nil
	})
}
func (s *Service) AddTeam(ctx context.Context, a *identity.Session, eid, key string, in TeamInput, request string) (json.RawMessage, error) {
	in.Handle = strings.ToLower(strings.TrimPrefix(strings.TrimSpace(in.Handle), "@"))
	if (in.UserID == "") == (in.Handle == "") || in.UserID != "" && !id(in.UserID).Valid || in.Handle != "" && !handlePattern.MatchString(in.Handle) || !validRole(in.Role) {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "team.invite", request, in, true, canManageTeam, func(ctx context.Context, q *dbgen.Queries, c state, role string) (any, error) {
		if !canAssign(role, in.Role) {
			return nil, identity.ErrNotFound
		}
		if !c.plannable() {
			return nil, ErrState
		}
		uid, err := q.FindParticipationInvitee(ctx, dbgen.FindParticipationInviteeParams{UserID: id(in.UserID), Handle: in.Handle})
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, ErrInvite
		}
		if err != nil {
			return nil, err
		}
		user := str(uid)
		if c.owner(user) || user == a.UserID {
			return nil, ErrInvite
		}
		m, err := member(ctx, q, eid, user)
		if err != nil {
			return nil, err
		}
		if m.Blocked {
			return nil, ErrInvite
		}
		prior, err := q.GetTeamMember(ctx, dbgen.GetTeamMemberParams{ExperienceID: id(eid), UserID: uid})
		if err == nil && (prior.State == "INVITED" || prior.State == "ACTIVE") {
			if prior.Role == in.Role {
				return teamMember(prior), nil
			}
			return nil, ErrState // Changing a role is a separate, explicit operation.
		}
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		n, err := q.CountTeam(ctx, id(eid))
		if err != nil {
			return nil, err
		}
		if n >= maxTeam {
			return nil, ErrListLimit
		}
		return saveTeam(ctx, q, a.UserID, uid, eid, in.Role, "INVITED", id(a.UserID), "team.invited")
	})
}
func saveTeam(ctx context.Context, q *dbgen.Queries, actor string, user pgtype.UUID, eid, role, state string, inviter pgtype.UUID, action string) (any, error) {
	t, err := q.SaveTeamMember(ctx, dbgen.SaveTeamMemberParams{ExperienceID: id(eid), UserID: user, Role: role, State: state, InvitedBy: inviter})
	if err != nil {
		return nil, err
	}
	if err = emitList(ctx, q, eid, "TEAM", actor, action, str(user), t.Version, state); err != nil {
		return nil, err
	}
	return teamMember(t), nil
}
func activeTeam(ctx context.Context, q *dbgen.Queries, eid, user string) (dbgen.ParticipationTeam, error) {
	t, err := q.GetTeamMember(ctx, dbgen.GetTeamMemberParams{ExperienceID: id(eid), UserID: id(user)})
	if errors.Is(err, pgx.ErrNoRows) || err == nil && t.State != "INVITED" && t.State != "ACTIVE" {
		return t, identity.ErrNotFound
	}
	return t, err
}
func (s *Service) ChangeTeam(ctx context.Context, a *identity.Session, eid, user, key, role, request string) (json.RawMessage, error) {
	if !id(user).Valid || !validRole(role) {
		return nil, ErrInvalid
	}
	return s.runAs(ctx, a, eid, key, "team.role", request, []string{user, role}, true, canManageTeam, func(ctx context.Context, q *dbgen.Queries, c state, actor string) (any, error) {
		t, err := activeTeam(ctx, q, eid, user)
		if err != nil {
			return nil, err
		}
		if !canAssign(actor, t.Role) || !canAssign(actor, role) {
			return nil, identity.ErrNotFound
		}
		if !c.plannable() {
			return nil, ErrState
		}
		if t.Role == role {
			return teamMember(t), nil
		}
		return saveTeam(ctx, q, a.UserID, t.UserID, eid, role, t.State, t.InvitedBy, "team.role_changed")
	})
}

// RemoveTeam also lets anyone leave. It works after the event ends, because
// revoking access must never depend on the lifecycle.
func (s *Service) RemoveTeam(ctx context.Context, a *identity.Session, eid, user, key, request string) (json.RawMessage, error) {
	if !id(user).Valid {
		return nil, ErrInvalid
	}
	return s.run(ctx, a, eid, key, "team.remove", request, user, true, func(ctx context.Context, _ pgx.Tx, q *dbgen.Queries, _ state) (any, error) {
		t, err := activeTeam(ctx, q, eid, user)
		if err != nil {
			return nil, err
		}
		if user != a.UserID {
			actor, err := roleOf(ctx, q, eid, a.UserID)
			if err != nil {
				return nil, err
			}
			if !canManageTeam(actor) || !canAssign(actor, t.Role) {
				return nil, identity.ErrNotFound
			}
		}
		return saveTeam(ctx, q, a.UserID, t.UserID, eid, t.Role, "REMOVED", t.InvitedBy, "team.removed")
	})
}
func (s *Service) RespondTeam(ctx context.Context, a *identity.Session, eid, key string, accept bool, request string) (json.RawMessage, error) {
	return s.run(ctx, a, eid, key, "team.respond", request, accept, true, func(ctx context.Context, _ pgx.Tx, q *dbgen.Queries, c state) (any, error) {
		t, err := activeTeam(ctx, q, eid, a.UserID)
		if err != nil {
			return nil, err
		}
		if t.State == "ACTIVE" {
			if accept {
				return teamMember(t), nil
			}
			return nil, ErrState
		}
		if !accept {
			return saveTeam(ctx, q, a.UserID, t.UserID, eid, t.Role, "DECLINED", t.InvitedBy, "team.declined")
		}
		if !c.plannable() {
			return nil, ErrState
		}
		return saveTeam(ctx, q, a.UserID, t.UserID, eid, t.Role, "ACTIVE", t.InvitedBy, "team.accepted")
	})
}
func (s *Service) MyTeams(ctx context.Context, a *identity.Session) (map[string]any, error) {
	if a == nil {
		return nil, identity.ErrUnauthorized
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	var out map[string]any
	err := database.InTransaction(ctx, s.pool, func(tx pgx.Tx) error {
		if err := identity.RequireCreator(ctx, tx, a); err != nil {
			return err
		}
		rows, err := dbgen.New(tx).ListMyTeams(ctx, id(a.UserID))
		out = documents(rows)
		return err
	})
	return out, err
}
