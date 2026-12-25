-- name: CanAccessParticipationExperience :one
SELECT participation.can_access($1::uuid,$2::uuid)::boolean;

-- name: ParticipationContext :one
SELECT d.document::jsonb AS document, (CASE WHEN d.visibility='PRIVATE' THEN 'INVITE' ELSE COALESCE(s.mode,'FREE') END)::text AS mode,COALESCE(s.version,1)::bigint AS settings_version,
 participation.occupied(d.id,NULL,NULL)::bigint AS confirmed_count,
 (SELECT status FROM identity.users WHERE id=d.creator_user_id)::text AS creator_status,
 participation.can_access(d.id,sqlc.arg(viewer)::uuid)::boolean AS accessible,clock_timestamp()::timestamptz AS as_of
FROM experiences.documents d LEFT JOIN participation.settings s ON s.experience_id=d.id WHERE d.id=sqlc.arg(experience_id);

-- name: GetParticipationMember :one
SELECT * FROM participation.members WHERE experience_id=$1 AND user_id=$2;

-- name: SaveParticipationMember :one
INSERT INTO participation.members(id,experience_id,user_id,interested,state,blocked)
VALUES($1,$2,$3,$4,$5,$6)
ON CONFLICT(experience_id,user_id) DO UPDATE SET interested=excluded.interested,state=excluded.state,blocked=excluded.blocked,
 version=participation.members.version+1,updated_at=clock_timestamp() RETURNING *;

-- name: SaveParticipationSettings :exec
INSERT INTO participation.settings(experience_id,mode,version) VALUES($1,$2,2)
ON CONFLICT(experience_id) DO UPDATE SET mode=excluded.mode,version=participation.settings.version+1,updated_at=clock_timestamp();

-- name: UpdateExperienceCapacity :exec
UPDATE experiences.experiences SET capacity=$2,version=version+1,updated_at=clock_timestamp() WHERE id=$1;

-- name: FindParticipationInvitee :one
SELECT u.id FROM identity.users u JOIN identity.profiles p ON p.user_id=u.id
WHERE u.status='active' AND u.onboarding_completed_at IS NOT NULL
 AND ((sqlc.narg(user_id)::uuid IS NOT NULL AND u.id=sqlc.narg(user_id)) OR (sqlc.arg(handle)::text<>'' AND p.handle=sqlc.arg(handle)));

-- name: ParticipationTargetActive :one
SELECT EXISTS(SELECT FROM identity.users WHERE id=$1 AND status='active' AND onboarding_completed_at IS NOT NULL);

-- name: ParticipationPublicPerson :one
SELECT CASE WHEN u.status='active' THEN COALESCE(p.display_name,'') ELSE 'Conta indisponível' END::text AS display_name,
 COALESCE(CASE WHEN u.status='active' THEN p.handle ELSE NULL END,'')::text AS handle
FROM identity.users u LEFT JOIN identity.profiles p ON p.user_id=u.id WHERE u.id=$1;

-- name: GetParticipationInvitation :one
SELECT * FROM participation.invitations WHERE experience_id=$1 AND invitee_user_id=$2;

-- name: FindParticipationInvitation :one
SELECT * FROM participation.invitations WHERE id=$1;

-- name: SaveParticipationInvitation :one
INSERT INTO participation.invitations(id,experience_id,invitee_user_id,sender_user_id,state,expires_at)
VALUES($1,$2,$3,$4,$5,$6)
ON CONFLICT(experience_id,invitee_user_id) DO UPDATE SET id=excluded.id,sender_user_id=excluded.sender_user_id,state=excluded.state,expires_at=excluded.expires_at,
 version=participation.invitations.version+1,updated_at=clock_timestamp() RETURNING *;

-- name: UpdateParticipationInvitation :one
UPDATE participation.invitations SET state=$2,version=version+1,updated_at=clock_timestamp() WHERE id=$1 RETURNING *;

-- name: SaveCheckinCredential :exec
INSERT INTO participation.checkin_credentials(experience_id,user_id,id,code_hash,expires_at,session_id) VALUES($1,$2,$3,$4,$5,$6)
ON CONFLICT(experience_id,user_id) DO UPDATE SET id=excluded.id,code_hash=excluded.code_hash,expires_at=excluded.expires_at,session_id=excluded.session_id,used_at=NULL;

-- name: ParticipationCredentialSessionActive :one
SELECT EXISTS(SELECT FROM identity.sessions WHERE id=$1 AND revoked_at IS NULL AND expires_at>now());

-- name: GetCheckinCredential :one
SELECT * FROM participation.checkin_credentials WHERE experience_id=$1 AND code_hash=$2 FOR UPDATE;

