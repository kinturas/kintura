-- Bilder in Chats bekommen wie Fotos ein Vorschaubild und ein Anzeigebild, die neben
-- der Datei liegen. view_ready wie bei photos: 0 noch nicht, 1 da, 2 ließ sich nicht
-- machen. Nur für Bilder in Chats von Bedeutung.

-- +goose Up
ALTER TABLE files ADD COLUMN view_ready INTEGER NOT NULL DEFAULT 0;
CREATE INDEX files_view_ready ON files(view_ready, created_at);

-- +goose Down
DROP INDEX files_view_ready;
ALTER TABLE files DROP COLUMN view_ready;
