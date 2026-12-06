-- Fotos bekommen beim Hochladen ein Anzeigebild fester Größe, das nur einmal gemacht
-- wird. view_ready sagt, ob es da ist: 0 noch nicht, 1 da, 2 ließ sich nicht machen.
-- Fotos von vorher macht der Job "photo-views" nach und nach.
-- jobs hält, welche Hintergrund-Jobs der Sysadmin eingeschaltet hat.

-- +goose Up
ALTER TABLE photos ADD COLUMN view_ready INTEGER NOT NULL DEFAULT 0;
CREATE INDEX photos_view_ready ON photos(view_ready, created_at);
CREATE TABLE jobs (
	name TEXT PRIMARY KEY,
	enabled INTEGER NOT NULL,
	updated_at TEXT NOT NULL
);

-- +goose Down
DROP TABLE jobs;
DROP INDEX photos_view_ready;
ALTER TABLE photos DROP COLUMN view_ready;
