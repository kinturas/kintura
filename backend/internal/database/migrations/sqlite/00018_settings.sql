-- Einstellungen des Backends, die der Sysadmin im Dashboard ändert. Eine fehlende
-- Einstellung hat ihren Standard (siehe settings.go).

-- +goose Up
CREATE TABLE settings (
	key TEXT PRIMARY KEY,
	value TEXT NOT NULL,
	updated_at TEXT NOT NULL
);

-- +goose Down
DROP TABLE settings;