-- name: ConsumeCheckinCredential :exec
UPDATE participation.checkin_credentials SET used_at=clock_timestamp() WHERE id=$1;

-- name: RevokeCheckinCredential :exec
UPDATE participation.checkin_credentials SET used_at=COALESCE(used_at,clock_timestamp()) WHERE experience_id=$1 AND user_id=$2;

-- name: GetParticipationCheckin :one
SELECT * FROM participation.checkins WHERE experience_id=$1 AND user_id=$2;

-- name: SaveParticipationCheckin :one
INSERT INTO participation.checkins(id,experience_id,user_id,checked_at,checked_by) VALUES($1,$2,$3,clock_timestamp(),$4)
ON CONFLICT(experience_id,user_id) DO UPDATE SET checked_at=clock_timestamp(),checked_by=excluded.checked_by,revoked_at=NULL,revoked_by=NULL,version=participation.checkins.version+1 RETURNING *;

-- name: RevokeParticipationCheckin :one
UPDATE participation.checkins SET revoked_at=clock_timestamp(),revoked_by=$3,version=version+1 WHERE experience_id=$1 AND user_id=$2 AND revoked_at IS NULL RETURNING *;

-- name: InsertParticipationAudit :exec
INSERT INTO participation.audit(id,experience_id,actor_user_id,subject_user_id,action,resource_version,request_id,details) VALUES($1,$2,$3,$4,$5,$6,$7,$8);

-- name: ParticipationIdempotency :one
SELECT request_hash,response FROM participation.idempotency WHERE actor_user_id=$1 AND key=$2 AND expires_at>now();

-- name: SaveParticipationIdempotency :exec
INSERT INTO participation.idempotency(actor_user_id,key,request_hash,response) VALUES($1,$2,$3,$4)
ON CONFLICT(actor_user_id,key) DO UPDATE SET request_hash=excluded.request_hash,response=excluded.response,created_at=now(),expires_at=now()+interval '24 hours';

-- name: ParticipationRate :one
INSERT INTO participation.rate_limits(user_id,window_start,count) VALUES($1,date_trunc('minute',now()),1)
ON CONFLICT(user_id,window_start) DO UPDATE SET count=participation.rate_limits.count+1 RETURNING count;

-- name: ListParticipationMembers :many
SELECT jsonb_build_object('user_id',m.user_id,'display_name',CASE WHEN u.status='active' THEN p.display_name ELSE 'Conta indisponível' END,
 'handle',CASE WHEN u.status='active' THEN p.handle ELSE NULL END,'state',m.state,'interested',m.interested,'blocked',m.blocked,'version',m.version,'updated_at',m.updated_at,
 'checked_in',c.id IS NOT NULL AND c.revoked_at IS NULL,'checked_at',CASE WHEN c.revoked_at IS NULL THEN c.checked_at ELSE NULL END)::jsonb AS document
FROM participation.members m JOIN identity.users u ON u.id=m.user_id LEFT JOIN identity.profiles p ON p.user_id=m.user_id
LEFT JOIN participation.checkins c ON c.experience_id=m.experience_id AND c.user_id=m.user_id
WHERE m.experience_id=sqlc.arg(experience_id) AND (sqlc.arg(state_filter)::text='' OR m.state=sqlc.arg(state_filter))
 AND m.user_id>sqlc.arg(after_id)::uuid ORDER BY m.user_id LIMIT sqlc.arg(page_limit);

-- name: ListParticipationInvitations :many
SELECT jsonb_build_object('id',i.id,'experience_id',i.experience_id,'invitee_user_id',i.invitee_user_id,'state',i.state,
 'expires_at',i.expires_at,'version',i.version,'display_name',CASE WHEN u.status='active' THEN p.display_name ELSE 'Conta indisponível' END,
 'handle',CASE WHEN u.status='active' THEN p.handle ELSE NULL END,'expired',i.expires_at<=now())::jsonb AS document
FROM participation.invitations i JOIN identity.users u ON u.id=i.invitee_user_id LEFT JOIN identity.profiles p ON p.user_id=i.invitee_user_id
WHERE i.experience_id=sqlc.arg(experience_id) AND i.id>sqlc.arg(after_id)::uuid ORDER BY i.id LIMIT sqlc.arg(page_limit);

