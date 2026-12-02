-- Fotos: eine Beschreibung, die der Besitzer zu einem Foto schreibt.

-- +goose Up
ALTER TABLE photos ADD COLUMN description TEXT NOT NULL DEFAULT '';

-- +goose Down
ALTER TABLE photos DROP COLUMN description;
