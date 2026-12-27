-- PostgreSQL 16. Run once as the migration owner. Pre-create the NOLOGIN
-- role koffice_service. It receives EXECUTE privileges only, never table DML.
BEGIN;
CREATE SCHEMA koffice;
REVOKE ALL ON SCHEMA koffice FROM PUBLIC;
SET LOCAL search_path = pg_catalog, koffice, pg_temp;

CREATE DOMAIN koffice.identifier AS text NOT NULL
    CHECK (VALUE ~ '^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,127}$');
CREATE DOMAIN koffice.digest AS text NOT NULL CHECK (VALUE ~ '^[a-f0-9]{64}$');

-- Only a provisioning administrator may bind database login identities.
CREATE TABLE koffice.principals (
    login name NOT NULL, tenant identifier, actor identifier,
    can_create boolean NOT NULL DEFAULT false,
    PRIMARY KEY (login, tenant, actor)
);
CREATE TABLE koffice.documents (
    tenant identifier, doc identifier,
    head bigint NOT NULL DEFAULT 0 CHECK (head >= 0),
    released bigint CHECK (released BETWEEN 0 AND head),
    acl_epoch bigint NOT NULL DEFAULT 0,
    PRIMARY KEY (tenant, doc)
);
CREATE TABLE koffice.members (
    tenant identifier, doc identifier, actor identifier,
    access text NOT NULL CHECK (access IN ('owner', 'editor', 'reviewer', 'viewer')),
    PRIMARY KEY (tenant, doc, actor),
    FOREIGN KEY (tenant, doc) REFERENCES koffice.documents
);
CREATE UNIQUE INDEX one_owner ON koffice.members (tenant, doc) WHERE access = 'owner';

-- A versioned object must already exist. The trusted gateway checks the
-- object bytes before calling the database. Never write credentials here.
CREATE TABLE koffice.objects (
    object_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant identifier, doc identifier,
    bucket text NOT NULL CHECK (bucket ~ '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$'),
    object_key text NOT NULL,
    version_id text NOT NULL CHECK (octet_length(version_id) BETWEEN 1 AND 1024
                                     AND version_id <> 'null' AND version_id !~ '[[:cntrl:]]'),
    sha256 digest, byte_count bigint NOT NULL CHECK (byte_count > 0),
    CHECK (object_key = tenant || '/' || doc || '/' || sha256),
    UNIQUE (bucket, object_key, version_id),
    UNIQUE (tenant, doc, object_id),
    FOREIGN KEY (tenant, doc) REFERENCES koffice.documents
);