-- name: ListParticipationAgenda :many
WITH mine AS (
 SELECT mine_member.experience_id FROM participation.members mine_member WHERE mine_member.user_id=sqlc.arg(viewer)
 UNION SELECT mine_invite.experience_id FROM participation.invitations mine_invite WHERE mine_invite.invitee_user_id=sqlc.arg(viewer)
), entries AS (
 SELECT e.*,COALESCE(m.state,'NONE')::text AS member_state,COALESCE(m.interested,false) AS interested,COALESCE(m.blocked,false) AS blocked,
  m.updated_at AS member_updated_at,i.id AS invitation_id,i.state AS invitation_state,i.expires_at AS invitation_expires_at,
  COALESCE(c.revoked_at IS NULL AND c.id IS NOT NULL,false) AS checked_in,c.checked_at,
  participation.can_access(e.id,sqlc.arg(viewer))::boolean AS accessible,
  COALESCE(e.starts_at,m.updated_at,i.updated_at) AS actual_time,
  COALESCE(m.updated_at,i.updated_at) AS relation_time
 FROM mine JOIN experiences.experiences e ON e.id=mine.experience_id
 LEFT JOIN participation.members m ON m.experience_id=e.id AND m.user_id=sqlc.arg(viewer)
 LEFT JOIN participation.invitations i ON i.experience_id=e.id AND i.invitee_user_id=sqlc.arg(viewer)
 LEFT JOIN participation.checkins c ON c.experience_id=e.id AND c.user_id=sqlc.arg(viewer)
), selected AS (
 SELECT *,CASE WHEN accessible THEN actual_time ELSE relation_time END AS sort_time FROM entries
 WHERE (sqlc.arg(section)::text='upcoming' AND member_state='CONFIRMED' AND status='PUBLISHED' AND (ends_at IS NULL OR ends_at>now()) AND accessible)
 OR (sqlc.arg(section)='interests' AND interested AND status='PUBLISHED' AND (ends_at IS NULL OR ends_at>now()) AND accessible)
 OR (sqlc.arg(section)='pending' AND member_state='PENDING' AND status='PUBLISHED' AND (ends_at IS NULL OR ends_at>now()) AND accessible)
 OR (sqlc.arg(section)='invitations' AND invitation_state='PENDING' AND invitation_expires_at>now() AND status='PUBLISHED' AND (ends_at IS NULL OR ends_at>now()) AND accessible)
 OR (sqlc.arg(section)='history' AND (member_state IN ('DECLINED','CANCELLED','REMOVED') OR status<>'PUBLISHED' OR ends_at<=now() OR NOT accessible OR invitation_state IN ('DECLINED','REVOKED') OR invitation_expires_at<=now()))
)
SELECT jsonb_build_object('experience_id',id,'title',CASE WHEN accessible THEN title ELSE 'Experiência indisponível' END,
 'starts_at',CASE WHEN accessible THEN starts_at ELSE NULL END,'ends_at',CASE WHEN accessible THEN ends_at ELSE NULL END,
 'timezone',CASE WHEN accessible THEN timezone ELSE NULL END,'venue_name',CASE WHEN accessible AND status='PUBLISHED' THEN venue_name ELSE '' END,
 'experience_status',CASE WHEN accessible THEN status ELSE 'UNAVAILABLE' END,'accessible',accessible,'state',member_state,'interested',interested,
 'effective_state',CASE WHEN NOT accessible THEN 'UNAVAILABLE' WHEN status<>'PUBLISHED' THEN 'EXPERIENCE_'||status WHEN ends_at<=now() THEN 'ENDED' ELSE member_state END,
 'invitation_id',invitation_id,'invitation_state',invitation_state,'invitation_expires_at',invitation_expires_at,
 'checked_in',checked_in AND accessible AND status='PUBLISHED' AND member_state='CONFIRMED',
 'external_ticket',accessible AND external_ticket_url IS NOT NULL,'sort_time',sort_time)::jsonb AS document
FROM selected WHERE (sort_time,id)>(sqlc.arg(after_time)::timestamptz,sqlc.arg(after_id)::uuid)
ORDER BY sort_time,id LIMIT sqlc.arg(page_limit);

-- name: CleanupParticipationTechnical :exec
DELETE FROM participation.idempotency WHERE (actor_user_id,key) IN (SELECT actor_user_id,key FROM participation.idempotency WHERE expires_at<=now() ORDER BY expires_at LIMIT 500);
-- name: CleanupParticipationCredentials :exec
DELETE FROM participation.checkin_credentials WHERE id IN (SELECT id FROM participation.checkin_credentials WHERE expires_at<now()-interval '1 day' ORDER BY expires_at LIMIT 500);
-- name: CleanupParticipationRates :exec
DELETE FROM participation.rate_limits WHERE (user_id,window_start) IN (SELECT user_id,window_start FROM participation.rate_limits WHERE window_start<now()-interval '2 days' ORDER BY window_start LIMIT 500);
-- name: CleanupParticipationAudit :exec
DELETE FROM participation.audit WHERE id IN (SELECT id FROM participation.audit WHERE created_at<now()-interval '180 days' ORDER BY created_at,id LIMIT 500);

