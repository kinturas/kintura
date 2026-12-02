-- Fotos: Meine Fotos sind die Fotos, die jemand in einem Kreis hochgeladen hat. Sie liegen
-- wie andere Dateien in files; photos hält dazu das Aufnahmedatum (aus EXIF, sonst der
-- Zeitpunkt des Hochladens), die Größe und ein kleines Vorschaubild. Nur der Besitzer
-- sieht sie, außer in einem Album, das man sehen darf.
-- Alben haben wie Einkaufslisten Betroffene, eine Kategorie und eine Sichtbarkeit, dazu
-- wer Fotos hinzufügen darf (alle Betroffenen oder einzelne davon; der Ersteller immer),
-- die Sortierung nach Aufnahmedatum und ein Titelbild (ohne Wahl das zuerst hinzugefügte).
-- Ein Album verweist auf Fotos; wird ein Foto gelöscht, verschwindet es aus allen Alben.

-- +goose Up
CREATE TABLE photos (
	file_id TEXT PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
	family_id TEXT NOT NULL REFERENCES families(id) ON DELETE CASCADE,
	user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
	taken_at TEXT NOT NULL,
	width INTEGER NOT NULL DEFAULT 0,
	height INTEGER NOT NULL DEFAULT 0,
	thumb BYTEA NOT NULL,
	created_at TEXT NOT NULL
);
CREATE INDEX photos_owner ON photos(family_id, user_id, taken_at);
CREATE TABLE photo_albums (
	id TEXT PRIMARY KEY,
	family_id TEXT NOT NULL REFERENCES families(id) ON DELETE CASCADE,
	name TEXT NOT NULL,
	category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
	created_by TEXT REFERENCES users(id) ON DELETE SET NULL,
	assignees_all INTEGER NOT NULL DEFAULT 1,
	writers_all INTEGER NOT NULL DEFAULT 1,
	visibility TEXT NOT NULL DEFAULT 'participants',
	sort_order TEXT NOT NULL DEFAULT 'asc',
	cover_id TEXT REFERENCES files(id) ON DELETE SET NULL,
	created_at TEXT NOT NULL
);
CREATE INDEX photo_albums_family ON photo_albums(family_id);
CREATE TABLE photo_album_assignees (
	album_id TEXT NOT NULL REFERENCES photo_albums(id) ON DELETE CASCADE,
	user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
	PRIMARY KEY (album_id, user_id)
);
CREATE TABLE photo_album_writers (
	album_id TEXT NOT NULL REFERENCES photo_albums(id) ON DELETE CASCADE,
	user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
	PRIMARY KEY (album_id, user_id)
);
CREATE TABLE photo_album_photos (
	album_id TEXT NOT NULL REFERENCES photo_albums(id) ON DELETE CASCADE,
	file_id TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
	added_at TEXT NOT NULL,
	PRIMARY KEY (album_id, file_id)
);
CREATE INDEX photo_album_photos_file ON photo_album_photos(file_id);

-- +goose Down
DROP TABLE photo_album_photos;
DROP TABLE photo_album_writers;
DROP TABLE photo_album_assignees;
DROP TABLE photo_albums;
DROP TABLE photos;