-- The audit entry doubles as the exact, durable receipt. Only the whitelisted
-- command metadata is stored. No OOXML bytes, credentials or prompts.
CREATE TABLE koffice.audit (
    tenant identifier, doc identifier, operation_id identifier, actor identifier,
    action text NOT NULL, payload jsonb NOT NULL, revision bigint NOT NULL,
    event_id bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
    recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (tenant, doc, operation_id),
    FOREIGN KEY (tenant, doc) REFERENCES koffice.documents
);
CREATE TABLE koffice.revisions (
    tenant identifier, doc identifier, revision bigint NOT NULL CHECK (revision >= 0),
    operation_id identifier, object_id bigint NOT NULL,
    PRIMARY KEY (tenant, doc, revision),
    UNIQUE (tenant, doc, operation_id),
    FOREIGN KEY (tenant, doc, object_id) REFERENCES koffice.objects (tenant, doc, object_id),
    FOREIGN KEY (tenant, doc, operation_id) REFERENCES koffice.audit DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE koffice.documents
    ADD FOREIGN KEY (tenant, doc, head) REFERENCES koffice.revisions DEFERRABLE INITIALLY DEFERRED,
    ADD FOREIGN KEY (tenant, doc, released) REFERENCES koffice.revisions DEFERRABLE INITIALLY DEFERRED;
CREATE TABLE koffice.reviews (
    tenant identifier, doc identifier, request_id identifier,
    purpose text NOT NULL CHECK (purpose IN ('request_ai', 'request_publish')),
    requester identifier, reviewer identifier, CHECK (requester <> reviewer),
    base bigint NOT NULL, acl_epoch bigint NOT NULL, expires_ms bigint NOT NULL,
    binding digest, object_id bigint NOT NULL,
    PRIMARY KEY (tenant, doc, request_id),
    FOREIGN KEY (tenant, doc, base) REFERENCES koffice.revisions,
    FOREIGN KEY (tenant, doc, object_id) REFERENCES koffice.objects (tenant, doc, object_id),
    FOREIGN KEY (tenant, doc, request_id) REFERENCES koffice.audit DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX one_decision ON koffice.audit (tenant, doc, (payload->>'review'))
    WHERE action IN ('approve','reject');
CREATE UNIQUE INDEX one_execution ON koffice.audit (tenant, doc, (payload->>'review'))
    WHERE action IN ('apply_ai','publish');

CREATE FUNCTION koffice.keys_match(body jsonb, VARIADIC fields text[]) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT coalesce(jsonb_typeof(body) = 'object' AND body ?& fields
                    AND body - fields = '{}'::jsonb AND jsonb_strip_nulls(body) = body, false)
$$;

CREATE FUNCTION koffice.register_object(t text, d text, obj jsonb) RETURNS bigint
LANGUAGE plpgsql SET search_path = pg_catalog, koffice, pg_temp AS $$
DECLARE ref bigint;
BEGIN
    IF NOT keys_match(obj, 'bucket','key','version_id','sha256','bytes') OR
       jsonb_typeof(obj->'bytes') <> 'number' OR
       EXISTS (SELECT FROM jsonb_each(obj) WHERE key <> 'bytes' AND jsonb_typeof(value) <> 'string') THEN
        RAISE EXCEPTION 'invalid_object';
    END IF;
    INSERT INTO objects (tenant, doc, bucket, object_key, version_id, sha256, byte_count)
        VALUES (t, d, obj->>'bucket', obj->>'key', obj->>'version_id', obj->>'sha256', (obj->>'bytes')::bigint)
        ON CONFLICT (bucket, object_key, version_id) DO NOTHING RETURNING object_id INTO ref;
    IF ref IS NULL THEN
        SELECT object_id INTO ref FROM objects WHERE tenant=t AND doc=d AND bucket=obj->>'bucket'
            AND object_key=obj->>'key' AND version_id=obj->>'version_id' AND sha256=obj->>'sha256'
            AND byte_count=(obj->>'bytes')::bigint;
        IF NOT FOUND THEN RAISE EXCEPTION 'object_conflict'; END IF;
    END IF;
    RETURN ref;
END $$;

CREATE FUNCTION koffice.access_for(t text, d text, who text) RETURNS text
LANGUAGE sql STABLE SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT m.access FROM members m JOIN principals p USING (tenant, actor)
    WHERE m.tenant=t AND m.doc=d AND m.actor=who AND p.login=session_user
$$;

CREATE FUNCTION koffice.submit(t identifier, d identifier, who identifier, op identifier,
                               verb text, body jsonb) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, koffice, pg_temp AS $$
DECLARE
    allowed boolean;
    created boolean := false;
    permission text;
    state documents%ROWTYPE;
    previous audit%ROWTYPE;
    req reviews%ROWTYPE;
    ref bigint;
    now_ms bigint;
    target text;
    member_role text;
    valid boolean;
BEGIN
    SELECT can_create INTO allowed FROM principals
        WHERE login=session_user AND tenant=t AND actor=who FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'forbidden'; END IF;
    IF verb = 'create' AND allowed THEN
        INSERT INTO documents (tenant,doc) VALUES (t,d) ON CONFLICT DO NOTHING;
        created := FOUND;
        IF created THEN INSERT INTO members VALUES (t,d,who,'owner'); END IF;
    END IF;
    -- The document row serializes all writes, including ACL changes and approval.
    SELECT * INTO state FROM documents WHERE tenant=t AND doc=d FOR UPDATE;
    permission := access_for(t,d,who);
    IF permission IS NULL OR permission = 'viewer' THEN RAISE EXCEPTION 'forbidden'; END IF;
    -- Replays are authorized again, but return the original receipt even after
    -- later writes, expiry or publication. A changed payload is never a replay.
    valid := CASE verb
        WHEN 'create' THEN permission='owner' AND allowed
        WHEN 'member' THEN permission='owner'
        WHEN 'edit' THEN permission IN ('owner','editor')
        WHEN 'request_ai' THEN permission IN ('owner','editor')
        WHEN 'request_publish' THEN permission='owner'
        WHEN 'approve' THEN permission='reviewer'
        WHEN 'reject' THEN permission='reviewer'
        WHEN 'apply_ai' THEN permission IN ('owner','editor')
        WHEN 'publish' THEN permission='owner'
        ELSE false END;
    IF NOT valid THEN RAISE EXCEPTION 'forbidden'; END IF;
    SELECT * INTO previous FROM audit WHERE tenant=t AND doc=d AND operation_id=op;
    IF FOUND THEN
        IF previous.actor<>who OR previous.action<>verb OR previous.payload IS DISTINCT FROM body THEN
            RAISE EXCEPTION 'operation_conflict';
        END IF;
        RETURN previous.revision;
    END IF;

    valid := CASE verb
        WHEN 'create' THEN keys_match(body,'object')
        WHEN 'member' THEN keys_match(body,'member','role')
        WHEN 'edit' THEN keys_match(body,'base','digest','object')
        WHEN 'request_ai' THEN keys_match(body,'base','digest','object','reviewer','expires_ms')
        WHEN 'request_publish' THEN keys_match(body,'base','digest','reviewer','expires_ms')
        ELSE keys_match(body,'review','digest') END;
    IF NOT valid OR EXISTS (
        SELECT FROM jsonb_each(body) WHERE jsonb_typeof(value) <> CASE
            WHEN key IN ('base','expires_ms') THEN 'number'
            WHEN key='object' THEN 'object' ELSE 'string' END
    ) OR (body ? 'digest' AND (body->>'digest') !~ '^[a-f0-9]{64}$') THEN
        RAISE EXCEPTION 'invalid_payload';
    END IF;
    IF body ? 'base' AND (body->>'base')::bigint <> state.head THEN RAISE EXCEPTION 'stale_revision'; END IF;

    IF verb = 'member' THEN
        target := (body->>'member')::identifier;
        member_role := body->>'role';
        IF target=who OR member_role NOT IN ('editor','reviewer','viewer','none') THEN
            RAISE EXCEPTION 'invalid_member';
        END IF;
        IF member_role = 'none' THEN
            DELETE FROM members WHERE tenant=t AND doc=d AND actor=target;
        ELSE
            INSERT INTO members VALUES (t,d,target,member_role)
                ON CONFLICT (tenant,doc,actor) DO UPDATE SET access=excluded.access;
        END IF;
        UPDATE documents SET acl_epoch=acl_epoch+1 WHERE tenant=t AND doc=d;
    ELSIF verb IN ('create','edit') THEN
        IF verb='create' AND NOT created THEN RAISE EXCEPTION 'document_exists'; END IF;
        ref := register_object(t,d,body->'object');
    ELSIF verb IN ('request_ai','request_publish') THEN
        target := body->>'reviewer';
        IF target = who OR NOT EXISTS (
            SELECT FROM members WHERE tenant=t AND doc=d AND actor=target AND access='reviewer'
        ) THEN RAISE EXCEPTION 'invalid_reviewer'; END IF;
        IF verb='request_ai' THEN
            ref := register_object(t,d,body->'object');
        ELSE
            SELECT r.object_id INTO ref FROM revisions r JOIN objects o USING (tenant,doc,object_id)
                WHERE r.tenant=t AND r.doc=d AND r.revision=state.head AND o.sha256=body->>'digest';
            IF NOT FOUND THEN RAISE EXCEPTION 'wrong_release_digest'; END IF;
        END IF;
        now_ms := floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint;
        IF (body->>'expires_ms')::bigint NOT BETWEEN now_ms+1 AND now_ms+3600000 THEN
            RAISE EXCEPTION 'invalid_expiry';
        END IF;
        INSERT INTO reviews VALUES (t,d,op,verb,who,target,state.head,state.acl_epoch,
                                    (body->>'expires_ms')::bigint,body->>'digest',ref);
    ELSE
        SELECT * INTO req FROM reviews WHERE tenant=t AND doc=d AND request_id=body->>'review';
        IF NOT FOUND OR req.binding<>body->>'digest' OR req.base<>state.head OR
           req.acl_epoch<>state.acl_epoch OR
           req.expires_ms <= floor(extract(epoch FROM clock_timestamp()) * 1000) THEN
            RAISE EXCEPTION 'invalid_review';
        END IF;
        IF verb IN ('approve','reject') THEN
            IF req.reviewer<>who THEN RAISE EXCEPTION 'wrong_reviewer'; END IF;
        ELSE
            IF req.requester<>who OR
               (verb='apply_ai')<>(req.purpose='request_ai') OR NOT EXISTS (
                   SELECT FROM audit WHERE tenant=t AND doc=d AND action='approve'
                       AND payload->>'review'=req.request_id AND actor=req.reviewer
               ) THEN RAISE EXCEPTION 'approval_required'; END IF;
            IF verb='apply_ai' THEN
                ref := req.object_id;
            ELSE
                IF state.released=state.head THEN RAISE EXCEPTION 'already_published'; END IF;
                UPDATE documents SET released=head WHERE tenant=t AND doc=d;
            END IF;
        END IF;
    END IF;
    IF verb IN ('create','edit','apply_ai') THEN
        IF verb<>'create' THEN
            UPDATE documents SET head=head+1 WHERE tenant=t AND doc=d RETURNING head INTO state.head;
        END IF;
        INSERT INTO revisions VALUES (t,d,state.head,op,ref);
    END IF;
    INSERT INTO audit (tenant,doc,operation_id,actor,action,payload,revision)
        VALUES (t,d,op,who,verb,body,state.head);
    RETURN state.head;
END $$;

-- Both reads are side-effect free. An absent or inaccessible receipt returns
-- NULL and must never be interpreted as authorization to repeat another write.
CREATE FUNCTION koffice.receipt(t identifier, d identifier, who identifier, op identifier) RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT revision FROM audit WHERE tenant=t AND doc=d AND actor=who AND operation_id=op
        AND access_for(t,d,who) IN ('owner','editor','reviewer')
$$;
CREATE FUNCTION koffice.read_version(t identifier, d identifier, who identifier, published boolean)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT jsonb_build_object('revision',r.revision,'bucket',o.bucket,'key',o.object_key,
                 'version_id',o.version_id,'sha256',o.sha256,'bytes',o.byte_count)
    FROM documents x JOIN revisions r USING (tenant,doc) JOIN objects o USING (tenant,doc,object_id)
    WHERE x.tenant=t AND x.doc=d AND r.revision=CASE WHEN published THEN x.released ELSE x.head END
        AND (access_for(t,d,who) IN ('owner','editor','reviewer')
             OR (published AND access_for(t,d,who)='viewer'))
$$;

-- Let the named reviewer inspect the same sealed object that apply_ai or
-- publish will use. A decision must still revalidate under the document lock.
CREATE FUNCTION koffice.read_review(t identifier, d identifier, who identifier, request identifier)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT jsonb_build_object('review',r.request_id,'purpose',r.purpose,'base',r.base,
              'requester',r.requester,'reviewer',r.reviewer,'digest',r.binding,
              'expires_ms',r.expires_ms,'object',jsonb_build_object('bucket',o.bucket,
              'key',o.object_key,'version_id',o.version_id,'sha256',o.sha256,'bytes',o.byte_count))
    FROM reviews r JOIN objects o USING (tenant,doc,object_id) JOIN documents x USING (tenant,doc)
    WHERE r.tenant=t AND r.doc=d AND r.request_id=request AND r.reviewer=who
        AND access_for(t,d,who)='reviewer' AND r.base=x.head AND r.acl_epoch=x.acl_epoch
        AND r.expires_ms>floor(extract(epoch FROM statement_timestamp())*1000)
        AND NOT EXISTS (SELECT FROM audit a WHERE a.tenant=t AND a.doc=d AND
                        a.action IN ('approve','reject') AND a.payload->>'review'=request)
$$;

-- Pagination is per document. The event id can have gaps from rollbacks and
-- unrelated documents. Do not expose the storage locator in an audit export.
CREATE FUNCTION koffice.audit_page(t identifier, d identifier, who identifier, after_id bigint)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, koffice, pg_temp AS $$
    SELECT jsonb_build_object('event',event_id,'at',recorded_at,'operation',operation_id,
              'actor',actor,'action',action,'revision',revision,'metadata',payload-'object',
              'object_sha256',payload->'object'->>'sha256')
    FROM audit WHERE tenant=t AND doc=d AND event_id>after_id AND access_for(t,d,who)='owner'
    ORDER BY event_id LIMIT 100
$$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA koffice FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA koffice FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA koffice FROM PUBLIC;
GRANT USAGE ON SCHEMA koffice TO koffice_service;
GRANT EXECUTE ON FUNCTION koffice.submit, koffice.receipt, koffice.read_version,
    koffice.read_review, koffice.audit_page TO koffice_service;
COMMIT;