-- Guest list, moments and team (ADR 0015).
-- name: ParticipationRole :one
SELECT COALESCE(participation.team_role(sqlc.arg(experience_id)::uuid,sqlc.arg(viewer)::uuid),'')::text;

-- name: GetTeamMember :one
SELECT * FROM participation.team WHERE experience_id=$1 AND user_id=$2;

-- name: SaveTeamMember :one
INSERT INTO participation.team(experience_id,user_id,role,state,invited_by) VALUES($1,$2,$3,$4,$5)
ON CONFLICT(experience_id,user_id) DO UPDATE SET role=excluded.role,state=excluded.state,invited_by=excluded.invited_by,
 version=participation.team.version+1,updated_at=clock_timestamp() RETURNING *;

-- name: CountTeam :one
SELECT count(*) FROM participation.team WHERE experience_id=$1 AND state IN ('INVITED','ACTIVE');

-- name: ListTeam :many
SELECT jsonb_build_object('user_id',t.user_id,'role',t.role,'state',t.state,'version',t.version,'updated_at',t.updated_at,
 'display_name',CASE WHEN u.status='active' THEN COALESCE(p.display_name,'') ELSE 'Conta indisponível' END,
 'handle',CASE WHEN u.status='active' THEN p.handle ELSE NULL END)::jsonb AS document
FROM participation.team t JOIN identity.users u ON u.id=t.user_id LEFT JOIN identity.profiles p ON p.user_id=t.user_id
WHERE t.experience_id=$1 AND t.state IN ('INVITED','ACTIVE') ORDER BY t.created_at,t.user_id;

-- name: ListMyTeams :many
SELECT jsonb_build_object('experience_id',e.id,'title',e.title,'status',e.status,'starts_at',e.starts_at,'timezone',e.timezone,
 'role',t.role,'state',t.state,'version',t.version)::jsonb AS document
FROM participation.team t JOIN experiences.experiences e ON e.id=t.experience_id
WHERE t.user_id=sqlc.arg(viewer) AND t.state IN ('INVITED','ACTIVE') AND e.status<>'ARCHIVED' AND participation.can_access(e.id,sqlc.arg(viewer))
ORDER BY t.updated_at DESC,e.id LIMIT 100;

-- name: InsertMoment :one
INSERT INTO participation.moments(id,experience_id,main,title,position,starts_at,ends_at,timezone,venue_name,address,point)
VALUES(sqlc.arg(id),sqlc.arg(experience_id),sqlc.arg(main),sqlc.arg(title),sqlc.arg(position),sqlc.narg(starts_at),sqlc.narg(ends_at),sqlc.narg(timezone),sqlc.arg(venue_name),sqlc.arg(address),
 CASE WHEN sqlc.narg(longitude)::float8 IS NULL THEN NULL ELSE ST_SetSRID(ST_MakePoint(sqlc.narg(longitude)::float8,sqlc.narg(latitude)::float8),4326)::geography END) RETURNING id,version;

-- name: UpdateMoment :one
UPDATE participation.moments SET title=sqlc.arg(title),position=sqlc.arg(position),starts_at=sqlc.narg(starts_at),ends_at=sqlc.narg(ends_at),timezone=sqlc.narg(timezone),
 venue_name=sqlc.arg(venue_name),address=sqlc.arg(address),
 point=CASE WHEN sqlc.narg(longitude)::float8 IS NULL THEN NULL ELSE ST_SetSRID(ST_MakePoint(sqlc.narg(longitude)::float8,sqlc.narg(latitude)::float8),4326)::geography END,
 version=version+1,updated_at=clock_timestamp() WHERE id=sqlc.arg(id) AND experience_id=sqlc.arg(experience_id) RETURNING id,version;

-- name: DeleteMoment :exec
DELETE FROM participation.moments WHERE id=$1 AND experience_id=$2 AND NOT main;

-- name: MomentIsOnlyOneOfSomeParty :one
SELECT EXISTS(SELECT FROM participation.party_moments a WHERE a.moment_id=$1
 AND NOT EXISTS(SELECT FROM participation.party_moments b WHERE b.party_id=a.party_id AND b.moment_id<>a.moment_id));

