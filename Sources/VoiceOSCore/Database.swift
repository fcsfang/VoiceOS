import Foundation

// Confined to the Store actor. No SQLite transaction spans an await.
final class Database {
    static let schemaVersion = 95
    private let connection: SQLiteConnection
    /// Counts rows changed on this connection, so a statement that matches no
    /// rows leaves context validation cached. Every write passes through `execute`.
    private(set) var writeGeneration: Int64 = 0
    init(_ url: URL) throws {
        connection = try SQLiteConnection(url, access: .readWriteCreate, openError: VoiceOSError("无法打开资料库"))
        try configure()
    }
    private func configure() throws {
        var version = try connection.schemaVersion
        guard (0...Self.schemaVersion).contains(version) else {
            throw VoiceOSError("资料库格式比此应用更新，请使用兼容版本")
        }
        try execute("PRAGMA foreign_keys=ON")
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=FULL")
        while version < Self.schemaVersion {
            try migrate(from: version)
            let migratedVersion = try connection.schemaVersion
            guard migratedVersion > version, migratedVersion <= Self.schemaVersion else {
                throw VoiceOSError("资料库升级未达到预期格式")
            }
            version = migratedVersion
        }
        // Indexes only: older development libraries keep the same data schema.
        try execute("CREATE INDEX IF NOT EXISTS context_inputs_source_context ON context_inputs(source_id,context_id)")
        try execute("CREATE INDEX IF NOT EXISTS model_attempts_context_state ON model_attempts(context_id,state,producer_sequence)")
        try execute("CREATE INDEX IF NOT EXISTS claims_attempt ON claims(attempt_id)")
        try execute("CREATE INDEX IF NOT EXISTS transcripts_source_created ON transcripts(source_id,created_at)")
        try ensureSearchTriggers()
    }

