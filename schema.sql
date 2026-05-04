CREATE TABLE projects (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    path       TEXT NOT NULL UNIQUE,
    session_id TEXT
);
CREATE TABLE sqlite_sequence(name,seq);
CREATE TABLE files (
    key        TEXT NOT NULL,
    project_id INTEGER NOT NULL,
    path       TEXT NOT NULL,
    description TEXT NOT NULL,
    exports    TEXT DEFAULT '',
    PRIMARY KEY (key, project_id),
    FOREIGN KEY (project_id) REFERENCES projects(id)
);
CREATE TABLE updates (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL,
    file_key   TEXT NOT NULL,
    datetime   TEXT NOT NULL,
    changes    TEXT NOT NULL,
    FOREIGN KEY (project_id) REFERENCES projects(id),
    FOREIGN KEY (file_key, project_id) REFERENCES files(key, project_id)
);
CREATE INDEX idx_files_project   ON files(project_id);
CREATE INDEX idx_updates_project ON updates(project_id);
CREATE INDEX idx_updates_file    ON updates(file_key, project_id);