-- name: ListMoments :many
SELECT jsonb_build_object('id',m.id,'main',m.main,'title',m.title,'position',m.position,'version',m.version,
 'starts_at',CASE WHEN m.main THEN e.starts_at ELSE m.starts_at END,'ends_at',CASE WHEN m.main THEN e.ends_at ELSE m.ends_at END,
 'timezone',CASE WHEN m.main THEN e.timezone ELSE m.timezone END,'venue_name',CASE WHEN m.main THEN e.venue_name ELSE m.venue_name END,
 'address',CASE WHEN m.main THEN e.address ELSE m.address END,
 'location',CASE WHEN m.main THEN d.document->'location' WHEN m.point IS NULL THEN NULL ELSE
  jsonb_build_object('latitude',round(ST_Y(m.point::geometry)::numeric,6),'longitude',round(ST_X(m.point::geometry)::numeric,6)) END)::jsonb AS document
FROM participation.moments m JOIN experiences.experiences e ON e.id=m.experience_id JOIN experiences.documents d ON d.id=e.id
WHERE m.experience_id=sqlc.arg(experience_id)
 AND (sqlc.narg(party_id)::uuid IS NULL OR EXISTS(SELECT FROM participation.party_moments pm WHERE pm.party_id=sqlc.narg(party_id) AND pm.moment_id=m.id))
ORDER BY m.main DESC,m.position,m.id;

-- name: InsertParty :one
INSERT INTO participation.parties(id,experience_id,label,group_label,seats,contact_phone,contact_email,respond_by,created_by)
VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING *;

-- name: UpdateParty :one
UPDATE participation.parties SET label=$3,group_label=$4,seats=$5,contact_phone=$6,contact_email=$7,respond_by=$8,
 version=version+1,updated_at=clock_timestamp() WHERE id=$1 AND experience_id=$2 RETURNING *;

-- name: TouchParty :one
UPDATE participation.parties SET version=version+1,updated_at=clock_timestamp(),last_reply_at=clock_timestamp() WHERE id=$1 RETURNING *;

-- name: BumpParty :one
UPDATE participation.parties SET version=version+1,updated_at=clock_timestamp() WHERE id=$1 RETURNING *;

-- name: RotatePartyLink :one
UPDATE participation.parties SET link_version=link_version+1,version=version+1,updated_at=clock_timestamp() WHERE id=$1 RETURNING *;

-- name: GetParty :one
SELECT * FROM participation.parties WHERE id=$1;

-- name: DeleteParty :exec
DELETE FROM participation.parties WHERE id=$1;

-- name: AddPartyMoment :exec
INSERT INTO participation.party_moments(party_id,moment_id,experience_id) VALUES($1,$2,$3) ON CONFLICT DO NOTHING;

-- name: KeepPartyMoments :exec
DELETE FROM participation.party_moments WHERE party_id=$1 AND moment_id<>ALL(sqlc.arg(keep)::uuid[]);

-- name: CountExperienceGuests :one
SELECT count(*) FROM participation.guests WHERE experience_id=$1;

-- name: ListPartyGuests :many
SELECT * FROM participation.guests WHERE party_id=$1 ORDER BY id;

-- name: InsertGuest :one
INSERT INTO participation.guests(id,party_id,experience_id,name,age_group,added_by) VALUES($1,$2,$3,$4,$5,$6) RETURNING *;

-- name: UpdateGuest :exec
UPDATE participation.guests SET name=$2,age_group=$3,version=version+1,updated_at=clock_timestamp() WHERE id=$1;

-- name: LinkGuest :exec
UPDATE participation.guests SET user_id=$2,version=version+1,updated_at=clock_timestamp() WHERE id=$1;

-- name: DeleteGuest :exec
DELETE FROM participation.guests WHERE id=$1;

-- name: GetLinkedGuest :one
SELECT * FROM participation.guests WHERE experience_id=$1 AND user_id=$2;

-- name: SaveReply :exec
INSERT INTO participation.replies(guest_id,party_id,moment_id,answer,answered_by) VALUES($1,$2,$3,$4,$5)
ON CONFLICT(guest_id,moment_id) DO UPDATE SET answer=excluded.answer,reconfirm=false,answered_by=excluded.answered_by,answered_at=clock_timestamp();

-- name: GuestMainAnswer :one
SELECT COALESCE((SELECT r.answer FROM participation.replies r JOIN participation.moments m ON m.id=r.moment_id AND m.main WHERE r.guest_id=$1),'')::text;