    /// Each historical step owns its transaction and records its destination
    /// version with its data changes.
    private func migrate(from version: Int) throws {
        switch version {
        case 0:
            try transaction {
                try execute("""
                CREATE TABLE sources (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL,
                  asset_id TEXT NOT NULL UNIQUE, version_id TEXT NOT NULL UNIQUE, version INTEGER NOT NULL DEFAULT 1,
                  name TEXT NOT NULL, kind TEXT NOT NULL, speaker TEXT NOT NULL DEFAULT 'unknown', origin TEXT NOT NULL DEFAULT 'external',
                  state TEXT NOT NULL CHECK(state IN ('receiving','sealed','saved','interrupted','quarantined','reference_only')),
                  created_at TEXT NOT NULL, timezone TEXT NOT NULL, expected_bytes INTEGER NOT NULL,
                  expected_hash TEXT NOT NULL, relative_path TEXT NOT NULL UNIQUE, duration REAL,
                  local_only INTEGER NOT NULL DEFAULT 1, error TEXT
                )
                """)
                try execute("""
                CREATE TABLE assets (
                  id TEXT PRIMARY KEY, source_id TEXT NOT NULL UNIQUE REFERENCES sources(id),
                  relative_path TEXT NOT NULL UNIQUE, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL,
                  role TEXT NOT NULL CHECK(role='original')
                )
                """)
                try execute("""
                CREATE TABLE jobs (
                  id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id), input_version_id TEXT NOT NULL,
                  stage TEXT NOT NULL, config TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('queued','running','completed','blocked','failed')),
                  attempts INTEGER NOT NULL DEFAULT 0, lease_token TEXT, error TEXT,
                  UNIQUE(source_id,input_version_id,stage,config)
                )
                """)
                try execute("""
                CREATE TABLE transcripts (
                  id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id), input_asset_id TEXT NOT NULL REFERENCES assets(id),
                  input_version_id TEXT NOT NULL, job_id TEXT NOT NULL UNIQUE REFERENCES jobs(id),
                  kind TEXT NOT NULL CHECK(kind='verbatim'), text TEXT NOT NULL, locale TEXT NOT NULL, backend TEXT NOT NULL,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=2")
            }
        case 1:
            // Add reference-only state without silently rewriting a newer schema.
            guard let original = try query("SELECT sql FROM sqlite_master WHERE name='sources'").first?["sql"] else { throw VoiceOSError("旧资料库缺少来源表，无法升级") }
            let revised = original.replacingOccurrences(of: "CREATE TABLE sources", with: "CREATE TABLE sources_next").replacingOccurrences(of: "'quarantined'))", with: "'quarantined','reference_only'))")
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    try execute(revised)
                    try execute("INSERT INTO sources_next SELECT * FROM sources")
                    try execute("DROP TABLE sources")
                    try execute("ALTER TABLE sources_next RENAME TO sources")
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("资料库升级引用校验失败") }
                    try execute("PRAGMA user_version=2")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")
        case 2:
            try transaction {
                try execute("ALTER TABLE transcripts ADD COLUMN current_version_id TEXT")
                try execute("ALTER TABLE transcripts ADD COLUMN version INTEGER NOT NULL DEFAULT 1")
                try execute("""
                CREATE TABLE transcript_versions (
                    id TEXT PRIMARY KEY, transcript_id TEXT NOT NULL REFERENCES transcripts(id),
                    version_no INTEGER NOT NULL, text TEXT NOT NULL, spans_json TEXT NOT NULL,
                    reason TEXT NOT NULL, actor TEXT NOT NULL, created_at TEXT NOT NULL,
                    UNIQUE(transcript_id,version_no)
                )
                """)
                try execute("""
                CREATE TABLE transcript_revisions (
                    id TEXT PRIMARY KEY, transcript_id TEXT NOT NULL REFERENCES transcripts(id),
                    from_version_id TEXT NOT NULL REFERENCES transcript_versions(id),
                    to_version_id TEXT NOT NULL UNIQUE REFERENCES transcript_versions(id),
                    command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL,
                    reason TEXT NOT NULL CHECK(reason='transcription_error'), actor TEXT NOT NULL CHECK(actor='user'), created_at TEXT NOT NULL
                )
                """)
                try backfillTranscriptVersions()
                try execute("PRAGMA user_version=3")
            }
        case 3:
            try transaction {
                try execute("""
                CREATE TABLE contexts (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE, snapshot_json TEXT NOT NULL,
                  digest TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('current','stale')), created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE context_inputs (
                  id TEXT PRIMARY KEY, context_id TEXT NOT NULL REFERENCES contexts(id),
                  source_id TEXT NOT NULL REFERENCES sources(id), transcript_version_id TEXT NOT NULL REFERENCES transcript_versions(id),
                  UNIQUE(context_id,source_id)
                )
                """)
                try execute("""
                CREATE TABLE model_attempts (
                  id TEXT PRIMARY KEY, context_id TEXT NOT NULL REFERENCES contexts(id), provider TEXT NOT NULL CHECK(provider='local_fixture'),
                  model TEXT NOT NULL, prompt_version TEXT NOT NULL, schema_version TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  result_digest TEXT, usage_json TEXT, error TEXT, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE claims (
                  id TEXT PRIMARY KEY, attempt_id TEXT NOT NULL REFERENCES model_attempts(id), ordinal INTEGER NOT NULL CHECK(ordinal>=0), statement TEXT NOT NULL,
                  ownership TEXT NOT NULL CHECK(ownership IN ('external','ai_candidate','unresolved')),
                  evidence_state TEXT NOT NULL CHECK(evidence_state='unverified'),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), refs_json TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(attempt_id,ordinal)
                )
                """)
                try execute("PRAGMA user_version=4")
            }
        case 4:
            try transaction {
                try execute("ALTER TABLE sources ADD COLUMN policy_version INTEGER NOT NULL DEFAULT 1")
                try execute("ALTER TABLE context_inputs ADD COLUMN policy_version INTEGER NOT NULL DEFAULT 1")
                try execute("ALTER TABLE contexts ADD COLUMN destination TEXT NOT NULL DEFAULT 'local' CHECK(destination IN ('local','cloud'))")
                try execute("""
                CREATE TABLE source_policy_revisions (
                  id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id), from_version INTEGER NOT NULL,
                  to_version INTEGER NOT NULL, from_local_only INTEGER NOT NULL, to_local_only INTEGER NOT NULL,
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor='user'),
                  created_at TEXT NOT NULL, UNIQUE(source_id,to_version)
                )
                """)
                // Provider names are metadata; only an injected port can perform work.
                try execute("ALTER TABLE model_attempts RENAME TO old_model_attempts")
                try execute("""
                CREATE TABLE model_attempts (
                  id TEXT PRIMARY KEY, context_id TEXT NOT NULL REFERENCES contexts(id), provider TEXT NOT NULL,
                  model TEXT NOT NULL, prompt_version TEXT NOT NULL, schema_version TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  result_digest TEXT, usage_json TEXT, error TEXT, created_at TEXT NOT NULL
                )
                """)
                try execute("INSERT INTO model_attempts SELECT * FROM old_model_attempts")
                // Rebuild dependent table so its FK points at the new attempt table.
                try execute("ALTER TABLE claims RENAME TO old_claims")
                try execute("""
                CREATE TABLE claims (
                  id TEXT PRIMARY KEY, attempt_id TEXT NOT NULL REFERENCES model_attempts(id), ordinal INTEGER NOT NULL CHECK(ordinal>=0), statement TEXT NOT NULL,
                  ownership TEXT NOT NULL CHECK(ownership IN ('external','ai_candidate','unresolved')),
                  evidence_state TEXT NOT NULL CHECK(evidence_state='unverified'),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), refs_json TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(attempt_id,ordinal)
                )
                """)
                try execute("INSERT INTO claims SELECT * FROM old_claims")
                try execute("DROP TABLE old_claims")
                try execute("DROP TABLE old_model_attempts")
                try execute("PRAGMA user_version=5")
            }
        case 5:
            try transaction {
                try execute("ALTER TABLE claims ADD COLUMN review_version INTEGER NOT NULL DEFAULT 0 CHECK(review_version>=0)")
                try execute("""
                CREATE TABLE claim_reviews (
                  id TEXT PRIMARY KEY, claim_id TEXT NOT NULL REFERENCES claims(id), version INTEGER NOT NULL CHECK(version>0),
                  from_version INTEGER NOT NULL CHECK(from_version>=0), decision TEXT NOT NULL CHECK(decision IN ('pending','endorsed','rejected')),
                  statement TEXT NOT NULL, ownership TEXT NOT NULL CHECK(ownership IN ('external','ai_candidate','unresolved')),
                  reason TEXT NOT NULL CHECK(reason IN ('explicit_endorsement','explicit_rejection','correction')), note TEXT NOT NULL,
                  actor TEXT NOT NULL CHECK(actor='user'), command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                  UNIQUE(claim_id,version)
                )
                """)
                try execute("PRAGMA user_version=6")
            }
        case 6:
            try transaction {
                try execute("""
                CREATE TABLE actions (
                  id TEXT PRIMARY KEY, claim_id TEXT NOT NULL REFERENCES claims(id), claim_review_version INTEGER NOT NULL CHECK(claim_review_version>=0),
                  title TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task','opportunity','ai_suggestion')),
                  intent_actor TEXT NOT NULL CHECK(intent_actor IN ('user','ai')), note TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed')), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  version INTEGER NOT NULL DEFAULT 1 CHECK(version>=1), command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                  CHECK((kind='ai_suggestion' AND intent_actor='ai') OR (kind!='ai_suggestion' AND intent_actor='user')),
                  CHECK(state!='completed' OR kind='task')
                )
                """)
                try execute("""
                CREATE TABLE action_revisions (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id), version INTEGER NOT NULL CHECK(version>1), from_version INTEGER NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed')), note TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor='user'),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(action_id,version)
                )
                """)
                try execute("PRAGMA user_version=7")
            }
        case 7:
            try transaction {
                try execute("ALTER TABLE action_revisions RENAME TO old_action_revisions")
                try execute("""
                CREATE TABLE action_revisions (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id), version INTEGER NOT NULL CHECK(version>1), from_version INTEGER NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed')), note TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor IN ('user','external')),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(action_id,version)
                )
                """)
                try execute("INSERT INTO action_revisions SELECT * FROM old_action_revisions")
                try execute("DROP TABLE old_action_revisions")
                try execute("""
                CREATE TABLE reminder_links (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL UNIQUE REFERENCES actions(id), action_version INTEGER NOT NULL CHECK(action_version>=1),
                  calendar_id TEXT NOT NULL, marker TEXT NOT NULL UNIQUE, desired_title TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','unknown','linked','missing','conflict')),
                  external_id TEXT, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE reminder_observations (
                  id TEXT PRIMARY KEY, link_id TEXT NOT NULL REFERENCES reminder_links(id), external_id TEXT NOT NULL,
                  title TEXT NOT NULL, completed INTEGER NOT NULL CHECK(completed IN (0,1)), marker_valid INTEGER NOT NULL CHECK(marker_valid IN (0,1)),
                  feedback_revision_id TEXT REFERENCES action_revisions(id), created_at TEXT NOT NULL, sequence INTEGER NOT NULL CHECK(sequence>=1), UNIQUE(link_id,sequence)
                )
                """)
                try execute("PRAGMA user_version=8")
            }
        case 8:
            try transaction {
                try execute("ALTER TABLE reminder_links ADD COLUMN last_checked_at TEXT")
                // Device-local authorization history. Deliberately not in portable packages.
                try execute("""
                CREATE TABLE reminder_access (
                  id TEXT PRIMARY KEY, version INTEGER NOT NULL UNIQUE CHECK(version>=1), calendar_id TEXT NOT NULL,
                  title TEXT NOT NULL, enabled INTEGER NOT NULL CHECK(enabled IN (0,1)), created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=9")
            }
        case 9:
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    for table in ["claims", "claim_reviews"] {
                        guard let original = try query("SELECT sql FROM sqlite_master WHERE name=?", [table]).first?["sql"] else { throw VoiceOSError("认知表缺失，不能升级") }
                        let revised = original.replacingOccurrences(of: "CREATE TABLE \(table)", with: "CREATE TABLE \(table)_next").replacingOccurrences(of: "'external','ai_candidate','unresolved'", with: "'external','ai_candidate','unresolved','user_tentative'")
                        try execute(revised)
                        try execute("INSERT INTO \(table)_next SELECT * FROM \(table)")
                        try execute("DROP TABLE \(table)")
                        try execute("ALTER TABLE \(table)_next RENAME TO \(table)")
                    }
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("认知升级引用校验失败") }
                    try execute("ALTER TABLE claims ADD COLUMN action_json TEXT")
                    try execute("ALTER TABLE actions ADD COLUMN auto_send INTEGER NOT NULL DEFAULT 0 CHECK(auto_send IN (0,1))")
                    try execute("PRAGMA user_version=10")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")
        case 10:
            try transaction {
                try execute("ALTER TABLE sources ADD COLUMN feedback_json TEXT")
                try execute("""
                CREATE TABLE action_feedback (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id), action_version INTEGER NOT NULL CHECK(action_version>=1),
                  source_id TEXT NOT NULL UNIQUE REFERENCES sources(id), kind TEXT NOT NULL CHECK(kind IN ('outcome','reflection')), created_at TEXT NOT NULL, sequence INTEGER NOT NULL CHECK(sequence>=1), UNIQUE(action_id,sequence)
                )
                """)
                try execute("PRAGMA user_version=11")
            }
        case 11:
            try transaction {
                try execute("""
                CREATE TABLE relevance_attempts (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE, fingerprint TEXT NOT NULL,
                  snapshot_json TEXT NOT NULL, snapshot_digest TEXT NOT NULL, destination TEXT NOT NULL CHECK(destination IN ('local','cloud')),
                  provider TEXT NOT NULL, model TEXT NOT NULL, prompt_version TEXT NOT NULL, schema_version TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','rejected','unknown')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), created_at TEXT NOT NULL,
                  selection_json TEXT, result_digest TEXT, usage_json TEXT, error TEXT
                )
                """)
                try execute("""
                CREATE TABLE relevance_inputs (
                  id TEXT PRIMARY KEY, attempt_id TEXT NOT NULL REFERENCES relevance_attempts(id),
                  source_id TEXT NOT NULL REFERENCES sources(id), transcript_version_id TEXT NOT NULL REFERENCES transcript_versions(id),
                  policy_version INTEGER NOT NULL CHECK(policy_version>=1), ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                  UNIQUE(attempt_id,ordinal)
                )
                """)
                try execute("PRAGMA user_version=12")
            }
        case 12:
            try transaction {
                try execute("""
                CREATE TABLE cognitive_feedback_ignores (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE,
                  attempt_id TEXT NOT NULL REFERENCES relevance_attempts(id), candidate_id TEXT NOT NULL,
                  fingerprint TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE cognitive_feedback_preferences (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE,
                  version INTEGER NOT NULL UNIQUE CHECK(version>=1),
                  mode TEXT NOT NULL CHECK(mode IN ('normal','reduced','paused')), created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=13")
            }
        // Same columns, new microphone reservation/source semantics require a newer reader.
        case 13:
            try execute("PRAGMA user_version=14")
        case 14:
            try transaction {
                try execute("""
                CREATE TABLE conversations (
                  id TEXT PRIMARY KEY, entry_command_id TEXT NOT NULL UNIQUE,
                  entry_context_id TEXT NOT NULL REFERENCES contexts(id), version INTEGER NOT NULL CHECK(version>=1),
                  state TEXT NOT NULL CHECK(state IN ('active','ended')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  end_command_id TEXT UNIQUE, created_at TEXT NOT NULL, ended_at TEXT
                )
                """)
                try execute("""
                CREATE TABLE conversation_user_turns (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE,
                  conversation_id TEXT NOT NULL REFERENCES conversations(id), ordinal INTEGER NOT NULL CHECK(ordinal>=1),
                  source_id TEXT NOT NULL REFERENCES sources(id), context_id TEXT NOT NULL REFERENCES contexts(id),
                  speaker TEXT NOT NULL CHECK(speaker='user'), created_at TEXT NOT NULL,
                  UNIQUE(conversation_id,ordinal), UNIQUE(conversation_id,source_id)
                )
                """)
                try execute("PRAGMA user_version=15")
            }
        case 15:
            try transaction {
                try execute("""
                CREATE TABLE discussion_attempts (
                  id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES conversations(id),
                  reply_to_turn_id TEXT NOT NULL REFERENCES conversation_user_turns(id), context_id TEXT NOT NULL REFERENCES contexts(id),
                  destination TEXT NOT NULL CHECK(destination IN ('local','cloud')), provider TEXT NOT NULL, model TEXT NOT NULL,
                  prompt_version TEXT NOT NULL, schema_version TEXT NOT NULL, snapshot_json TEXT NOT NULL, snapshot_digest TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','rejected','unknown')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), result_json TEXT, result_digest TEXT,
                  usage_json TEXT, error TEXT, created_at TEXT NOT NULL, UNIQUE(conversation_id,reply_to_turn_id)
                )
                """)
                try execute("PRAGMA user_version=16")
            }
        case 16:
            try transaction {
                try execute("ALTER TABLE model_attempts ADD COLUMN execution_kind TEXT NOT NULL DEFAULT 'model_request' CHECK(execution_kind IN ('model_request','discussion_derivation'))")
                try execute("""
                CREATE TABLE discussion_claim_derivations (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE,
                  discussion_attempt_id TEXT NOT NULL REFERENCES discussion_attempts(id),
                  part_index INTEGER NOT NULL CHECK(part_index>=0 AND part_index<8), part_digest TEXT NOT NULL,
                  reference_kind TEXT NOT NULL CHECK(reference_kind IN ('model_citation','context_anchor')),
                  model_attempt_id TEXT NOT NULL UNIQUE REFERENCES model_attempts(id),
                  claim_id TEXT UNIQUE REFERENCES claims(id), state TEXT NOT NULL CHECK(state IN ('pending','completed')),
                  created_at TEXT NOT NULL, UNIQUE(discussion_attempt_id,part_index)
                )
                """)
                try execute("PRAGMA user_version=17")
            }
        case 17:
            try transaction {
                try execute("""
                CREATE TABLE conversation_outcome_attempts (
                  id TEXT PRIMARY KEY REFERENCES model_attempts(id),
                  conversation_id TEXT NOT NULL UNIQUE REFERENCES conversations(id),
                  conversation_version INTEGER NOT NULL CHECK(conversation_version>1),
                  snapshot_json TEXT NOT NULL, snapshot_digest TEXT NOT NULL,
                  result_json TEXT, result_digest TEXT, created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=18")
            }
        case 18:
            try transaction {
                try execute("ALTER TABLE model_attempts ADD COLUMN producer_sequence INTEGER CHECK(producer_sequence IS NULL OR (typeof(producer_sequence)='integer' AND producer_sequence>0))")
                try backfillModelProducerSequence()
                try execute("CREATE UNIQUE INDEX model_producer_sequence ON model_attempts(producer_sequence)")
                try execute("PRAGMA user_version=19")
            }
        case 19:
            try transaction {
                try execute("""
                CREATE TABLE english_feedback_attempts (
                  id TEXT PRIMARY KEY REFERENCES model_attempts(id),
                  current_source_id TEXT NOT NULL REFERENCES sources(id),
                  prior_source_ids_json TEXT NOT NULL,
                  snapshot_json TEXT NOT NULL,
                  snapshot_digest TEXT NOT NULL,
                  result_json TEXT,
                  result_digest TEXT,
                  usage_json TEXT,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  error TEXT,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=20")
            }
        case 20:
            try transaction {
                try execute("""
                CREATE TABLE expression_association_attempts (
                  id TEXT PRIMARY KEY,
                  request_key TEXT NOT NULL UNIQUE,
                  context_id TEXT NOT NULL REFERENCES contexts(id),
                  current_source_id TEXT NOT NULL REFERENCES sources(id),
                  destination TEXT NOT NULL CHECK(destination IN ('local','cloud')),
                  provider TEXT NOT NULL, model TEXT NOT NULL,
                  prompt_version TEXT NOT NULL, schema_version TEXT NOT NULL,
                  snapshot_json TEXT NOT NULL, snapshot_digest TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  result_json TEXT, result_digest TEXT, usage_json TEXT, error TEXT,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=21")
            }
        case 21:
            try transaction {
                try execute("""
                CREATE TABLE expression_association_ignores (
                  id TEXT PRIMARY KEY,
                  command_id TEXT NOT NULL UNIQUE,
                  attempt_id TEXT NOT NULL REFERENCES expression_association_attempts(id),
                  candidate_id TEXT NOT NULL,
                  relation TEXT NOT NULL CHECK(relation IN ('continuation','qualification','possibleCorrection','sameQuestion')),
                  fingerprint TEXT NOT NULL UNIQUE,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=22")
            }
        case 22:
            try transaction {
                try execute("ALTER TABLE claims ADD COLUMN content_kind TEXT CHECK(content_kind IS NULL OR content_kind IN ('statement','question','hypothesis','reflection','unclassified'))")
                try execute("PRAGMA user_version=23")
            }
        case 23:
            try transaction {
                try execute("CREATE TABLE questions(id TEXT PRIMARY KEY,claim_id TEXT NOT NULL UNIQUE REFERENCES claims(id),seed_json TEXT NOT NULL,seed_digest TEXT NOT NULL,version INTEGER NOT NULL CHECK(version>0),status TEXT NOT NULL CHECK(status IN ('open','exploring','resolved','closed')),validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),created_at TEXT NOT NULL)")
                try execute("CREATE TABLE question_revisions(id TEXT PRIMARY KEY,question_id TEXT NOT NULL REFERENCES questions(id),command_id TEXT NOT NULL UNIQUE,from_version INTEGER NOT NULL,to_version INTEGER NOT NULL,from_status TEXT NOT NULL,to_status TEXT NOT NULL,input_json TEXT NOT NULL,input_digest TEXT NOT NULL,actor TEXT NOT NULL CHECK(actor='user'),created_at TEXT NOT NULL,UNIQUE(question_id,to_version),CHECK(to_version=from_version+1))")
                try execute("PRAGMA user_version=24")
            }
        case 24:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS processing_intents (
                  id TEXT PRIMARY KEY,
                  command_id TEXT NOT NULL UNIQUE,
                  command_fingerprint TEXT NOT NULL,
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  source_version_id TEXT NOT NULL,
                  transcript_version_id TEXT NOT NULL REFERENCES transcript_versions(id),
                  policy_version INTEGER NOT NULL CHECK(policy_version>=1),
                  snapshot_json TEXT NOT NULL,
                  snapshot_digest TEXT NOT NULL,
                  cognition_provider TEXT NOT NULL,
                  cognition_model TEXT NOT NULL,
                  cognition_prompt_version TEXT NOT NULL,
                  cognition_schema_version TEXT NOT NULL,
                  cognition_destination TEXT NOT NULL CHECK(cognition_destination IN ('local','cloud')),
                  association_provider TEXT NOT NULL,
                  association_model TEXT NOT NULL,
                  association_prompt_version TEXT NOT NULL,
                  association_schema_version TEXT NOT NULL,
                  association_destination TEXT NOT NULL CHECK(association_destination IN ('local','cloud')),
                  state TEXT NOT NULL CHECK(state IN ('queued','running','completed','unknown','blocked','cancelled','frozen','rejected')),
                  phase TEXT NOT NULL CHECK(phase IN ('queued','cognition','association','completed')),
                  cognition_attempt_id TEXT REFERENCES model_attempts(id),
                  association_attempt_id TEXT REFERENCES expression_association_attempts(id),
                  error TEXT,
                  cancel_reason TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS processing_intents_source ON processing_intents(source_id,created_at,id)")
                try execute("CREATE INDEX IF NOT EXISTS processing_intents_state ON processing_intents(state,created_at,id)")
                try execute("PRAGMA user_version=25")
            }
        case 25:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS recording_processing_requests (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE,
                  source_id TEXT NOT NULL UNIQUE REFERENCES sources(id), source_version_id TEXT NOT NULL,
                  policy_version INTEGER NOT NULL, cognition_json TEXT NOT NULL, association_json TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('waiting','enqueued','blocked','cancelled','frozen')),
                  processing_intent_id TEXT REFERENCES processing_intents(id), error TEXT,
                  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=26")
            }
        case 26:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS segmented_processing_batches (
                  id TEXT PRIMARY KEY, command_id TEXT NOT NULL UNIQUE, command_fingerprint TEXT NOT NULL,
                  source_id TEXT NOT NULL REFERENCES sources(id), source_version_id TEXT NOT NULL,
                  transcript_version_id TEXT NOT NULL REFERENCES transcript_versions(id), policy_version INTEGER NOT NULL,
                  scope_json TEXT NOT NULL, scope_digest TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('queued','blocked','cancelled','frozen')),
                  error TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS segmented_batches_source ON segmented_processing_batches(source_id,created_at,id)")
                try execute("PRAGMA user_version=27")
            }
        case 27:
            try transaction {
                guard let original = try query("SELECT sql FROM sqlite_master WHERE name='segmented_processing_batches'").first?["sql"] else { throw VoiceOSError("缺少分段批次表") }
                let revised = original.replacingOccurrences(of:"segmented_processing_batches",with:"segmented_batches_next")
                    .replacingOccurrences(of:"'frozen'",with:"'frozen','unknown','rejected'")
                try execute(revised)
                try execute("INSERT INTO segmented_batches_next SELECT * FROM segmented_processing_batches")
                try execute("DROP TABLE segmented_processing_batches")
                try execute("ALTER TABLE segmented_batches_next RENAME TO segmented_processing_batches")
                try execute("CREATE INDEX segmented_batches_source ON segmented_processing_batches(source_id,created_at,id)")
                try execute("""
                CREATE TABLE IF NOT EXISTS segmented_extraction_attempts (
                  id TEXT PRIMARY KEY, batch_id TEXT NOT NULL REFERENCES segmented_processing_batches(id), segment_id TEXT NOT NULL,
                  producer_sequence INTEGER NOT NULL UNIQUE CHECK(typeof(producer_sequence)='integer' AND producer_sequence>0),
                  input_json TEXT NOT NULL, input_digest TEXT NOT NULL,
                  result_json TEXT, result_digest TEXT, usage_json TEXT,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), error TEXT,
                  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, UNIQUE(batch_id,segment_id)
                )
                """)
                try execute("PRAGMA user_version=28")
            }
        case 28:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS segmented_aggregation_attempts (
                  id TEXT PRIMARY KEY, batch_id TEXT NOT NULL UNIQUE REFERENCES segmented_processing_batches(id),
                  producer_sequence INTEGER NOT NULL UNIQUE CHECK(typeof(producer_sequence)='integer' AND producer_sequence>0),
                  input_json TEXT NOT NULL, input_digest TEXT NOT NULL,
                  result_json TEXT, result_digest TEXT, usage_json TEXT,
                  state TEXT NOT NULL CHECK(state IN ('reserved','completed','unknown','rejected')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), error TEXT,
                  created_at TEXT NOT NULL, updated_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=29")
            }

        case 29:
            guard let original=try query("SELECT sql FROM sqlite_master WHERE name='model_attempts'").first?["sql"] else { throw VoiceOSError("缺少模型记录表") }
            let revised=original.replacingOccurrences(of:"^CREATE TABLE (?:\"model_attempts\"|model_attempts)",with:"CREATE TABLE model_attempts_next",options:.regularExpression)
                .replacingOccurrences(of:"'model_request','discussion_derivation')",with:"'model_request','discussion_derivation','segmented_derivation')")
            let indexes=try query("SELECT sql FROM sqlite_master WHERE type='index' AND tbl_name='model_attempts' AND sql IS NOT NULL").compactMap { $0["sql"] }
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    try execute(revised)
                    try execute("INSERT INTO model_attempts_next SELECT * FROM model_attempts")
                    try execute("DROP TABLE model_attempts")
                    try execute("ALTER TABLE model_attempts_next RENAME TO model_attempts")
                    for sql in indexes { try execute(sql) }
                    try execute("""
                    CREATE TABLE IF NOT EXISTS segmented_cognitive_commits (
                      id TEXT PRIMARY KEY REFERENCES segmented_aggregation_attempts(id),
                      batch_id TEXT NOT NULL UNIQUE REFERENCES segmented_processing_batches(id),
                      model_attempt_id TEXT NOT NULL UNIQUE REFERENCES model_attempts(id),
                      proposals_json TEXT NOT NULL, proposals_digest TEXT NOT NULL, created_at TEXT NOT NULL
                    )
                    """)
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("聚合认知升级引用校验失败") }
                    try execute("PRAGMA user_version=30")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")

        case 30:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS recording_segment_plans (
                  id TEXT PRIMARY KEY REFERENCES recording_processing_requests(id),
                  extraction_json TEXT NOT NULL, aggregation_json TEXT NOT NULL,
                  batch_id TEXT UNIQUE REFERENCES segmented_processing_batches(id), association_state TEXT, created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=31")
            }

        case 31:
            try transaction {
                try execute("""
                CREATE TABLE reminder_status_resolutions (
                  id TEXT PRIMARY KEY, link_id TEXT NOT NULL REFERENCES reminder_links(id),
                  observation_id TEXT NOT NULL REFERENCES reminder_observations(id),
                  action_revision_id TEXT NOT NULL UNIQUE REFERENCES action_revisions(id),
                  base_action_version INTEGER NOT NULL CHECK(base_action_version>=1),
                  action_version INTEGER NOT NULL CHECK(action_version>base_action_version),
                  access_version INTEGER NOT NULL CHECK(access_version>=1),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                  UNIQUE(link_id,action_version)
                )
                """)
                try execute("PRAGMA user_version=32")
            }

        case 32:
            try transaction {
                try execute("""
                CREATE TABLE reminder_time_observations (
                  id TEXT PRIMARY KEY REFERENCES reminder_observations(id), due_json TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=33")
            }
        case 33:
            try transaction {
                try execute("""
                CREATE TABLE action_schedule_intents (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id),
                  action_version INTEGER NOT NULL CHECK(action_version>=1), schedule_version INTEGER NOT NULL CHECK(schedule_version>=1),
                  due_json TEXT NOT NULL, authority TEXT NOT NULL CHECK(authority IN ('ai_flexible','user_commitment')),
                  actor TEXT NOT NULL CHECK(actor IN ('user','ai')), raw_expression TEXT NOT NULL,
                  anchor_event_time TEXT NOT NULL, anchor_time_zone TEXT NOT NULL,
                  base_observation_id TEXT REFERENCES reminder_observations(id),
                  base_authority TEXT NOT NULL CHECK(base_authority IN ('ai_flexible','user_commitment','external_manual','unknown')),
                  access_version INTEGER CHECK(access_version>=1), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                  UNIQUE(action_id,schedule_version)
                )
                """)
                try execute("PRAGMA user_version=34")
            }
        case 34:
            try transaction {
                try execute("""
                CREATE TABLE reminder_schedule_operations (
                  id TEXT PRIMARY KEY, intent_id TEXT NOT NULL UNIQUE REFERENCES action_schedule_intents(id),
                  link_id TEXT NOT NULL REFERENCES reminder_links(id),
                  expected_observation_id TEXT NOT NULL REFERENCES reminder_observations(id),
                  access_version INTEGER NOT NULL CHECK(access_version>=1), before_json TEXT NOT NULL, desired_json TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('reserved','unknown','confirmed','observed','conflict','blocked')),
                  attempted INTEGER NOT NULL CHECK(attempted IN (0,1)), save_acknowledged INTEGER NOT NULL CHECK(save_acknowledged IN (0,1)),
                  result_observation_id TEXT REFERENCES reminder_observations(id), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  reason TEXT NOT NULL, command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL,
                  created_at TEXT NOT NULL, checked_at TEXT
                )
                """)
                try execute("PRAGMA user_version=35")
            }
        case 35:
            try transaction {
                try execute("""
                CREATE TABLE reminder_schedule_grants (
                  id TEXT PRIMARY KEY, intent_id TEXT NOT NULL UNIQUE REFERENCES action_schedule_intents(id),
                  link_id TEXT NOT NULL REFERENCES reminder_links(id), observation_id TEXT NOT NULL REFERENCES reminder_observations(id),
                  access_version INTEGER NOT NULL CHECK(access_version>=1), before_json TEXT NOT NULL, desired_json TEXT NOT NULL,
                  effect_digest TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor='user'), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE reminder_schedule_grant_revocations (
                  id TEXT PRIMARY KEY, grant_id TEXT NOT NULL UNIQUE REFERENCES reminder_schedule_grants(id),
                  actor TEXT NOT NULL CHECK(actor='user'), reason TEXT NOT NULL,
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
                )
                """)
                try execute("ALTER TABLE reminder_schedule_operations ADD COLUMN grant_id TEXT REFERENCES reminder_schedule_grants(id)")
                try execute("PRAGMA user_version=36")
            }
        case 36:
            try transaction {
                try execute("""
                CREATE TABLE reminder_schedule_bases (
                  id TEXT PRIMARY KEY, intent_id TEXT NOT NULL UNIQUE REFERENCES action_schedule_intents(id),
                  authority TEXT NOT NULL CHECK(authority IN ('ai_flexible','user_commitment','external_manual')),
                  operation_id TEXT REFERENCES reminder_schedule_operations(id)
                )
                """)
                try execute("PRAGMA user_version=37")
            }
        case 37:
            try transaction {
                try execute("""
                CREATE TABLE reminder_compensation_plans (
                  id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id), action_version INTEGER NOT NULL CHECK(action_version>=1),
                  schedule_version INTEGER NOT NULL CHECK(schedule_version>=1), link_id TEXT NOT NULL REFERENCES reminder_links(id),
                  observation_id TEXT NOT NULL REFERENCES reminder_observations(id), access_version INTEGER NOT NULL CHECK(access_version>=1),
                  roots_json TEXT NOT NULL, operations_json TEXT NOT NULL, impact_digest TEXT NOT NULL,
                  before_json TEXT NOT NULL, desired_json TEXT NOT NULL, effect_digest TEXT NOT NULL UNIQUE,
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')), command_id TEXT NOT NULL UNIQUE,
                  input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE reminder_compensation_grants (
                  id TEXT PRIMARY KEY, plan_id TEXT NOT NULL UNIQUE REFERENCES reminder_compensation_plans(id),
                  effect_digest TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor='user'),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE reminder_compensation_revocations (
                  id TEXT PRIMARY KEY, grant_id TEXT NOT NULL UNIQUE REFERENCES reminder_compensation_grants(id),
                  actor TEXT NOT NULL CHECK(actor='user'), reason TEXT NOT NULL,
                  command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE reminder_compensation_operations (
                  id TEXT PRIMARY KEY, plan_id TEXT NOT NULL UNIQUE REFERENCES reminder_compensation_plans(id),
                  grant_id TEXT NOT NULL REFERENCES reminder_compensation_grants(id), link_id TEXT NOT NULL REFERENCES reminder_links(id),
                  state TEXT NOT NULL CHECK(state IN ('reserved','unknown','confirmed','observed','conflict','blocked')),
                  attempted INTEGER NOT NULL CHECK(attempted IN (0,1)), save_acknowledged INTEGER NOT NULL CHECK(save_acknowledged IN (0,1)),
                  result_observation_id TEXT REFERENCES reminder_observations(id), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                  reason TEXT NOT NULL, command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL,
                  created_at TEXT NOT NULL, checked_at TEXT
                )
                """)
                try execute("PRAGMA user_version=38")
            }
        case 38:
            try transaction {
                try execute("ALTER TABLE actions ADD COLUMN intent_json TEXT")
                try execute("PRAGMA user_version=39")
            }
        case 39:
            try transaction {
                // Three product follow-ups share one recording-owned JSON history.
                try execute("ALTER TABLE sources ADD COLUMN followup_json TEXT")
                try execute("PRAGMA user_version=40")
            }
        case 40:
            try transaction {
                try execute("ALTER TABLE sources ADD COLUMN presentation_json TEXT")
                try execute("PRAGMA user_version=41")
            }
        case 41:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS reflection_questions(
                  id TEXT PRIMARY KEY,title TEXT NOT NULL,title_source_id TEXT NOT NULL REFERENCES sources(id),
                  version INTEGER NOT NULL DEFAULT 1 CHECK(version>=1),created_at TEXT NOT NULL,updated_at TEXT NOT NULL)
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS reflection_question_entries(
                  id TEXT PRIMARY KEY,question_id TEXT NOT NULL REFERENCES reflection_questions(id),
                  kind TEXT NOT NULL CHECK(kind IN ('observation','change','experiment','result')),text TEXT NOT NULL,
                  source_id TEXT NOT NULL REFERENCES sources(id),source_ids_json TEXT NOT NULL,
                  note_version_id TEXT NOT NULL,evidence_versions_json TEXT NOT NULL,
                  sequence INTEGER NOT NULL CHECK(sequence>=1),created_at TEXT NOT NULL,
                  state TEXT NOT NULL DEFAULT 'active' CHECK(state IN ('active','inactive')),UNIQUE(question_id,sequence))
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS reflection_question_sources(
                  id TEXT NOT NULL UNIQUE,question_id TEXT NOT NULL REFERENCES reflection_questions(id),
                  source_id TEXT NOT NULL REFERENCES sources(id),PRIMARY KEY(question_id,source_id))
                """)
                try execute("PRAGMA user_version=42")
            }
        case 42:
            try transaction {
                try execute("""
                CREATE TABLE assistant_executions (
                  id TEXT PRIMARY KEY,action_id TEXT NOT NULL REFERENCES actions(id),action_version INTEGER NOT NULL,
                  input_json TEXT NOT NULL,sequence INTEGER NOT NULL UNIQUE CHECK(sequence>=1),instruction_source_id TEXT REFERENCES sources(id),question_id TEXT REFERENCES reflection_questions(id),
                  state TEXT NOT NULL CHECK(state IN ('queued','running','completed','failed','cancelled')),
                  validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),assessment_json TEXT,result_json TEXT,
                  result_source_id TEXT UNIQUE REFERENCES sources(id),error TEXT,created_at TEXT NOT NULL,updated_at TEXT NOT NULL)
                """)
                try execute("""
                CREATE TABLE assistant_assessments (
                  id TEXT PRIMARY KEY,action_id TEXT NOT NULL REFERENCES actions(id),action_version INTEGER NOT NULL,
                  input_json TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN ('running','completed','failed')),
                  assessment_json TEXT,error TEXT,created_at TEXT NOT NULL,UNIQUE(action_id,action_version))
                """)
                try execute("PRAGMA user_version=43")
            }
        case 43:
            try transaction {
                try execute("""
                CREATE TABLE reflection_topic_feedback(
                  id TEXT PRIMARY KEY,question_id TEXT NOT NULL UNIQUE REFERENCES reflection_questions(id),
                  mode TEXT NOT NULL DEFAULT 'normal' CHECK(mode IN ('normal','reduced','paused')),
                  snoozed_until TEXT,reviewed_at TEXT)
                """)
                try execute("PRAGMA user_version=44")
            }
        case 44:
            try transaction {
                try execute("""
                CREATE TABLE knowledge_reviews(
                  id TEXT PRIMARY KEY,source_id TEXT NOT NULL REFERENCES sources(id),input_digest TEXT NOT NULL,input_json TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('queued','running','completed','failed','frozen')),
                  result_json TEXT,response_ids_json TEXT NOT NULL,error TEXT,created_at TEXT NOT NULL)
                """)
                try execute("PRAGMA user_version=45")
            }
        case 45:
            try transaction {
                try execute("ALTER TABLE reflection_questions ADD COLUMN organization_json TEXT")
                try execute("ALTER TABLE reflection_questions ADD COLUMN ai_named INTEGER NOT NULL DEFAULT 0")
                try execute("CREATE TABLE workspace_briefing(id TEXT PRIMARY KEY,context_id TEXT NOT NULL REFERENCES contexts(id),result_json TEXT NOT NULL)")
                try execute("PRAGMA user_version=46")
            }
        case 46:
            guard var revised = try query("SELECT sql FROM sqlite_master WHERE name='sources'").first?["sql"], revised.contains("'reference_only'"),
                  let nameRange = revised.range(of: #"(?i)^CREATE TABLE\s+"?sources"?"#,options:.regularExpression) else { throw VoiceOSError("来源表无法升级回收站") }
            revised.replaceSubrange(nameRange,with:"CREATE TABLE sources_next")
            revised = revised.replacingOccurrences(of: "'reference_only'", with: "'reference_only','trashed'")
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    try execute(revised)
                    try execute("INSERT INTO sources_next SELECT * FROM sources")
                    try execute("DROP TABLE sources")
                    try execute("ALTER TABLE sources_next RENAME TO sources")
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("资料库升级引用校验失败") }
                    try execute("PRAGMA user_version=47")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")
        case 47:
            try transaction {
                try execute("""
                CREATE TABLE panorama_attempts (
                    id TEXT PRIMARY KEY,digest TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN ('running','completed','failed','unknown')),
                    input_json TEXT NOT NULL,snapshot_json TEXT,generation_receipt TEXT,verification_receipt TEXT,error TEXT,created_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX panorama_digest ON panorama_attempts(digest)")
                try execute("PRAGMA user_version=48")
            }

        case 48:
            try transaction {
                try execute("""
                CREATE TABLE panorama_steps (
                    id TEXT PRIMARY KEY,attempt_id TEXT NOT NULL REFERENCES panorama_attempts(id),
                    stage TEXT NOT NULL,scope_id TEXT NOT NULL,input_digest TEXT NOT NULL,
                    state TEXT NOT NULL CHECK(state IN ('running','completed','failed','unknown')),
                    input_json TEXT NOT NULL,result_json TEXT,receipt_json TEXT,error TEXT,
                    created_at TEXT NOT NULL,finished_at TEXT
                )
                """)
                try execute("CREATE INDEX panorama_step_reuse ON panorama_steps(attempt_id,stage,scope_id,input_digest,state)")
                try execute("PRAGMA user_version=49")
            }

        case 49:
            try transaction {
                try execute("""
                CREATE TABLE panorama_theme_replies (
                    region_id TEXT NOT NULL,digest TEXT NOT NULL,reply TEXT NOT NULL,
                    model TEXT NOT NULL,prompt_version TEXT NOT NULL,
                    state TEXT NOT NULL CHECK(state='completed'),
                    created_at TEXT NOT NULL,PRIMARY KEY(region_id,digest)
                )
                """)
                try execute("PRAGMA user_version=50")
            }

        case 50:
            try transaction {
                try execute("""
                CREATE TABLE panorama_themes (
                    id TEXT PRIMARY KEY,title TEXT NOT NULL,created_at TEXT NOT NULL,last_seen_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE panorama_theme_batches (
                    attempt_id TEXT NOT NULL REFERENCES panorama_attempts(id),
                    phase TEXT NOT NULL CHECK(phase IN ('synthesis','completed')),
                    theme_count INTEGER NOT NULL,created_at TEXT NOT NULL,
                    PRIMARY KEY(attempt_id,phase)
                )
                """)
                try execute("""
                CREATE TABLE panorama_theme_appearances (
                    attempt_id TEXT NOT NULL,phase TEXT NOT NULL CHECK(phase IN ('synthesis','completed')),
                    theme_id TEXT NOT NULL REFERENCES panorama_themes(id),raw_region_id TEXT NOT NULL,
                    region_title TEXT NOT NULL,question_titles_json TEXT NOT NULL,claim_ids_json TEXT NOT NULL,
                    source_ids_json TEXT NOT NULL,quote_keys_json TEXT NOT NULL,
                    match_kind TEXT NOT NULL CHECK(match_kind IN ('exact','matched','new')),match_score REAL,
                    created_at TEXT NOT NULL,PRIMARY KEY(attempt_id,phase,theme_id),
                    FOREIGN KEY(attempt_id,phase) REFERENCES panorama_theme_batches(attempt_id,phase)
                )
                """)
                try execute("CREATE INDEX panorama_theme_appearance_theme ON panorama_theme_appearances(theme_id,created_at)")
                try execute("PRAGMA user_version=51")
            }

        case 51:
            try transaction {
                try execute("""
                CREATE TABLE task_initiations (
                  id TEXT PRIMARY KEY,
                  command_id TEXT NOT NULL UNIQUE,
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  transcript_version_id TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('clarify','draft','confirmed')),
                  route TEXT NOT NULL CHECK(route IN ('agent_handoff','guided_start','clarify','capture_only')),
                  input_json TEXT NOT NULL,
                  proposal_json TEXT NOT NULL,
                  edited_artifact TEXT,
                  copied_at TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  CHECK((state='clarify') = (route='clarify'))
                )
                """)
                try execute("CREATE INDEX task_initiation_created ON task_initiations(created_at, id)")
                try execute("PRAGMA user_version=52")
            }

        case 52:
            try transaction {
                for statement in ActionReviewSchema.migration53 { try execute(statement) }
                try execute("PRAGMA user_version=53")
            }

        case 53:
            try transaction {
                try execute("""
                CREATE TABLE action_clarifications (
                  action_id TEXT PRIMARY KEY REFERENCES actions(id),
                  decision TEXT NOT NULL CHECK(decision IN ('commit','opportunity','not')),
                  command_id TEXT NOT NULL UNIQUE,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=54")
            }

        case 54:
            try transaction {
                try execute("""
                CREATE TABLE action_focus (
                  action_id TEXT PRIMARY KEY REFERENCES actions(id),
                  created_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE source_reading_states (
                  source_id TEXT PRIMARY KEY REFERENCES sources(id),
                  state TEXT NOT NULL CHECK(state IN ('unread','reading','read')),
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE claim_notes (
                  claim_id TEXT PRIMARY KEY REFERENCES claims(id),
                  body TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE topic_claim_confirmations (
                  topic_id TEXT NOT NULL,
                  claim_id TEXT NOT NULL REFERENCES claims(id),
                  command_id TEXT NOT NULL UNIQUE,
                  created_at TEXT NOT NULL,
                  PRIMARY KEY(topic_id, claim_id)
                )
                """)
                try execute("""
                CREATE TABLE source_capture_metadata (
                  source_id TEXT PRIMARY KEY REFERENCES sources(id),
                  source_url TEXT,
                  captured_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=55")
            }

        case 55:
            try transaction {
                try execute("""
                CREATE TABLE source_attachments (
                  source_id TEXT PRIMARY KEY REFERENCES sources(id),
                  relative_path TEXT NOT NULL,
                  mime TEXT NOT NULL,
                  bytes INTEGER NOT NULL,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=56")
            }

        case 56:
            try transaction {
                try execute("ALTER TABLE source_capture_metadata ADD COLUMN context TEXT")
                try execute("PRAGMA user_version=57")
            }

        case 57:
            try transaction {
                try execute("""
                CREATE TABLE action_subtasks (
                  id TEXT PRIMARY KEY,
                  action_id TEXT NOT NULL REFERENCES actions(id),
                  title TEXT NOT NULL,
                  done INTEGER NOT NULL DEFAULT 0,
                  ordinal INTEGER NOT NULL,
                  created_at TEXT NOT NULL,
                  completed_at TEXT
                )
                """)
                try execute("CREATE INDEX action_subtask_action ON action_subtasks(action_id, ordinal)")
                try execute("""
                CREATE TABLE action_estimates (
                  action_id TEXT PRIMARY KEY REFERENCES actions(id),
                  minutes INTEGER NOT NULL CHECK(minutes IN (15,30,60)),
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE source_chapters (
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  ordinal INTEGER NOT NULL,
                  title TEXT NOT NULL,
                  start_ms INTEGER NOT NULL,
                  PRIMARY KEY(source_id, ordinal)
                )
                """)
                try execute("""
                CREATE TABLE capture_templates (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL UNIQUE,
                  body TEXT NOT NULL,
                  created_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=58")
            }

        case 58:
            try transaction {
                do { try execute("CREATE VIRTUAL TABLE search_index USING fts5(kind UNINDEXED, ref_id UNINDEXED, title, body, tokenize='trigram')") }
                catch {
                    try execute("DROP TABLE IF EXISTS search_index")
                    try execute("CREATE VIRTUAL TABLE search_index USING fts5(kind UNINDEXED, ref_id UNINDEXED, title, body, tokenize='unicode61')")
                }
                try execute("CREATE TABLE search_index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                for table in ["sources", "claims", "actions", "transcripts"] {
                    try execute("CREATE TRIGGER search_dirty_\(table) AFTER UPDATE ON \(table) BEGIN INSERT OR REPLACE INTO search_index_meta(key, value) VALUES('dirty', '1'); END")
                }
                try execute("PRAGMA user_version=59")
            }

        case 59:
            try transaction {
                try execute("""
                CREATE TABLE action_recurrence (
                  action_id TEXT PRIMARY KEY REFERENCES actions(id),
                  series_id TEXT NOT NULL,
                  period TEXT NOT NULL CHECK(period IN ('daily','weekly','biweekly','monthly')),
                  created_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX action_recurrence_series ON action_recurrence(series_id)")
                try execute("""
                CREATE TABLE source_entities (
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  name TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('person','organization','term')),
                  sentence_ids TEXT NOT NULL,
                  mention_count INTEGER NOT NULL,
                  PRIMARY KEY(source_id, name)
                )
                """)
                try execute("PRAGMA user_version=60")
            }

        case 60:
            try transaction {
                try execute("""
                CREATE TABLE incremental_reading (
                  source_id TEXT PRIMARY KEY REFERENCES sources(id),
                  chunk_size INTEGER NOT NULL,
                  current_chunk INTEGER NOT NULL DEFAULT 0,
                  transcript_version_id TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=61")
            }

        case 61:
            // A CHECK constraint cannot be altered in place, so rebuild `actions`
            // to let an opportunity complete. Foreign keys stay off during the
            // swap so the child tables keep their references to the name.
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    try execute("""
                    CREATE TABLE actions_next (
                      id TEXT PRIMARY KEY, claim_id TEXT NOT NULL REFERENCES claims(id), claim_review_version INTEGER NOT NULL CHECK(claim_review_version>=0),
                      title TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task','opportunity','ai_suggestion')),
                      intent_actor TEXT NOT NULL CHECK(intent_actor IN ('user','ai')), note TEXT NOT NULL,
                      state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed')), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                      version INTEGER NOT NULL DEFAULT 1 CHECK(version>=1), command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                      auto_send INTEGER NOT NULL DEFAULT 0 CHECK(auto_send IN (0,1)), intent_json TEXT,
                      parent_id TEXT REFERENCES actions(id) ON DELETE SET NULL DEFERRABLE INITIALLY DEFERRED,
                      CHECK((kind='ai_suggestion' AND intent_actor='ai') OR (kind!='ai_suggestion' AND intent_actor='user')),
                      CHECK(state!='completed' OR kind IN ('task','opportunity'))
                    )
                    """)
                    try execute("""
                    INSERT INTO actions_next(id,claim_id,claim_review_version,title,kind,intent_actor,note,state,validity,version,command_id,input_fingerprint,created_at,auto_send,intent_json)
                    SELECT id,claim_id,claim_review_version,title,kind,intent_actor,note,state,validity,version,command_id,input_fingerprint,created_at,auto_send,intent_json FROM actions
                    """)
                    try execute("DROP TABLE actions")
                    try execute("ALTER TABLE actions_next RENAME TO actions")
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("资料库升级引用校验失败") }
                    // REPLACE fails when this trigger runs from an ON DELETE SET NULL action, so upsert.
                    try execute("CREATE TRIGGER search_dirty_actions AFTER UPDATE ON actions BEGIN INSERT INTO search_index_meta(key, value) VALUES('dirty', '1') ON CONFLICT(key) DO UPDATE SET value=excluded.value; END")
                    try execute("PRAGMA user_version=62")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")

        case 62:
            // Adds `someday` to both the action and its revision ledger. Foreign
            // keys stay off during the swap so child tables keep their references.
            try execute("PRAGMA foreign_keys=OFF")
            do {
                try transaction {
                    try execute("""
                    CREATE TABLE actions_next (
                      id TEXT PRIMARY KEY, claim_id TEXT NOT NULL REFERENCES claims(id), claim_review_version INTEGER NOT NULL CHECK(claim_review_version>=0),
                      title TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task','opportunity','ai_suggestion')),
                      intent_actor TEXT NOT NULL CHECK(intent_actor IN ('user','ai')), note TEXT NOT NULL,
                      state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed','someday')), validity TEXT NOT NULL CHECK(validity IN ('current','frozen')),
                      version INTEGER NOT NULL DEFAULT 1 CHECK(version>=1), command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL,
                      auto_send INTEGER NOT NULL DEFAULT 0 CHECK(auto_send IN (0,1)), intent_json TEXT,
                      parent_id TEXT REFERENCES actions(id) ON DELETE SET NULL DEFERRABLE INITIALLY DEFERRED,
                      CHECK((kind='ai_suggestion' AND intent_actor='ai') OR (kind!='ai_suggestion' AND intent_actor='user')),
                      CHECK(state!='completed' OR kind IN ('task','opportunity')),
                      CHECK(state!='someday' OR kind!='task')
                    )
                    """)
                    try execute("""
                    INSERT INTO actions_next(id,claim_id,claim_review_version,title,kind,intent_actor,note,state,validity,version,command_id,input_fingerprint,created_at,auto_send,intent_json,parent_id)
                    SELECT id,claim_id,claim_review_version,title,kind,intent_actor,note,state,validity,version,command_id,input_fingerprint,created_at,auto_send,intent_json,parent_id FROM actions
                    """)
                    try execute("DROP TABLE actions")
                    try execute("ALTER TABLE actions_next RENAME TO actions")
                    try execute("""
                    CREATE TABLE action_revisions_next (
                      id TEXT PRIMARY KEY, action_id TEXT NOT NULL REFERENCES actions(id), version INTEGER NOT NULL CHECK(version>1), from_version INTEGER NOT NULL,
                      state TEXT NOT NULL CHECK(state IN ('open','completed','dismissed','someday')), note TEXT NOT NULL, actor TEXT NOT NULL CHECK(actor IN ('user','external')),
                      command_id TEXT NOT NULL UNIQUE, input_fingerprint TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(action_id,version)
                    )
                    """)
                    try execute("INSERT INTO action_revisions_next(id,action_id,version,from_version,state,note,actor,command_id,input_fingerprint,created_at) SELECT id,action_id,version,from_version,state,note,actor,command_id,input_fingerprint,created_at FROM action_revisions")
                    try execute("DROP TABLE action_revisions")
                    try execute("ALTER TABLE action_revisions_next RENAME TO action_revisions")
                    guard try query("PRAGMA foreign_key_check").isEmpty else { throw VoiceOSError("资料库升级引用校验失败") }
                    try execute("CREATE TRIGGER search_dirty_actions AFTER UPDATE ON actions BEGIN INSERT INTO search_index_meta(key, value) VALUES('dirty', '1') ON CONFLICT(key) DO UPDATE SET value=excluded.value; END")
                    try execute("PRAGMA user_version=63")
                }
            } catch { try? execute("PRAGMA foreign_keys=ON"); throw error }
            try execute("PRAGMA foreign_keys=ON")

        case 63:
            try transaction {
                try execute("ALTER TABLE actions ADD COLUMN nature TEXT NOT NULL DEFAULT 'unknown' CHECK(nature IN ('question','goal','narration','unknown'))")
                // Backfill follows the extraction precedence: narration first, then
                // question (tag or question mark), then goal, else unknown.
                try execute("""
                UPDATE actions SET nature = CASE
                  WHEN instr(title,'【录音中活动】')>0 THEN 'narration'
                  WHEN instr(title,'【问题】')>0 OR instr(title,'?')>0 OR instr(title,'？')>0 THEN 'question'
                  WHEN instr(title,'【长期目标】')>0 THEN 'goal'
                  ELSE 'unknown' END
                """)
                try execute("PRAGMA user_version=64")
            }

        case 64:
            try transaction {
                let columns = try query("PRAGMA table_info(sources)").compactMap { $0["name"] }
                if !columns.contains("followup_digest") {
                    try execute("ALTER TABLE sources ADD COLUMN followup_digest TEXT")
                }
                // SQLite has no SHA-256; hash each stored archive once, in small
                // batches so a multi-megabyte archive never materializes twice.
                while true {
                    let rows = try query("SELECT id,followup_json FROM sources WHERE followup_json IS NOT NULL AND followup_digest IS NULL LIMIT 8")
                    if rows.isEmpty { break }
                    for row in rows {
                        guard let id = row["id"], let json = row["followup_json"] else { continue }
                        try execute("UPDATE sources SET followup_digest=? WHERE id=?", [VoiceOSStore.relevanceHash(Data(json.utf8)), id])
                    }
                }
                try execute("PRAGMA user_version=65")
            }

        case 65:
            try transaction {
                // A retried migration can find the table already created; the
                // version bump stays the single completion marker.
                let tables = try query("SELECT name FROM sqlite_master WHERE type='table' AND name='recent_clue_overrides'")
                if tables.isEmpty {
                    try execute("""
                    CREATE TABLE recent_clue_overrides (
                      clue TEXT PRIMARY KEY,
                      display_title TEXT,
                      merge_into TEXT,
                      hidden INTEGER NOT NULL DEFAULT 0 CHECK(hidden IN (0,1)),
                      updated_at TEXT NOT NULL,
                      command_id TEXT NOT NULL UNIQUE
                    )
                    """)
                }
                try execute("PRAGMA user_version=66")
            }

        case 66:
            try transaction {
                let columns = try query("PRAGMA table_info(sources)").compactMap { $0["name"] }
                if !columns.contains("followup_receipt_digest") {
                    try execute("ALTER TABLE sources ADD COLUMN followup_receipt_digest TEXT")
                }
                // One-time decode of every stored archive. Corrupt rows stay
                // without a digest and keep failing on read exactly as before.
                for row in try query("SELECT id,followup_digest,followup_json FROM sources WHERE followup_json IS NOT NULL AND followup_receipt_digest IS NULL ORDER BY created_at") {
                    guard let id = row["id"], let json = row["followup_json"],
                          let receipts = try? decodeWithPath([RecordingFollowupReceipt].self, from: Data(json.utf8), label: "跟进回执"),
                          let digest = try? VoiceOSStore.followupDigestJSON(receipts) else { continue }
                    let bodyDigest = row["followup_digest"] ?? VoiceOSStore.relevanceHash(Data(json.utf8))
                    try execute("UPDATE sources SET followup_digest=?,followup_receipt_digest=? WHERE id=?", [bodyDigest, digest, id])
                }
                try execute("PRAGMA user_version=67")
            }

        case 67:
            try transaction {
                // A retried migration can find the table already created; the
                // version bump stays the single completion marker.
                try execute("""
                CREATE TABLE IF NOT EXISTS knowledge_review_states(
                  review_id TEXT NOT NULL REFERENCES knowledge_reviews(id),
                  issue_id TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('seen','accepted','rejected')),
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY(review_id,issue_id))
                """)
                try execute("PRAGMA user_version=68")
            }

        case 68:
            try transaction {
                // Stage records make the skeleton and each body batch replayable
                // by digest; the primary key is the single idempotency marker.
                try execute("""
                CREATE TABLE IF NOT EXISTS topic_organization_stages(
                  digest TEXT NOT NULL,
                  stage TEXT NOT NULL CHECK(stage IN ('skeleton','body')),
                  scope TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('running','completed','failed')),
                  result_json TEXT,
                  error TEXT,
                  attempt_id TEXT,
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY(digest,stage,scope))
                """)
                try execute("PRAGMA user_version=69")
            }

        case 69:
            try transaction {
                // A retried migration can find the table already created; the
                // version bump stays the single completion marker.
                try execute("""
                CREATE TABLE IF NOT EXISTS source_extraction_flags(
                  source_id TEXT PRIMARY KEY REFERENCES sources(id),
                  state TEXT NOT NULL CHECK(state IN ('empty','acknowledged')),
                  detected_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL)
                """)
                try execute("PRAGMA user_version=70")
            }

        case 70:
            try transaction {
                // The batched skeleton adds a merge stage. SQLite cannot widen a
                // CHECK constraint in place, so rebuild the stage table; the
                // table and the version bump commit together.
                try execute("""
                CREATE TABLE IF NOT EXISTS topic_organization_stages_next(
                  digest TEXT NOT NULL,
                  stage TEXT NOT NULL CHECK(stage IN ('skeleton','skeleton-merge','body')),
                  scope TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('running','completed','failed')),
                  result_json TEXT,
                  error TEXT,
                  attempt_id TEXT,
                  updated_at TEXT NOT NULL,
                  PRIMARY KEY(digest,stage,scope))
                """)
                try execute("INSERT OR IGNORE INTO topic_organization_stages_next SELECT * FROM topic_organization_stages")
                try execute("DROP TABLE topic_organization_stages")
                try execute("ALTER TABLE topic_organization_stages_next RENAME TO topic_organization_stages")
                try execute("PRAGMA user_version=71")
            }

        case 71:
            try transaction {
                // The direct-answer route widens the route CHECK; SQLite cannot
                // alter it in place, so rebuild the table. The table and the
                // version bump commit together.
                try execute("""
                CREATE TABLE IF NOT EXISTS task_initiations_next (
                  id TEXT PRIMARY KEY,
                  command_id TEXT NOT NULL UNIQUE,
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  transcript_version_id TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('clarify','draft','confirmed')),
                  route TEXT NOT NULL CHECK(route IN ('agent_handoff','guided_start','clarify','capture_only','answer')),
                  input_json TEXT NOT NULL,
                  proposal_json TEXT NOT NULL,
                  edited_artifact TEXT,
                  copied_at TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  CHECK((state='clarify') = (route='clarify'))
                )
                """)
                try execute("INSERT OR IGNORE INTO task_initiations_next SELECT * FROM task_initiations")
                try execute("DROP TABLE task_initiations")
                try execute("ALTER TABLE task_initiations_next RENAME TO task_initiations")
                try execute("CREATE INDEX IF NOT EXISTS task_initiation_created ON task_initiations(created_at, id)")
                try execute("PRAGMA user_version=72")
            }

        case 72:
            try transaction {
                // Explicit exits from terminal intent states. Ignoring keeps the row
                // queryable; superseding points at the replacement understanding.
                // A retried migration can find the columns already added; the version
                // bump stays the single completion marker.
                let columns = try query("PRAGMA table_info(processing_intents)").compactMap { $0["name"] }
                if !columns.contains("ignored_at") {
                    try execute("ALTER TABLE processing_intents ADD COLUMN ignored_at TEXT")
                }
                if !columns.contains("ignore_reason") {
                    try execute("ALTER TABLE processing_intents ADD COLUMN ignore_reason TEXT")
                }
                if !columns.contains("superseded_by") {
                    try execute("ALTER TABLE processing_intents ADD COLUMN superseded_by TEXT")
                }
                try execute("PRAGMA user_version=73")
            }

        // Monitoring tables land after the failure-exit migration so a fresh
        // database and an upgraded one both pass through 73 before 74.
        case 73:
            try transaction {
                // Daily message monitoring is its own domain: sources, collected
                // messages, per-source cursors, daily reports and follow-up items.
                // It never writes claims, knowledge or actions.
                try execute("""
                CREATE TABLE IF NOT EXISTS monitor_sources (
                  id TEXT PRIMARY KEY,
                  kind TEXT NOT NULL CHECK(kind IN ('qq-group','website-column')),
                  display_name TEXT NOT NULL,
                  config_json TEXT NOT NULL,
                  enabled INTEGER NOT NULL DEFAULT 1,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS monitor_messages (
                  id TEXT PRIMARY KEY,
                  source_id TEXT NOT NULL REFERENCES monitor_sources(id),
                  external_id TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('text','image','file','forward','article','other')),
                  sender_name TEXT,
                  sent_at TEXT,
                  collected_at TEXT NOT NULL,
                  content TEXT NOT NULL,
                  content_sha256 TEXT NOT NULL,
                  meta_json TEXT,
                  UNIQUE(source_id, external_id)
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS monitor_message_source_time ON monitor_messages(source_id, sent_at)")
                try execute("""
                CREATE TABLE IF NOT EXISTS monitor_cursors (
                  source_id TEXT PRIMARY KEY REFERENCES monitor_sources(id),
                  cursor_json TEXT NOT NULL,
                  last_success_at TEXT,
                  last_error TEXT,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS monitor_reports (
                  id TEXT PRIMARY KEY,
                  report_date TEXT NOT NULL UNIQUE,
                  state TEXT NOT NULL CHECK(state IN ('complete','incomplete','failed')),
                  headline TEXT NOT NULL,
                  summary TEXT NOT NULL,
                  source_status_json TEXT NOT NULL,
                  item_count INTEGER NOT NULL DEFAULT 0,
                  created_at TEXT NOT NULL,
                  delivered_at TEXT,
                  delivery_state TEXT NOT NULL DEFAULT 'pending' CHECK(delivery_state IN ('pending','delivered','failed')),
                  delivery_error TEXT,
                  payload_json TEXT
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS monitor_items (
                  id TEXT PRIMARY KEY,
                  report_id TEXT NOT NULL REFERENCES monitor_reports(id),
                  title TEXT NOT NULL,
                  why_relevant TEXT NOT NULL,
                  suggested_action TEXT NOT NULL,
                  deadline_text TEXT,
                  deadline_date TEXT,
                  conditions TEXT,
                  evidence_quote TEXT NOT NULL,
                  source_refs_json TEXT NOT NULL,
                  uncertainty TEXT,
                  category TEXT NOT NULL CHECK(category IN ('applicable','needs_check')),
                  status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','done','dismissed')),
                  related_item_id TEXT,
                  first_seen_date TEXT NOT NULL,
                  last_updated_date TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS monitor_item_report ON monitor_items(report_id)")
                try execute("CREATE INDEX IF NOT EXISTS monitor_item_status ON monitor_items(status)")
                try execute("PRAGMA user_version=74")
            }

        case 74:
            try transaction {
                // Per-task reminder sync failures live here so one bad reminder
                // never freezes the batch. A later success, a confirmed link, or
                // an update no longer queued deletes the row (RemindersStore.swift).
                try execute("""
                CREATE TABLE IF NOT EXISTS reminder_sync_failures (
                  action_id TEXT NOT NULL,
                  stage TEXT NOT NULL,
                  reason TEXT NOT NULL,
                  failed_at TEXT NOT NULL,
                  PRIMARY KEY(action_id, stage)
                )
                """)
                try execute("PRAGMA user_version=75")
            }

        case 75:
            try transaction {
                // NULL marks a message no stored analysis has consumed yet, so a
                // failed or unauthorized run keeps its text retryable. A retried
                // migration can find the column already added; the version bump
                // stays the single completion marker.
                let columns = try query("PRAGMA table_info(monitor_messages)").compactMap { $0["name"] }
                if !columns.contains("analyzed_report_id") {
                    try execute("ALTER TABLE monitor_messages ADD COLUMN analyzed_report_id TEXT")
                }
                try execute("CREATE INDEX IF NOT EXISTS monitor_message_pending ON monitor_messages(source_id, analyzed_report_id)")
                try execute("PRAGMA user_version=76")
            }

        case 76:
            try transaction {
                // A note is the article-shaped rendering of one expression's member
                // sources. Saves are append-only so history survives; the expression
                // key canonicalizes member order, and created_at picks the latest.
                try execute("""
                CREATE TABLE IF NOT EXISTS material_notes (
                  id TEXT PRIMARY KEY,
                  expression_key TEXT NOT NULL,
                  transcript_versions_json TEXT NOT NULL,
                  model_identity TEXT,
                  created_at TEXT NOT NULL,
                  note_json TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS material_notes_expression ON material_notes(expression_key, created_at)")
                try execute("PRAGMA user_version=77")
            }

        case 77:
            try transaction {
                let columns = Set(try query("PRAGMA table_info(actions)").compactMap { $0["name"] })
                for (name, definition) in [("edited_title", "TEXT"), ("edited_note", "TEXT"), ("removed", "INTEGER NOT NULL DEFAULT 0")] where !columns.contains(name) {
                    try execute("ALTER TABLE actions ADD COLUMN \(name) \(definition)")
                }
                try execute("PRAGMA user_version=78")
            }

        case 78:
            try transaction {
                // 数值存规范十进制文本，比较在 Swift 侧做；更正追加新行指向旧行，历史不改写。
                try execute("""
                CREATE TABLE IF NOT EXISTS goal_periods (
                  goal_id TEXT PRIMARY KEY,
                  start_day TEXT NOT NULL,
                  end_day TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS key_results (
                  id TEXT PRIMARY KEY,
                  goal_id TEXT NOT NULL,
                  title TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('numeric','status')),
                  unit TEXT,
                  start_value TEXT,
                  target_value TEXT,
                  position INTEGER NOT NULL,
                  created_at TEXT NOT NULL,
                  archived_at TEXT
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS key_result_progress (
                  id TEXT PRIMARY KEY,
                  key_result_id TEXT NOT NULL,
                  observed_day TEXT NOT NULL,
                  numeric_value TEXT,
                  status_value TEXT CHECK(status_value IN ('open','done')),
                  recorded_at TEXT NOT NULL,
                  supersedes_id TEXT,
                  origin TEXT NOT NULL CHECK(origin IN ('manual','note_suggestion','finance_review')),
                  evidence_key TEXT UNIQUE,
                  source_id TEXT,
                  transcript_version_id TEXT,
                  span_id TEXT,
                  quote TEXT
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS key_results_goal_position ON key_results(goal_id, position)")
                try execute("CREATE INDEX IF NOT EXISTS key_result_progress_key_result_day ON key_result_progress(key_result_id, observed_day)")
                try execute("PRAGMA user_version=79")
            }

        case 79:
            try transaction {
                // 分析运行是排队记录：同一来源、校正稿版本与笔记版本只分析一次。
                try execute("""
                CREATE TABLE IF NOT EXISTS key_result_suggestion_runs (
                  id TEXT PRIMARY KEY,
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  transcript_version_id TEXT NOT NULL,
                  note_id TEXT NOT NULL REFERENCES material_notes(id),
                  observed_day TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('queued','running','failed','completed')),
                  error TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  UNIQUE(source_id, transcript_version_id, note_id)
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS key_result_suggestion_runs_state ON key_result_suggestion_runs(state)")
                try execute("""
                CREATE TABLE IF NOT EXISTS key_result_suggestions (
                  id TEXT PRIMARY KEY,
                  key_result_id TEXT NOT NULL REFERENCES key_results(id),
                  source_id TEXT NOT NULL REFERENCES sources(id),
                  transcript_version_id TEXT NOT NULL,
                  span_id TEXT,
                  quote TEXT NOT NULL,
                  observed_day TEXT NOT NULL,
                  suggested_numeric_value TEXT,
                  suggested_status_value TEXT CHECK(suggested_status_value IN ('open','done')),
                  reason TEXT NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('pending','adopted','dismissed','expired')),
                  evidence_key TEXT NOT NULL UNIQUE,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS key_result_suggestions_source ON key_result_suggestions(source_id)")
                try execute("CREATE INDEX IF NOT EXISTS key_result_suggestions_key_result ON key_result_suggestions(key_result_id)")
                try execute("PRAGMA user_version=80")
            }
        case 80:
            try transaction {
                try ensureKeyResultProgressBaseline()
                try execute("PRAGMA user_version=81")
            }
        case 81:
            try transaction {
                // 财务回顾：账单只保存解析后的交易，原始 CSV 不入库；转账保留记录但不进收支口径。
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_transactions (
                  id INTEGER PRIMARY KEY,
                  transaction_id TEXT NOT NULL,
                  day TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('income','expense','transfer')),
                  amount_cents INTEGER NOT NULL CHECK(amount_cents <> 0),
                  category TEXT NOT NULL,
                  imported_at TEXT NOT NULL,
                  CHECK((kind='income' AND amount_cents>0) OR (kind='expense' AND amount_cents<0) OR (kind='transfer' AND amount_cents<>0))
                )
                """)
                try execute("CREATE UNIQUE INDEX IF NOT EXISTS finance_transactions_transaction_id ON finance_transactions(transaction_id)")
                try execute("CREATE INDEX IF NOT EXISTS finance_transactions_day ON finance_transactions(day)")
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_month_settings (
                  month TEXT PRIMARY KEY,
                  budget_cents INTEGER CHECK(budget_cents IS NULL OR budget_cents>=0),
                  savings_goal_cents INTEGER CHECK(savings_goal_cents IS NULL OR savings_goal_cents>=0),
                  updated_at TEXT NOT NULL
                )
                """)
                // 当月净结余作为储蓄关键结果的进展出处；同一月份与关键结果只保留一行建议。
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_savings_suggestions (
                  id TEXT PRIMARY KEY,
                  month TEXT NOT NULL,
                  key_result_id TEXT NOT NULL REFERENCES key_results(id),
                  amount_cents INTEGER NOT NULL,
                  state TEXT NOT NULL CHECK(state IN ('pending','adopted','dismissed')),
                  corrects_progress_id TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  UNIQUE(month, key_result_id)
                )
                """)
                try execute("PRAGMA user_version=82")
            }
        case 82:
            try transaction {
                // 已创建财务表的候选库可能仍缺少 OKR 建议基线。
                try ensureKeyResultProgressBaseline()
                try execute("PRAGMA user_version=83")
            }
        case 83:
            try transaction {
                let columns = try query("PRAGMA table_info(finance_transactions)")
                if !columns.contains(where: { $0["name"] == "original_transaction_id" }) {
                    try execute("ALTER TABLE finance_transactions RENAME TO finance_transactions_v83")
                    try execute("""
                    CREATE TABLE finance_transactions (
                      id INTEGER PRIMARY KEY,
                      transaction_id TEXT NOT NULL UNIQUE,
                      day TEXT NOT NULL,
                      kind TEXT NOT NULL,
                      amount_cents INTEGER NOT NULL,
                      category TEXT NOT NULL,
                      imported_at TEXT NOT NULL,
                      detail TEXT,
                      original_transaction_id TEXT,
                      CHECK((kind IN ('income','refund') AND amount_cents>0)
                         OR (kind='expense' AND amount_cents<0)
                         OR (kind='transfer' AND amount_cents<>0))
                    )
                    """)
                    try execute("""
                    INSERT INTO finance_transactions(id,transaction_id,day,kind,amount_cents,category,imported_at)
                    SELECT id,transaction_id,day,kind,amount_cents,category,imported_at FROM finance_transactions_v83
                    """)
                    try execute("DROP TABLE finance_transactions_v83")
                    try execute("CREATE INDEX finance_transactions_day ON finance_transactions(day)")
                }
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_positions (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('cash','asset','debt')),
                  amount_cents INTEGER NOT NULL CHECK(amount_cents>=0),
                  day TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=84")
            }
        case 84:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS note_reading_states (
                  expression_key TEXT PRIMARY KEY,
                  state TEXT NOT NULL CHECK(state IN ('unread','reading','read'))
                )
                """)
                try execute("PRAGMA user_version=85")
            }
        case 85:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_accounts (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('cash','investment','otherAsset','liability')),
                  status TEXT NOT NULL CHECK(status IN ('active','archived')),
                  currency TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_balance_observations (
                  id TEXT PRIMARY KEY,
                  account_id TEXT NOT NULL REFERENCES finance_accounts(id),
                  day TEXT NOT NULL,
                  amount_cents INTEGER NOT NULL,
                  source TEXT NOT NULL CHECK(source IN ('manual','imported','migrated')),
                  recorded_at TEXT NOT NULL,
                  UNIQUE(account_id,day)
                )
                """)
                // 旧资产登记一次变为账户与首条观测；账户 ID 由 position ID 派生，重启不重新生成。
                // 旧版本库重放迁移时新表可能已存在，只补缺失的账户与观测。
                try execute("""
                INSERT INTO finance_accounts(id,name,kind,status,currency,created_at,updated_at)
                SELECT 'acct-'||p.id,p.name,
                       CASE p.kind WHEN 'cash' THEN 'cash' WHEN 'asset' THEN 'otherAsset' ELSE 'liability' END,
                       'active','CNY',
                       strftime('%Y-%m-%dT%H:%M:%SZ','now'),strftime('%Y-%m-%dT%H:%M:%SZ','now')
                FROM finance_positions p
                WHERE NOT EXISTS (SELECT 1 FROM finance_accounts a WHERE a.id='acct-'||p.id)
                """)
                try execute("""
                INSERT INTO finance_balance_observations(id,account_id,day,amount_cents,source,recorded_at)
                SELECT 'obs-'||p.id,'acct-'||p.id,p.day,p.amount_cents,'migrated',strftime('%Y-%m-%dT%H:%M:%SZ','now')
                FROM finance_positions p
                WHERE NOT EXISTS (SELECT 1 FROM finance_balance_observations o WHERE o.id='obs-'||p.id)
                """)
                try execute("PRAGMA user_version=86")
            }
        case 86:
            try transaction {
                // 分类与备注修改逐条留档；配对只保存建议，确认前不改变统计口径。
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_transaction_edits (
                  id TEXT PRIMARY KEY,
                  transaction_id TEXT NOT NULL REFERENCES finance_transactions(transaction_id),
                  field TEXT NOT NULL CHECK(field IN ('category','note')),
                  old_value TEXT,
                  new_value TEXT,
                  edited_at TEXT NOT NULL
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS finance_transaction_edits_transaction ON finance_transaction_edits(transaction_id)")
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_transaction_pairs (
                  id TEXT PRIMARY KEY,
                  first_transaction_id TEXT NOT NULL REFERENCES finance_transactions(transaction_id),
                  second_transaction_id TEXT NOT NULL REFERENCES finance_transactions(transaction_id),
                  kind TEXT NOT NULL CHECK(kind IN ('samePurchase','ownTransfer')),
                  status TEXT NOT NULL CHECK(status IN ('suggested','confirmed','rejected')),
                  evidence TEXT NOT NULL,
                  created_at TEXT NOT NULL,
                  decided_at TEXT,
                  UNIQUE(first_transaction_id,second_transaction_id),
                  CHECK(first_transaction_id<>second_transaction_id)
                )
                """)
                try execute("CREATE INDEX IF NOT EXISTS finance_transaction_pairs_first ON finance_transaction_pairs(first_transaction_id)")
                try execute("CREATE INDEX IF NOT EXISTS finance_transaction_pairs_second ON finance_transaction_pairs(second_transaction_id)")
                let transactionColumns = try query("PRAGMA table_info(finance_transactions)")
                if !transactionColumns.contains(where: { $0["name"] == "channel" }) {
                    try execute("ALTER TABLE finance_transactions ADD COLUMN channel TEXT NOT NULL DEFAULT ''")
                }
                try execute("PRAGMA user_version=87")
            }
        case 87:
            try transaction {
                // 旧财务分支曾把本链用作 85–90 版 schema 且没有阅读状态表；重编号后
                // 停在 85–90 的旧库会跳过 case 84，这里在阶段一最后一例兜底补建。
                try execute("""
                CREATE TABLE IF NOT EXISTS note_reading_states (
                  expression_key TEXT PRIMARY KEY,
                  state TEXT NOT NULL CHECK(state IN ('unread','reading','read'))
                )
                """)
                // 旧版本库会回拨 user_version 重放迁移：列已存在时只补缺失部分。
                let columns = try query("PRAGMA table_info(finance_transactions)")
                if !columns.contains(where: { $0["name"] == "necessity" }) {
                    try execute("""
                    ALTER TABLE finance_transactions ADD COLUMN necessity TEXT NOT NULL DEFAULT 'unclassified'
                      CHECK(necessity IN ('necessary','optional','unclassified'))
                    """)
                }
                if !columns.contains(where: { $0["name"] == "marks" }) {
                    try execute("ALTER TABLE finance_transactions ADD COLUMN marks TEXT NOT NULL DEFAULT ''")
                }
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_reservations (
                  id TEXT PRIMARY KEY,
                  kind TEXT NOT NULL CHECK(kind IN ('bill','livingCost','emergencyFund')),
                  amount_cents INTEGER NOT NULL CHECK(amount_cents>=0),
                  coverage_start_day TEXT NOT NULL,
                  coverage_end_day TEXT,
                  source TEXT NOT NULL CHECK(source IN ('manual','bill','plan')),
                  bound_bill_id TEXT UNIQUE
                )
                """)
                try execute("PRAGMA user_version=88")
            }
        case 88:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_recurring_events (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('salary','rent','subscription','repayment','other')),
                  direction TEXT NOT NULL CHECK(direction IN ('income','expense')),
                  amount_cents INTEGER NOT NULL CHECK(amount_cents>0),
                  currency TEXT NOT NULL,
                  day_of_month INTEGER NOT NULL CHECK(day_of_month BETWEEN 1 AND 31),
                  start_day TEXT NOT NULL,
                  end_day TEXT,
                  status TEXT NOT NULL CHECK(status IN ('active','paused')),
                  account_id TEXT REFERENCES finance_accounts(id),
                  bound_bill_id TEXT,
                  source TEXT NOT NULL DEFAULT 'manual' CHECK(source IN ('manual','plan'))
                )
                """)
                try execute("PRAGMA user_version=89")
            }
        case 89:
            try transaction {
                // 投资活动与外部现金流分开记账；历史成本待补时留空，不以零顶替。
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_investment_activities (
                  id TEXT PRIMARY KEY,
                  account_id TEXT NOT NULL REFERENCES finance_accounts(id),
                  kind TEXT NOT NULL CHECK(kind IN ('externalIn','externalOut','buy','sell','dividend','fee')),
                  amount_cents INTEGER NOT NULL CHECK(amount_cents>0),
                  currency TEXT NOT NULL,
                  day TEXT NOT NULL,
                  cost_basis_cents INTEGER,
                  note TEXT NOT NULL DEFAULT '',
                  source TEXT NOT NULL DEFAULT 'manual' CHECK(source IN ('manual','import'))
                )
                """)
                try execute("PRAGMA user_version=90")
            }
        case 90:
            try transaction {
                // 旧财务分支的 88–90 库没有阅读状态表；重编号后它们会跳过 case 84，
                // 这里在末例兜底补建（阶段一末例已覆盖 85–87）。
                try execute("""
                CREATE TABLE IF NOT EXISTS note_reading_states (
                  expression_key TEXT PRIMARY KEY,
                  state TEXT NOT NULL CHECK(state IN ('unread','reading','read'))
                )
                """)
                // 目标资产由月支出与提取率计算；计入账户用关联行保存，回读不依赖数组顺序。
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_goals (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL,
                  target_year INTEGER NOT NULL CHECK(target_year BETWEEN 2000 AND 2200),
                  monthly_spend_cents INTEGER NOT NULL CHECK(monthly_spend_cents>0),
                  withdrawal_rate_bps INTEGER NOT NULL CHECK(withdrawal_rate_bps BETWEEN 1 AND 10000),
                  status TEXT NOT NULL CHECK(status IN ('active','archived'))
                )
                """)
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_goal_accounts (
                  id TEXT PRIMARY KEY,
                  goal_id TEXT NOT NULL REFERENCES finance_goals(id),
                  account_id TEXT NOT NULL REFERENCES finance_accounts(id),
                  UNIQUE(goal_id,account_id)
                )
                """)
                try execute("PRAGMA user_version=91")
            }
        case 91:
            try transaction {
                try execute("UPDATE assistant_executions SET question_id=NULL WHERE question_id IS NOT NULL")
                try execute("DELETE FROM reflection_question_entries")
                try execute("DELETE FROM reflection_question_sources")
                try execute("DELETE FROM reflection_topic_feedback")
                try execute("DELETE FROM topic_claim_confirmations")
                try execute("DELETE FROM reflection_questions")
                try execute("DELETE FROM topic_organization_stages")
                try execute("DELETE FROM workspace_briefing")
                try execute("DELETE FROM search_index WHERE kind='topic'")
                try execute("PRAGMA user_version=92")
            }
        case 92:
            try transaction {
                let columns = try query("PRAGMA table_info(finance_transactions)")
                for name in ["payment_account", "occurred_at"] where !columns.contains(where: { $0["name"] == name }) {
                    try execute("ALTER TABLE finance_transactions ADD COLUMN \(name) TEXT")
                }
                try execute("CREATE INDEX IF NOT EXISTS finance_payment_account ON finance_transactions(payment_account,day)")
                try execute("PRAGMA user_version=93")
            }
        case 93:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS finance_channel_statements (
                  month TEXT NOT NULL CHECK(month GLOB '[0-9][0-9][0-9][0-9]-[01][0-9]' AND substr(month,6,2) BETWEEN '01' AND '12'),
                  channel TEXT NOT NULL CHECK(length(trim(channel)) > 0),
                  income_cents INTEGER CHECK(income_cents >= 0),
                  expense_cents INTEGER CHECK(expense_cents >= 0),
                  transfer_out_cents INTEGER CHECK(transfer_out_cents >= 0 AND expense_cents IS NOT NULL AND transfer_out_cents <= expense_cents),
                  source TEXT NOT NULL CHECK(length(trim(source)) > 0),
                  note TEXT,
                  CHECK(income_cents IS NOT NULL OR expense_cents IS NOT NULL),
                  PRIMARY KEY(month,channel)
                )
                """)
                try execute("PRAGMA user_version=94")
            }
        case 94:
            try transaction {
                try execute("""
                CREATE TABLE IF NOT EXISTS note_reading_guides (
                  note_id TEXT PRIMARY KEY REFERENCES material_notes(id) ON DELETE CASCADE,
                  guide_json TEXT NOT NULL
                )
                """)
                try execute("PRAGMA user_version=95")
            }
        default:
            throw VoiceOSError("资料库缺少版本 \(version) 的迁移步骤")
        }
    }

    private func ensureKeyResultProgressBaseline() throws {
        if try !query("PRAGMA table_info(key_result_suggestions)").contains(where: { $0["name"] == "progress_baseline" }) {
            try execute("ALTER TABLE key_result_suggestions ADD COLUMN progress_baseline TEXT")
        }
    }

    // Writes that leave searchable text alone (follow-up receipts, policy
    // switches, action state and nature) must not dirty the index. Presentation
    // JSON stays searchable because index titles are display titles.
    // Recreated on every open so existing libraries pick up the narrower
    // triggers without a schema version bump.
    func ensureSearchTriggers() throws {
        let tables = try query("SELECT name FROM sqlite_master WHERE type='table' AND name='search_index_meta'")
        guard !tables.isEmpty else { return }
        try transaction {
            for (table, columns) in [("sources", "name, state, presentation_json"), ("claims", "statement"), ("actions", "title, note, edited_title, edited_note, removed"), ("transcripts", "current_version_id, text")] {
                try execute("DROP TRIGGER IF EXISTS search_dirty_\(table)")
                try execute("""
                CREATE TRIGGER search_dirty_\(table) AFTER UPDATE OF \(columns) ON \(table) BEGIN
                  INSERT INTO search_index_meta(key, value) VALUES('dirty', '1') ON CONFLICT(key) DO UPDATE SET value=excluded.value;
                END
                """)
            }
            // The rebuild flight lock is per process; a crash may leave it set.
            try execute("DELETE FROM search_index_meta WHERE key='rebuild_pending'")
        }
    }

    /// Only called for pre-sequence schemas/packages. Retrospective order is a baseline,
    /// not evidence of the original wall-clock order; all new producers follow it.
    func backfillModelProducerSequence() throws {
        try execute("UPDATE model_attempts SET producer_sequence=NULL")
        for (index,row) in try query("SELECT id FROM model_attempts ORDER BY created_at,id").enumerated() {
            try execute("UPDATE model_attempts SET producer_sequence=? WHERE id=?",[String(index+1),row["id"]])
        }
    }
    func nextModelProducerSequence() throws -> String {
        guard let value=try query("SELECT COALESCE(MAX(producer_sequence),0) AS value FROM (SELECT producer_sequence FROM model_attempts UNION ALL SELECT producer_sequence FROM segmented_extraction_attempts UNION ALL SELECT producer_sequence FROM segmented_aggregation_attempts)").first?["value"].flatMap(Int64.init),value < Int64.max else { throw VoiceOSError("成果生产者顺序已超出范围") }
        return String(value+1)
    }
    func execute(_ sql: String, _ arguments: [String?] = []) throws {
        try connection.query(sql, arguments)
        writeGeneration = connection.totalChanges
    }
    /// Rows touched by the last statement; distinguishes an ignored duplicate insert.
    func lastChangeCount() -> Int { connection.lastChangeCount }
    func query(_ sql: String, _ arguments: [String?] = []) throws -> [[String: String]] {
        try connection.query(sql, arguments)
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do { let result = try body(); try execute("COMMIT"); return result }
        catch { try? execute("ROLLBACK"); throw error }
    }
    func backfillTranscriptVersions() throws {
        for row in try query("SELECT * FROM transcripts WHERE current_version_id IS NULL") {
            _ = try appendTranscriptVersion(transcriptID: row["id"]!, speech: SpeechText(text: row["text"]!),
                                            reason: .original, createdAt: row["created_at"]!)
        }
    }
}
