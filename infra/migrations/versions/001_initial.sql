-- Frozen initial schema. New deployed changes use a new migration.

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE EXTENSION IF NOT EXISTS vector;

CREATE SCHEMA IF NOT EXISTS "access";

CREATE SCHEMA IF NOT EXISTS "assets";

CREATE SCHEMA IF NOT EXISTS "audit";

CREATE SCHEMA IF NOT EXISTS "capture";

CREATE SCHEMA IF NOT EXISTS "conversations";

CREATE SCHEMA IF NOT EXISTS "delivery";

CREATE SCHEMA IF NOT EXISTS "execution";

CREATE SCHEMA IF NOT EXISTS "identity";

CREATE SCHEMA IF NOT EXISTS "inbox";

CREATE SCHEMA IF NOT EXISTS "ingestion";

CREATE SCHEMA IF NOT EXISTS "model_gateway";

CREATE SCHEMA IF NOT EXISTS "notifications";

CREATE SCHEMA IF NOT EXISTS "plugins";

CREATE SCHEMA IF NOT EXISTS "processing";

CREATE SCHEMA IF NOT EXISTS "projects";

CREATE SCHEMA IF NOT EXISTS "requirements";

CREATE SCHEMA IF NOT EXISTS "search";

CREATE SCHEMA IF NOT EXISTS "sync";

CREATE TABLE access.memberships (
	project_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	role VARCHAR(40) NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (project_id, principal_id)
);

CREATE INDEX ix_access_memberships_principal_id ON access.memberships (principal_id);

CREATE INDEX ix_access_memberships_project_id ON access.memberships (project_id);

CREATE TABLE access.policy_revisions (
	project_id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	PRIMARY KEY (project_id)
);

CREATE TABLE assets.assets (
	project_id VARCHAR(36), 
	scope_key VARCHAR(80) NOT NULL, 
	filename VARCHAR(255) NOT NULL, 
	path TEXT NOT NULL, 
	path_key TEXT NOT NULL, 
	audience VARCHAR(20) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	participants JSONB NOT NULL, 
	current_version_id VARCHAR(36), 
	status VARCHAR(20) NOT NULL, 
	deleted_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT asset_scope_path UNIQUE (scope_key, path_key)
);

CREATE INDEX ix_assets_assets_owner_id ON assets.assets (owner_id);

CREATE INDEX ix_assets_assets_project_id ON assets.assets (project_id);

CREATE TABLE assets.associations (
	asset_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT asset_project_reference UNIQUE (asset_id, project_id)
);

CREATE INDEX ix_assets_associations_asset_id ON assets.associations (asset_id);

CREATE INDEX ix_assets_associations_project_id ON assets.associations (project_id);

CREATE TABLE assets.uploads (
	project_id VARCHAR(36), 
	owner_id VARCHAR(36) NOT NULL, 
	asset_id VARCHAR(36), 
	audience VARCHAR(20) NOT NULL, 
	filename VARCHAR(255) NOT NULL, 
	path TEXT NOT NULL, 
	expected_size BIGINT NOT NULL, 
	media_type VARCHAR(255) NOT NULL, 
	base_version_id VARCHAR(36), 
	object_key TEXT NOT NULL, 
	multipart_id TEXT, 
	status VARCHAR(30) NOT NULL, 
	expected_sha256 VARCHAR(64), 
	actual_sha256 VARCHAR(64), 
	actual_size BIGINT, 
	verified_key TEXT, 
	failure_code VARCHAR(80), 
	parts JSONB NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	committed_version_id VARCHAR(36), 
	verification_attempts INTEGER NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_assets_uploads_owner_id ON assets.uploads (owner_id);

CREATE INDEX ix_assets_uploads_project_id ON assets.uploads (project_id);

CREATE INDEX upload_expiry ON assets.uploads (expires_at, status);

CREATE TABLE assets.versions (
	asset_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36), 
	upload_id VARCHAR(36), 
	sha256 VARCHAR(64) NOT NULL, 
	size BIGINT NOT NULL, 
	storage_key TEXT NOT NULL, 
	filename VARCHAR(255) NOT NULL, 
	media_type VARCHAR(255) NOT NULL, 
	restored_from_id VARCHAR(36), 
	manifest JSONB NOT NULL, 
	deleted_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (upload_id)
);