-- Keeps the linked guest's main answer equal to a confirmed participation.
-- name: ConfirmLinkedGuestReply :exec
INSERT INTO participation.replies(guest_id,party_id,moment_id,answer,answered_by)
SELECT g.id,g.party_id,m.id,'GOING','GUEST' FROM participation.guests g
JOIN participation.moments m ON m.experience_id=g.experience_id AND m.main
JOIN participation.party_moments pm ON pm.party_id=g.party_id AND pm.moment_id=m.id
WHERE g.experience_id=sqlc.arg(experience_id) AND g.user_id=sqlc.arg(user_id)
ON CONFLICT(guest_id,moment_id) DO UPDATE SET answer=excluded.answer,reconfirm=false,answered_by=excluded.answered_by,answered_at=clock_timestamp()
WHERE participation.replies.answer<>excluded.answer;

-- Leaving only undoes GOING: MAYBE and DECLINED are already not attending.
-- name: WithdrawLinkedGuestReply :exec
UPDATE participation.replies SET answer='DECLINED',reconfirm=false,answered_by='GUEST',answered_at=clock_timestamp()
WHERE answer='GOING' AND guest_id=(SELECT g.id FROM participation.guests g WHERE g.experience_id=sqlc.arg(experience_id) AND g.user_id=sqlc.arg(user_id))
 AND moment_id=(SELECT m.id FROM participation.moments m WHERE m.experience_id=sqlc.arg(experience_id) AND m.main);

-- name: RevokeBlockedTeamMember :exec
UPDATE participation.team SET state='REMOVED',version=version+1,updated_at=clock_timestamp() WHERE experience_id=$1 AND user_id=$2 AND state IN ('INVITED','ACTIVE');

-- name: AskReconfirmation :exec
UPDATE participation.replies SET reconfirm=true WHERE answer IN ('GOING','MAYBE')
 AND moment_id=(SELECT m.id FROM participation.moments m WHERE m.experience_id=$1 AND m.main);

-- name: ListParties :many
SELECT jsonb_build_object('id',p.id,'label',p.label,'group_label',p.group_label,'seats',p.seats,
 'contact_phone',CASE WHEN sqlc.arg(contacts)::boolean THEN p.contact_phone ELSE NULL END,
 'contact_email',CASE WHEN sqlc.arg(contacts) THEN p.contact_email ELSE NULL END,
 'respond_by',p.respond_by,'last_reply_at',p.last_reply_at,'version',p.version,
 'moment_ids',(SELECT COALESCE(jsonb_agg(pm.moment_id ORDER BY m.main DESC,m.position,m.id),'[]') FROM participation.party_moments pm JOIN participation.moments m ON m.id=pm.moment_id WHERE pm.party_id=p.id),
 'guests',(SELECT COALESCE(jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'age_group',g.age_group,'added_by',g.added_by,'linked',g.user_id IS NOT NULL,
  'replies',(SELECT COALESCE(jsonb_agg(jsonb_build_object('moment_id',r.moment_id,'answer',r.answer,'reconfirm',r.reconfirm,'answered_by',r.answered_by,'answered_at',r.answered_at) ORDER BY m.main DESC,m.position,m.id),'[]')
   FROM participation.replies r JOIN participation.moments m ON m.id=r.moment_id WHERE r.guest_id=g.id)) ORDER BY g.id),'[]') FROM participation.guests g WHERE g.party_id=p.id))::jsonb AS document
FROM participation.parties p WHERE p.experience_id=sqlc.arg(experience_id) AND p.id>sqlc.arg(after_id)::uuid
 AND (sqlc.narg(only_id)::uuid IS NULL OR p.id=sqlc.narg(only_id))
 AND (sqlc.arg(group_filter)::text='' OR p.group_label=sqlc.arg(group_filter))
 AND (sqlc.arg(answer_filter)::text='' OR EXISTS(SELECT FROM participation.guests g JOIN participation.party_moments pm ON pm.party_id=g.party_id
  LEFT JOIN participation.replies r ON r.guest_id=g.id AND r.moment_id=pm.moment_id
  WHERE g.party_id=p.id AND CASE sqlc.arg(answer_filter) WHEN 'PENDING' THEN r.guest_id IS NULL WHEN 'RECONFIRM' THEN COALESCE(r.reconfirm,false) ELSE r.answer=sqlc.arg(answer_filter) END))
 AND (sqlc.arg(search)::text='' OR strpos(participation.plain(p.label),participation.plain(sqlc.arg(search)))>0
  OR EXISTS(SELECT FROM participation.guests s WHERE s.party_id=p.id AND strpos(participation.plain(s.name),participation.plain(sqlc.arg(search)))>0))
ORDER BY p.id LIMIT sqlc.arg(page_limit);

