-- file-map.db — schema
--
-- Two kinds of data, maintained in opposite ways:
--   DERIVED  (files, imports)    computed from code; safe to delete and rescan
--   AUTHORED (decisions, notes)  written deliberately; never touched by a rescan

CREATE TABLE projects (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    path          TEXT NOT NULL UNIQUE,
    session_id    TEXT,
    last_sync_sha TEXT              -- git SHA the map was last reconciled against
);

-- DERIVED -------------------------------------------------------------------

CREATE TABLE files (
    key          TEXT NOT NULL,
    project_id   INTEGER NOT NULL,
    path         TEXT NOT NULL,
    description  TEXT NOT NULL,
    exports      TEXT DEFAULT '',
    content_hash TEXT,              -- git hash-object; written by sync
    desc_hash    TEXT,              -- content_hash when description was written
    PRIMARY KEY (key, project_id),
    FOREIGN KEY (project_id) REFERENCES projects(id)
);
-- A row is stale when content_hash IS NOT desc_hash.
-- Path is the real identity: without this, a rescan using a different key
-- convention inserts a duplicate row instead of updating the existing one.
CREATE UNIQUE INDEX idx_files_path_unique ON files(project_id, path);
CREATE INDEX        idx_files_project     ON files(project_id);

CREATE TABLE imports (
    project_id INTEGER NOT NULL,
    from_key   TEXT NOT NULL,
    to_key     TEXT NOT NULL,
    PRIMARY KEY (project_id, from_key, to_key)
);
-- Reverse lookup ("who imports this file") is the point of the table.
CREATE INDEX idx_imports_to ON imports(project_id, to_key);

-- AUTHORED ------------------------------------------------------------------

CREATE TABLE decisions (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id   INTEGER NOT NULL,
    scope_key    TEXT,              -- file key, directory, or NULL = project-wide
    date         TEXT NOT NULL,     -- UTC+0 'YYYY/MM/DD HH:mm'
    what         TEXT NOT NULL,
    why          TEXT NOT NULL,
    alternatives TEXT,
    FOREIGN KEY (project_id) REFERENCES projects(id)
);
CREATE INDEX idx_decisions_project ON decisions(project_id);
CREATE INDEX idx_decisions_scope   ON decisions(project_id, scope_key);

CREATE TABLE notes (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL,
    file_key   TEXT,
    note       TEXT NOT NULL,
    FOREIGN KEY (project_id) REFERENCES projects(id)
);
CREATE INDEX idx_notes_project ON notes(project_id);