CREATE INDEX ix_assets_versions_asset_id ON assets.versions (asset_id);

CREATE INDEX ix_assets_versions_project_id ON assets.versions (project_id);

CREATE TABLE audit.records (
	id VARCHAR(36) NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	action VARCHAR(100) NOT NULL, 
	project_id VARCHAR(36), 
	object_id VARCHAR(100), 
	details JSONB NOT NULL, 
	correlation_id VARCHAR(36), 
	occurred_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_audit_records_project_id ON audit.records (project_id);

CREATE TABLE capture.gaps (
	session_id VARCHAR(36) NOT NULL, 
	track_id VARCHAR(36), 
	start_ns BIGINT NOT NULL, 
	end_ns BIGINT NOT NULL, 
	reason VARCHAR(80) NOT NULL, 
	detail VARCHAR(1000) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_capture_gaps_session_id ON capture.gaps (session_id);

CREATE TABLE capture.segments (
	session_id VARCHAR(36) NOT NULL, 
	track_id VARCHAR(36) NOT NULL, 
	sequence BIGINT NOT NULL, 
	start_ns BIGINT NOT NULL, 
	end_ns BIGINT NOT NULL, 
	sha256 VARCHAR(64) NOT NULL, 
	size BIGINT NOT NULL, 
	encoding JSONB NOT NULL, 
	initialization_segment_id VARCHAR(36), 
	state VARCHAR(30) NOT NULL, 
	local_durable BOOLEAN NOT NULL, 
	asset_version_id VARCHAR(36), 
	cloud_confirmed_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT capture_segment_sequence UNIQUE (track_id, sequence)
);

CREATE INDEX ix_capture_segments_session_id ON capture.segments (session_id);

CREATE INDEX ix_capture_segments_track_id ON capture.segments (track_id);

CREATE TABLE capture.sessions (
	owner_id VARCHAR(36) NOT NULL, 
	device_id VARCHAR(36), 
	label VARCHAR(255) NOT NULL, 
	utc_origin TIMESTAMP WITH TIME ZONE NOT NULL, 
	monotonic_origin_ns BIGINT NOT NULL, 
	state VARCHAR(20) NOT NULL, 
	stopped_at TIMESTAMP WITH TIME ZONE, 
	stop_reason VARCHAR(100), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_capture_sessions_owner_id ON capture.sessions (owner_id);

CREATE TABLE capture.tracks (
	session_id VARCHAR(36) NOT NULL, 
	source_kind VARCHAR(30) NOT NULL, 
	source_reference VARCHAR(255) NOT NULL, 
	encoding JSONB NOT NULL, 
	timescale BIGINT NOT NULL, 
	state VARCHAR(20) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT capture_independent_source UNIQUE (session_id, source_kind)
);

CREATE INDEX ix_capture_tracks_session_id ON capture.tracks (session_id);

CREATE TABLE conversations.conversations (
	project_id VARCHAR(36) NOT NULL, 
	kind VARCHAR(32) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	created_by VARCHAR(36) NOT NULL, 
	history_mode VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_conversations_conversations_project_id ON conversations.conversations (project_id);

CREATE TABLE conversations.members (
	project_id VARCHAR(36) NOT NULL, 
	conversation_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	active BOOLEAN NOT NULL, 
	history_since TIMESTAMP WITH TIME ZONE NOT NULL, 
	joined_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	last_read_id VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (conversation_id, principal_id)
);

CREATE INDEX ix_conversations_members_conversation_id ON conversations.members (conversation_id);

CREATE INDEX ix_conversations_members_principal_id ON conversations.members (principal_id);

CREATE INDEX ix_conversations_members_project_id ON conversations.members (project_id);

CREATE TABLE conversations.message_revisions (
	project_id VARCHAR(36) NOT NULL, 
	message_id VARCHAR(36) NOT NULL, 
	message_revision INTEGER NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	body TEXT NOT NULL, 
	"references" JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (message_id, message_revision)
);

CREATE INDEX ix_conversations_message_revisions_project_id ON conversations.message_revisions (project_id);

CREATE TABLE conversations.messages (
	project_id VARCHAR(36) NOT NULL, 
	conversation_id VARCHAR(36) NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	client_message_id VARCHAR(100) NOT NULL, 
	fingerprint VARCHAR(64) NOT NULL, 
	body TEXT NOT NULL, 
	"references" JSONB NOT NULL, 
	edited_at TIMESTAMP WITH TIME ZONE, 
	deleted_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (conversation_id, author_id, client_message_id)
);

CREATE INDEX ix_conversations_messages_conversation_id ON conversations.messages (conversation_id);

CREATE INDEX ix_conversations_messages_project_id ON conversations.messages (project_id);

CREATE TABLE conversations.portal_conversations (
	project_id VARCHAR(36) NOT NULL, 
	kind VARCHAR(32) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	history_mode VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_conversations_portal_conversations_project_id ON conversations.portal_conversations (project_id);

CREATE TABLE conversations.portal_members (
	project_id VARCHAR(36) NOT NULL, 
	conversation_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	active BOOLEAN NOT NULL, 
	history_since TIMESTAMP WITH TIME ZONE NOT NULL, 
	joined_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	last_read_id VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (conversation_id, principal_id)
);

CREATE INDEX ix_conversations_portal_members_conversation_id ON conversations.portal_members (conversation_id);

CREATE INDEX ix_conversations_portal_members_principal_id ON conversations.portal_members (principal_id);

CREATE INDEX ix_conversations_portal_members_project_id ON conversations.portal_members (project_id);

CREATE TABLE conversations.portal_messages (
	project_id VARCHAR(36) NOT NULL, 
	conversation_id VARCHAR(36) NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	body TEXT NOT NULL, 
	"references" JSONB NOT NULL, 
	edited_at TIMESTAMP WITH TIME ZONE, 
	deleted_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_conversations_portal_messages_conversation_id ON conversations.portal_messages (conversation_id);

CREATE INDEX ix_conversations_portal_messages_project_id ON conversations.portal_messages (project_id);

CREATE TABLE delivery.acceptances (
	project_id VARCHAR(36) NOT NULL, 
	release_id VARCHAR(36) NOT NULL, 
	manifest_sha256 VARCHAR(64) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	decision VARCHAR(32) NOT NULL, 
	comment TEXT NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (release_id)
);

CREATE INDEX ix_delivery_acceptances_project_id ON delivery.acceptances (project_id);

CREATE TABLE delivery.portal_contacts (
	project_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	display_name VARCHAR(200) NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_portal_contacts_project_id ON delivery.portal_contacts (project_id);

CREATE TABLE delivery.portal_material_requests (
	project_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	instructions TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_portal_material_requests_project_id ON delivery.portal_material_requests (project_id);

CREATE TABLE delivery.portal_projects (
	name VARCHAR(200) NOT NULL, 
	status VARCHAR(32) NOT NULL, 
	summary TEXT NOT NULL, 
	milestones JSONB NOT NULL, 
	published_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE TABLE delivery.portal_releases (
	project_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	notes TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	manifest JSONB NOT NULL, 
	manifest_sha256 VARCHAR(64) NOT NULL, 
	audience_principal_ids JSONB NOT NULL, 
	published_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_portal_releases_project_id ON delivery.portal_releases (project_id);

CREATE TABLE delivery.portal_requirements (
	project_id VARCHAR(36) NOT NULL, 
	requirement_id VARCHAR(36) NOT NULL, 
	version INTEGER NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	description TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	published_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	confirmed_by VARCHAR(36), 
	confirmed_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_portal_requirements_project_id ON delivery.portal_requirements (project_id);

CREATE TABLE delivery.portal_submissions (
	project_id VARCHAR(36) NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	body TEXT NOT NULL, 
	asset_version_ids JSONB NOT NULL, 
	clarifications JSONB NOT NULL, 
	duplicate_of VARCHAR(36), 
	material_request_id VARCHAR(36), 
	state VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_portal_submissions_author_id ON delivery.portal_submissions (author_id);

CREATE INDEX ix_delivery_portal_submissions_project_id ON delivery.portal_submissions (project_id);

CREATE TABLE delivery.releases (
	project_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	notes TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	manifest JSONB NOT NULL, 
	manifest_sha256 VARCHAR(64), 
	audience_principal_ids JSONB NOT NULL, 
	frozen_at TIMESTAMP WITH TIME ZONE, 
	published_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_delivery_releases_project_id ON delivery.releases (project_id);

CREATE TABLE execution.bindings (
	project_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	provider VARCHAR(30) NOT NULL, 
	computer VARCHAR(200) NOT NULL, 
	workspace VARCHAR(200) NOT NULL, 
	profile VARCHAR(100) NOT NULL, 
	team VARCHAR(200) NOT NULL, 
	repository_remote VARCHAR(500) NOT NULL, 
	repository_id VARCHAR(200) NOT NULL, 
	terminal_isolation BOOLEAN NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_execution_bindings_project_id ON execution.bindings (project_id);

CREATE TABLE execution.code_links (
	project_id VARCHAR(36) NOT NULL, 
	binding_id VARCHAR(36) NOT NULL, 
	task_id VARCHAR(36), 
	commit_sha VARCHAR(64) NOT NULL, 
	branch VARCHAR(200), 
	pull_request INTEGER, 
	state VARCHAR(20) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (binding_id, commit_sha)
);

CREATE INDEX ix_execution_code_links_project_id ON execution.code_links (project_id);

CREATE TABLE execution.events (
	run_id VARCHAR(36) NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	metadata JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_execution_events_run_id ON execution.events (run_id);

CREATE TABLE execution.identities (
	owner_id VARCHAR(36) NOT NULL, 
	device_id VARCHAR(36) NOT NULL, 
	provider VARCHAR(30) NOT NULL, 
	account VARCHAR(200) NOT NULL, 
	team VARCHAR(200) NOT NULL, 
	profile VARCHAR(100) NOT NULL, 
	cli_version VARCHAR(100) NOT NULL, 
	executable_sha256 VARCHAR(64) NOT NULL, 
	capabilities JSONB NOT NULL, 
	verified_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (owner_id, provider, device_id)
);

CREATE TABLE execution.runs (
	project_id VARCHAR(36) NOT NULL, 
	task_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	device_id VARCHAR(36) NOT NULL, 
	binding_id VARCHAR(36) NOT NULL, 
	provider VARCHAR(30) NOT NULL, 
	agent VARCHAR(30) NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	terminal_id VARCHAR(200), 
	branch VARCHAR(200) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	last_observed_at TIMESTAMP WITH TIME ZONE, 
	needs_confirmation BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_execution_runs_project_id ON execution.runs (project_id);

CREATE INDEX ix_execution_runs_task_id ON execution.runs (task_id);

CREATE TABLE execution.webhook_receipts (
	delivery_id VARCHAR(200) NOT NULL, 
	request_hash VARCHAR(64) NOT NULL, 
	result JSONB NOT NULL, 
	PRIMARY KEY (delivery_id)
);

CREATE TABLE identity.devices (
	principal_id VARCHAR(36) NOT NULL, 
	name VARCHAR(100) NOT NULL, 
	token_hash VARCHAR(64) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	revoked BOOLEAN NOT NULL, 
	last_seen_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (token_hash)
);

CREATE INDEX ix_identity_devices_principal_id ON identity.devices (principal_id);

CREATE TABLE identity.handoffs (
	principal_id VARCHAR(36) NOT NULL, 
	token_hash VARCHAR(64) NOT NULL, 
	device_id VARCHAR(36) NOT NULL, 
	challenge VARCHAR(128) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	consumed BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (token_hash)
);

CREATE TABLE identity.idempotency (
	scope VARCHAR(64) NOT NULL, 
	request_hash VARCHAR(64) NOT NULL, 
	status INTEGER NOT NULL, 
	encrypted_body BYTEA NOT NULL, 
	guards JSONB NOT NULL, 
	response_headers JSONB NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (scope)
);

CREATE TABLE identity.invitations (
	email VARCHAR(320) NOT NULL, 
	project_id VARCHAR(36) NOT NULL, 
	role VARCHAR(40) NOT NULL, 
	token_hash VARCHAR(64) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	accepted_by VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (token_hash)
);

CREATE INDEX ix_identity_invitations_project_id ON identity.invitations (project_id);

CREATE TABLE identity.login_states (
	state_hash VARCHAR(64) NOT NULL, 
	browser_hash VARCHAR(64) NOT NULL, 
	nonce VARCHAR(128) NOT NULL, 
	verifier VARCHAR(128) NOT NULL, 
	surface VARCHAR(20) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (state_hash)
);

CREATE TABLE identity.principals (
	issuer VARCHAR(500) NOT NULL, 
	subject VARCHAR(500) NOT NULL, 
	email VARCHAR(320) NOT NULL, 
	display_name VARCHAR(200) NOT NULL, 
	kind VARCHAR(20) NOT NULL, 
	is_admin BOOLEAN NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (issuer, subject)
);

CREATE TABLE identity.sessions (
	principal_id VARCHAR(36) NOT NULL, 
	token_hash VARCHAR(64) NOT NULL, 
	csrf_hash VARCHAR(64) NOT NULL, 
	surface VARCHAR(20) NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	revoked BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (token_hash)
);

CREATE INDEX ix_identity_sessions_principal_id ON identity.sessions (principal_id);

CREATE TABLE inbox.items (
	owner_id VARCHAR(36) NOT NULL, 
	title VARCHAR(255) NOT NULL, 
	source_kind VARCHAR(40) NOT NULL, 
	source_reference TEXT, 
	source_time TIMESTAMP WITH TIME ZONE, 
	completeness VARCHAR(30) NOT NULL, 
	asset_version_id VARCHAR(36), 
	capture_session_id VARCHAR(36), 
	metadata_json JSONB NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_inbox_items_owner_id ON inbox.items (owner_id);

CREATE TABLE inbox.project_candidates (
	item_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36) NOT NULL, 
	classification VARCHAR(30) NOT NULL, 
	reason TEXT NOT NULL, 
	confirmed BOOLEAN NOT NULL, 
	suggested_by VARCHAR(20) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT inbox_item_project UNIQUE (item_id, project_id)
);

CREATE INDEX ix_inbox_project_candidates_item_id ON inbox.project_candidates (item_id);

CREATE INDEX ix_inbox_project_candidates_project_id ON inbox.project_candidates (project_id);

CREATE TABLE ingestion.derived_artifacts (
	version_id VARCHAR(36) NOT NULL, 
	result_id VARCHAR(36) NOT NULL, 
	kind VARCHAR(30) NOT NULL, 
	storage_key TEXT NOT NULL, 
	state VARCHAR(20) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_ingestion_derived_artifacts_result_id ON ingestion.derived_artifacts (result_id);

CREATE INDEX ix_ingestion_derived_artifacts_version_id ON ingestion.derived_artifacts (version_id);

CREATE TABLE ingestion.results (
	version_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36), 
	owner_id VARCHAR(36) NOT NULL, 
	audience VARCHAR(20) NOT NULL, 
	job_id VARCHAR(36), 
	kind VARCHAR(30) NOT NULL, 
	status VARCHAR(30) NOT NULL, 
	processor_version VARCHAR(255) NOT NULL, 
	provider VARCHAR(100), 
	model VARCHAR(255), 
	spans JSONB NOT NULL, 
	warnings JSONB NOT NULL, 
	output_json JSONB NOT NULL, 
	isolation VARCHAR(80), 
	error_code TEXT, 
	index_version VARCHAR(100), 
	source_result_id VARCHAR(36), 
	is_fixture BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (job_id)
);

CREATE INDEX ix_ingestion_results_project_id ON ingestion.results (project_id);

CREATE INDEX ix_ingestion_results_version_id ON ingestion.results (version_id);

CREATE TABLE model_gateway.invocations (
	call_key VARCHAR(64) NOT NULL, 
	project_id VARCHAR(36) NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	provider VARCHAR(100) NOT NULL, 
	model VARCHAR(200) NOT NULL, 
	purpose VARCHAR(30) NOT NULL, 
	prompt_version VARCHAR(100) NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	policy_revision INTEGER NOT NULL, 
	request_hash VARCHAR(64) NOT NULL, 
	usage JSONB NOT NULL, 
	completed_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (call_key)
);

CREATE INDEX ix_model_gateway_invocations_project_id ON model_gateway.invocations (project_id);

CREATE TABLE model_gateway.policies (
	project_id VARCHAR(36) NOT NULL, 
	allowed_providers JSONB NOT NULL, 
	allowed_regions JSONB NOT NULL, 
	allow_customer_data BOOLEAN NOT NULL, 
	allow_cloud_code BOOLEAN NOT NULL, 
	allowed_agents JSONB NOT NULL, 
	retention_days INTEGER NOT NULL, 
	daily_invocation_limit INTEGER NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (project_id)
);

CREATE TABLE notifications.event_state (
	id INTEGER NOT NULL, 
	last_position BIGINT NOT NULL, 
	floor_position BIGINT NOT NULL, 
	PRIMARY KEY (id)
);

CREATE TABLE notifications.events (
	position BIGSERIAL NOT NULL, 
	event_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36), 
	envelope JSONB NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (position), 
	UNIQUE (event_id)
);

CREATE INDEX ix_notifications_events_project_id ON notifications.events (project_id);

CREATE TABLE notifications.outbox (
	id VARCHAR(36) NOT NULL, 
	source_order BIGINT GENERATED BY DEFAULT AS IDENTITY, 
	envelope JSONB NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (source_order)
);

CREATE TABLE plugins.confirmations (
	run_id VARCHAR(36) NOT NULL, 
	candidate_index INTEGER NOT NULL, 
	requirement_version_id VARCHAR(36) NOT NULL, 
	task_id VARCHAR(36) NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (run_id, candidate_index)
);

CREATE TABLE plugins.runs (
	project_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	plugin VARCHAR(100) NOT NULL, 
	plugin_version VARCHAR(30) NOT NULL, 
	provider VARCHAR(100) NOT NULL, 
	model VARCHAR(200) NOT NULL, 
	version_ids JSONB NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	candidates JSONB NOT NULL, 
	result_metadata JSONB NOT NULL, 
	job_id VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_plugins_runs_project_id ON plugins.runs (project_id);

CREATE TABLE processing.jobs (
	kind VARCHAR(100) NOT NULL, 
	project_id VARCHAR(36), 
	actor_id VARCHAR(36) NOT NULL, 
	queue VARCHAR(30) NOT NULL, 
	idempotency_key VARCHAR(200) NOT NULL, 
	payload JSONB NOT NULL, 
	state VARCHAR(20) NOT NULL, 
	attempts INTEGER NOT NULL, 
	max_attempts INTEGER NOT NULL, 
	available_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	lease_token VARCHAR(36), 
	lease_until TIMESTAMP WITH TIME ZONE, 
	generation INTEGER, 
	result JSONB, 
	error_code VARCHAR(100), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (actor_id, kind, idempotency_key)
);

CREATE INDEX ix_processing_jobs_project_id ON processing.jobs (project_id);

CREATE INDEX ix_processing_jobs_queue ON processing.jobs (queue);

CREATE INDEX ix_processing_jobs_state ON processing.jobs (state);

CREATE TABLE processing.runtime_state (
	id INTEGER NOT NULL, 
	generation INTEGER NOT NULL, 
	recovery_mode BOOLEAN NOT NULL, 
	PRIMARY KEY (id)
);

CREATE TABLE processing.side_effects (
	provider VARCHAR(100) NOT NULL, 
	key VARCHAR(200) NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	project_id VARCHAR(36) NOT NULL, 
	request_hash VARCHAR(64) NOT NULL, 
	external_id VARCHAR(200), 
	generation INTEGER NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (provider, key)
);

CREATE TABLE projects.customer_contacts (
	project_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	active BOOLEAN NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (project_id, principal_id)
);

CREATE INDEX ix_projects_customer_contacts_project_id ON projects.customer_contacts (project_id);

CREATE TABLE projects.customer_orgs (
	name VARCHAR(200) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE TABLE projects.milestones (
	project_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	description TEXT NOT NULL, 
	status VARCHAR(32) NOT NULL, 
	due_at TIMESTAMP WITH TIME ZONE, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_projects_milestones_project_id ON projects.milestones (project_id);

CREATE TABLE projects.projects (
	customer_org_id VARCHAR(36) NOT NULL, 
	name VARCHAR(200) NOT NULL, 
	description TEXT NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	status VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_projects_projects_customer_org_id ON projects.projects (customer_org_id);

CREATE TABLE requirements.clarifications (
	project_id VARCHAR(36) NOT NULL, 
	submission_id VARCHAR(36) NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	body TEXT NOT NULL, 
	audience VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_clarifications_project_id ON requirements.clarifications (project_id);

CREATE INDEX ix_requirements_clarifications_submission_id ON requirements.clarifications (submission_id);

CREATE TABLE requirements.confirmations (
	project_id VARCHAR(36) NOT NULL, 
	requirement_version_id VARCHAR(36) NOT NULL, 
	principal_id VARCHAR(36) NOT NULL, 
	kind VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (requirement_version_id, kind)
);

CREATE INDEX ix_requirements_confirmations_project_id ON requirements.confirmations (project_id);

CREATE TABLE requirements.material_requests (
	project_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	instructions TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_material_requests_project_id ON requirements.material_requests (project_id);

CREATE TABLE requirements.requirement_versions (
	project_id VARCHAR(36) NOT NULL, 
	requirement_id VARCHAR(36) NOT NULL, 
	version INTEGER NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	description TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	submission_id VARCHAR(36), 
	evidence JSONB NOT NULL, 
	source_run_id VARCHAR(36), 
	created_by VARCHAR(36) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (requirement_id, version)
);

CREATE INDEX ix_requirements_requirement_versions_project_id ON requirements.requirement_versions (project_id);

CREATE INDEX ix_requirements_requirement_versions_requirement_id ON requirements.requirement_versions (requirement_id);

CREATE TABLE requirements.requirements (
	project_id VARCHAR(36) NOT NULL, 
	current_version_id VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_requirements_project_id ON requirements.requirements (project_id);

CREATE TABLE requirements.scope_changes (
	project_id VARCHAR(36) NOT NULL, 
	from_version_id VARCHAR(36) NOT NULL, 
	to_version_id VARCHAR(36) NOT NULL, 
	reason TEXT NOT NULL, 
	evidence JSONB NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	decided_by VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_scope_changes_project_id ON requirements.scope_changes (project_id);

CREATE TABLE requirements.submissions (
	project_id VARCHAR(36) NOT NULL, 
	author_id VARCHAR(36) NOT NULL, 
	title VARCHAR(200) NOT NULL, 
	body TEXT NOT NULL, 
	asset_version_ids JSONB NOT NULL, 
	fingerprint VARCHAR(64) NOT NULL, 
	duplicate_of VARCHAR(36), 
	material_request_id VARCHAR(36), 
	origin VARCHAR(32) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_submissions_fingerprint ON requirements.submissions (fingerprint);

CREATE INDEX ix_requirements_submissions_project_id ON requirements.submissions (project_id);

CREATE TABLE requirements.tasks (
	project_id VARCHAR(36) NOT NULL, 
	requirement_version_id VARCHAR(36), 
	title VARCHAR(200) NOT NULL, 
	description TEXT NOT NULL, 
	state VARCHAR(32) NOT NULL, 
	blocked_reason TEXT, 
	assignee_id VARCHAR(36), 
	asset_version_ids JSONB NOT NULL, 
	commits JSONB NOT NULL, 
	source_run_id VARCHAR(36), 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_requirements_tasks_project_id ON requirements.tasks (project_id);

CREATE TABLE search.entries (
	generation_id VARCHAR(36) NOT NULL, 
	version_id VARCHAR(36) NOT NULL, 
	asset_id VARCHAR(36) NOT NULL, 
	project_id VARCHAR(36), 
	audience VARCHAR(20) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	participants JSONB NOT NULL, 
	ordinal INTEGER NOT NULL, 
	title TEXT NOT NULL, 
	content TEXT NOT NULL, 
	tokens TEXT NOT NULL, 
	search_vector TSVECTOR GENERATED ALWAYS AS (to_tsvector('simple'::regconfig, tokens)) STORED NOT NULL, 
	location JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT search_span_version UNIQUE (generation_id, version_id, ordinal)
);

CREATE INDEX ix_search_entries_generation_id ON search.entries (generation_id);

CREATE INDEX ix_search_entries_project_id ON search.entries (project_id);

CREATE INDEX ix_search_entries_version_id ON search.entries (version_id);

CREATE INDEX search_text_gin ON search.entries USING gin (search_vector);

CREATE INDEX search_title_trigram ON search.entries USING gin (title gin_trgm_ops);

CREATE TABLE search.index_generations (
	scope_key VARCHAR(80) NOT NULL, 
	project_id VARCHAR(36), 
	owner_id VARCHAR(36), 
	name VARCHAR(100) NOT NULL, 
	state VARCHAR(20) NOT NULL, 
	tokenizer VARCHAR(100) NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT search_scope_index_version UNIQUE (scope_key, name)
);

CREATE INDEX ix_search_index_generations_scope_key ON search.index_generations (scope_key);

CREATE UNIQUE INDEX search_one_active_generation ON search.index_generations (scope_key) WHERE state = 'active';

CREATE TABLE search.semantic_vectors (
	version_id VARCHAR(36) NOT NULL, 
	model VARCHAR(255) NOT NULL, 
	provider VARCHAR(100) NOT NULL, 
	dimensions INTEGER NOT NULL, 
	index_version VARCHAR(100) NOT NULL, 
	embedding VECTOR NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_search_semantic_vectors_version_id ON search.semantic_vectors (version_id);

CREATE TABLE sync.baselines (
	root_id VARCHAR(36) NOT NULL, 
	position BIGINT NOT NULL, 
	token VARCHAR(80) NOT NULL, 
	entries JSONB NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_sync_baselines_root_id ON sync.baselines (root_id);

CREATE TABLE sync.changes (
	project_id VARCHAR(36) NOT NULL, 
	position BIGINT NOT NULL, 
	asset_id VARCHAR(36) NOT NULL, 
	kind VARCHAR(30) NOT NULL, 
	payload JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT sync_project_position UNIQUE (project_id, position)
);

CREATE INDEX ix_sync_changes_asset_id ON sync.changes (asset_id);

CREATE INDEX ix_sync_changes_project_id ON sync.changes (project_id);

CREATE TABLE sync.operations (
	root_id VARCHAR(36) NOT NULL, 
	operation_key VARCHAR(100) NOT NULL, 
	asset_id VARCHAR(36), 
	kind VARCHAR(30) NOT NULL, 
	state VARCHAR(30) NOT NULL, 
	detail JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	CONSTRAINT sync_operation_key UNIQUE (root_id, operation_key)
);

CREATE INDEX ix_sync_operations_root_id ON sync.operations (root_id);

CREATE TABLE sync.project_cursors (
	project_id VARCHAR(36) NOT NULL, 
	position BIGINT NOT NULL, 
	minimum_cursor BIGINT NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (project_id)
);

CREATE TABLE sync.roots (
	project_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	device_id VARCHAR(36) NOT NULL, 
	root_fingerprint VARCHAR(128) NOT NULL, 
	writer_id VARCHAR(128) NOT NULL, 
	status VARCHAR(20) NOT NULL, 
	baseline_token VARCHAR(80), 
	accepted_cursor BIGINT NOT NULL, 
	baseline_ready BOOLEAN NOT NULL, 
	exclusions JSONB NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id)
);

CREATE INDEX ix_sync_roots_project_id ON sync.roots (project_id);

CREATE UNIQUE INDEX one_directory_writer ON sync.roots (device_id, root_fingerprint) WHERE status = 'active';

CREATE TABLE sync.tombstones (
	project_id VARCHAR(36) NOT NULL, 
	asset_id VARCHAR(36) NOT NULL, 
	position BIGINT NOT NULL, 
	path TEXT NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	id VARCHAR(36) NOT NULL, 
	revision INTEGER NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	PRIMARY KEY (id), 
	UNIQUE (asset_id)
);

CREATE INDEX ix_sync_tombstones_project_id ON sync.tombstones (project_id);

INSERT INTO notifications.event_state (id,last_position,floor_position) VALUES (1,0,0);

INSERT INTO processing.runtime_state (id,generation,recovery_mode) VALUES (1,1,false);

CREATE FUNCTION audit.reject_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
       BEGIN RAISE EXCEPTION 'audit records are append-only'; END; $$;

CREATE TRIGGER audit_immutable BEFORE UPDATE OR DELETE ON audit.records
       FOR EACH ROW EXECUTE FUNCTION audit.reject_mutation();