-- name: GuestListSummary :one
SELECT jsonb_build_object('parties',(SELECT count(*) FROM participation.parties a1 WHERE a1.experience_id=sqlc.arg(experience_id)),
 'seats',(SELECT COALESCE(sum(a2.seats),0) FROM participation.parties a2 WHERE a2.experience_id=sqlc.arg(experience_id)),
 'guests',(SELECT count(*) FROM participation.guests a3 WHERE a3.experience_id=sqlc.arg(experience_id)),
 'children',(SELECT count(*) FROM participation.guests a4 WHERE a4.experience_id=sqlc.arg(experience_id) AND a4.age_group='CHILD'),
 'groups',(SELECT COALESCE(jsonb_agg(x.group_label ORDER BY x.group_label),'[]') FROM (SELECT DISTINCT a5.group_label FROM participation.parties a5 WHERE a5.experience_id=sqlc.arg(experience_id) AND a5.group_label<>'') x),
 'moments',(SELECT COALESCE(jsonb_agg(jsonb_build_object('moment_id',m.id,'title',m.title,'main',m.main,'invited',c.invited,'going',c.going,'maybe',c.maybe,'declined',c.declined,
  'pending',c.invited-c.going-c.maybe-c.declined,'reconfirm',c.reconfirm) ORDER BY m.main DESC,m.position,m.id),'[]')
  FROM participation.moments m CROSS JOIN LATERAL (SELECT count(*) AS invited,count(*) FILTER(WHERE r.answer='GOING') AS going,count(*) FILTER(WHERE r.answer='MAYBE') AS maybe,
   count(*) FILTER(WHERE r.answer='DECLINED') AS declined,count(*) FILTER(WHERE r.reconfirm) AS reconfirm
   FROM participation.party_moments pm JOIN participation.guests g ON g.party_id=pm.party_id LEFT JOIN participation.replies r ON r.guest_id=g.id AND r.moment_id=m.id WHERE pm.moment_id=m.id) c
  WHERE m.experience_id=sqlc.arg(experience_id)))::jsonb AS document;

-- name: InsertListAudit :exec
INSERT INTO participation.list_audit(id,experience_id,actor_kind,actor_user_id,resource_id,action,resource_version,state,request_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9);

-- name: CleanupParticipationListAudit :exec
DELETE FROM participation.list_audit WHERE id IN (SELECT id FROM participation.list_audit WHERE created_at<now()-interval '180 days' ORDER BY created_at,id LIMIT 500);

-- Door (ADR 0016).
-- name: GetGuest :one
SELECT * FROM participation.guests WHERE id=$1;

-- The first mark wins: a second one keeps who arrived and when.
-- name: SaveArrival :execrows
INSERT INTO participation.arrivals(guest_id,party_id,moment_id,recorded_by) VALUES($1,$2,$3,$4) ON CONFLICT DO NOTHING;

-- name: DeleteArrival :execrows
DELETE FROM participation.arrivals WHERE guest_id=$1 AND moment_id=$2;

-- Presence of the account and of its name on the list are the same fact.
-- name: ArriveLinkedGuest :exec
INSERT INTO participation.arrivals(guest_id,party_id,moment_id,arrived_at,recorded_by)
SELECT g.id,g.party_id,m.id,c.checked_at,c.checked_by FROM participation.checkins c
JOIN participation.guests g ON g.experience_id=c.experience_id AND g.user_id=c.user_id
JOIN participation.moments m ON m.experience_id=c.experience_id AND m.main
JOIN participation.party_moments pm ON pm.party_id=g.party_id AND pm.moment_id=m.id
WHERE c.experience_id=$1 AND c.user_id=$2 AND c.revoked_at IS NULL ON CONFLICT DO NOTHING;

-- name: DeleteLinkedArrival :exec
DELETE FROM participation.arrivals a USING participation.guests g,participation.moments m
WHERE a.guest_id=g.id AND a.moment_id=m.id AND m.main AND m.experience_id=g.experience_id AND g.experience_id=$1 AND g.user_id=$2;

