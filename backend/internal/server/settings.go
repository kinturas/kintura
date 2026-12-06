package server

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
)

// Einstellungen: switches of the backend the sysadmin sets in the dashboard, grouped
// in sections. A setting never set has its default.

type setting struct {
	key         string
	section     string
	title       string
	description string
	def         bool
}

const settingKeepOriginal = "photos.keep_original"

var settingList = []setting{{
	key:     settingKeepOriginal,
	section: "Fotos",
	title:   "Original behalten",
	description: "Hochgeladene Fotos werden so gespeichert, wie sie kommen. Ausgeschaltet wird ein Foto, " +
		"das an der langen Seite größer als 3840 Pixel ist, auf 3840 Pixel verkleinert gespeichert " +
		"(Aufnahmedaten bleiben erhalten); diese Fassung bekommt man beim Herunterladen und Teilen. " +
		"Gilt für Fotos, die ab jetzt hochgeladen werden.",
	def: true,
}}

func settingOf(key string) *setting {
	for i := range settingList {
		if settingList[i].key == key {
			return &settingList[i]
		}
	}
	return nil
}

// boolSetting is the value of a setting, its default if never set.
func (s *Server) boolSetting(ctx context.Context, key string) (bool, error) {
	var value string
	err := s.db.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = ?`, key).Scan(&value)
	if errors.Is(err, sql.ErrNoRows) {
		return settingOf(key).def, nil
	}
	if err != nil {
		return false, err
	}
	return value == "1", nil
}

func (s *Server) adminSettings(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	out := make([]map[string]any, 0, len(settingList))
	for _, set := range settingList {
		value, err := s.boolSetting(r.Context(), set.key)
		if err != nil {
			return err
		}
		out = append(out, map[string]any{
			"key": set.key, "section": set.section, "title": set.title, "description": set.description,
			"value": value, "default": set.def,
		})
	}
	writeJSON(w, http.StatusOK, out)
	return nil
}

func (s *Server) adminSetSetting(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	key := r.PathValue("key")
	if settingOf(key) == nil {
		return errNotFound
	}
	var in struct {
		Value *bool `json:"value"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if in.Value == nil {
		return fail(http.StatusBadRequest, "value fehlt")
	}
	value := "0"
	if *in.Value {
		value = "1"
	}
	if _, err := s.db.ExecContext(r.Context(),
		`INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
		 ON CONFLICT (key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
		key, value, now()); err != nil {
		return err
	}
	return noContent(w)
}