-- One entry per invitation and one per confirmed account that is not on the list
-- of the main moment. Never contacts.
-- name: ListDoor :many
WITH entries AS (
 SELECT 'PARTY'::text AS kind,p.id,p.label,p.group_label,NULL::text AS handle,
  GREATEST(p.seats-(SELECT count(*) FROM participation.guests n WHERE n.party_id=p.id),0) AS open_seats,
  (SELECT COALESCE(jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'age_group',g.age_group,'linked',g.user_id IS NOT NULL,'answer',r.answer,'arrived_at',a.arrived_at,
   'blocked',COALESCE((SELECT b.blocked FROM participation.members b WHERE b.experience_id=g.experience_id AND b.user_id=g.user_id),false)) ORDER BY g.id),'[]')
   FROM participation.guests g LEFT JOIN participation.replies r ON r.guest_id=g.id AND r.moment_id=pm.moment_id
   LEFT JOIN participation.arrivals a ON a.guest_id=g.id AND a.moment_id=pm.moment_id WHERE g.party_id=p.id) AS people
 FROM participation.party_moments pm JOIN participation.parties p ON p.id=pm.party_id
 WHERE pm.moment_id=sqlc.narg(moment_id)::uuid AND p.experience_id=sqlc.arg(experience_id)
 UNION ALL
 SELECT 'ACCOUNT',m.user_id,COALESCE(CASE WHEN u.status='active' THEN i.display_name END,'Conta indisponível'),'',CASE WHEN u.status='active' THEN i.handle END,0,
  jsonb_build_array(jsonb_build_object('id',m.user_id,'name',COALESCE(CASE WHEN u.status='active' THEN i.display_name END,'Conta indisponível'),'age_group','ADULT','linked',true,'answer','GOING',
   'arrived_at',(SELECT c.checked_at FROM participation.checkins c WHERE c.experience_id=m.experience_id AND c.user_id=m.user_id AND c.revoked_at IS NULL),'blocked',m.blocked))
 FROM participation.members m JOIN identity.users u ON u.id=m.user_id LEFT JOIN identity.profiles i ON i.user_id=m.user_id
 WHERE sqlc.arg(accounts)::boolean AND m.experience_id=sqlc.arg(experience_id) AND m.state='CONFIRMED'
  AND NOT EXISTS(SELECT FROM participation.guests l JOIN participation.party_moments lm ON lm.party_id=l.party_id AND lm.moment_id=sqlc.narg(moment_id)
   WHERE l.experience_id=m.experience_id AND l.user_id=m.user_id)
), ordered AS (SELECT x.*,participation.plain(x.label) AS sort_key FROM entries x)
SELECT jsonb_build_object('id',o.id,'kind',o.kind,'label',o.label,'group_label',o.group_label,'handle',o.handle,'open_seats',o.open_seats,'people',o.people,'sort_key',o.sort_key)::jsonb AS document
FROM ordered o WHERE (sqlc.narg(only_id)::uuid IS NULL OR o.id=sqlc.narg(only_id))
 AND (o.sort_key,o.id)>(sqlc.arg(after_key)::text,sqlc.arg(after_id)::uuid)
 AND CASE sqlc.arg(status_filter)::text WHEN 'WAITING' THEN jsonb_path_exists(o.people,'$[*] ? (@.answer=="GOING" && @.arrived_at==null)')
  WHEN 'ARRIVED' THEN jsonb_path_exists(o.people,'$[*] ? (@.arrived_at!=null)') ELSE true END
 AND (sqlc.arg(search)::text='' OR strpos(o.sort_key,participation.plain(sqlc.arg(search)))>0 OR strpos(COALESCE(o.handle,''),participation.plain(sqlc.arg(search)))>0
  OR EXISTS(SELECT FROM jsonb_array_elements(o.people) s WHERE strpos(participation.plain(s->>'name'),participation.plain(sqlc.arg(search)))>0))
ORDER BY o.sort_key,o.id LIMIT sqlc.arg(page_limit);

-- name: DoorTotals :many
SELECT m.id,count(g.id) AS invited,count(*) FILTER(WHERE r.answer='GOING') AS expected,count(a.guest_id) AS arrived,
 count(*) FILTER(WHERE r.answer='GOING' AND a.guest_id IS NULL) AS waiting
FROM participation.moments m LEFT JOIN participation.party_moments pm ON pm.moment_id=m.id LEFT JOIN participation.guests g ON g.party_id=pm.party_id
LEFT JOIN participation.replies r ON r.guest_id=g.id AND r.moment_id=m.id LEFT JOIN participation.arrivals a ON a.guest_id=g.id AND a.moment_id=m.id
WHERE m.experience_id=$1 GROUP BY m.id;

-- name: DoorAccountTotals :one
SELECT count(*) AS expected,count(c.id) AS arrived FROM participation.members m
LEFT JOIN participation.checkins c ON c.experience_id=m.experience_id AND c.user_id=m.user_id AND c.revoked_at IS NULL
WHERE m.experience_id=$1 AND m.state='CONFIRMED' AND NOT EXISTS(SELECT FROM participation.guests l
 JOIN participation.party_moments lm ON lm.party_id=l.party_id JOIN participation.moments main ON main.id=lm.moment_id AND main.main
 WHERE l.experience_id=m.experience_id AND l.user_id=m.user_id);
