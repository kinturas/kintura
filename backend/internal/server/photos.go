package server

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/kinturas/kintura/backend/internal/database"
	"github.com/kinturas/kintura/backend/internal/storage"
)

// Fotos: everyone's own photos in a circle (Meine Fotos), which only they see, and
// albums that point to photos of their members. An album concerns everyone or some
// people and is seen by them or by everyone, as shopping lists are; who may add photos
// are all it concerns or some of them, its creator always.

var errPhotoTooLarge = fail(http.StatusBadRequest, "Das Foto ist zu groß. Höchstens 64 Megapixel.")

// albumVisible limits a query on albums a to what a user may see. It takes the user id twice.
const albumVisible = ` AND (a.visibility = 'all' OR a.assignees_all = 1 OR a.created_by = ?
	OR EXISTS (SELECT 1 FROM photo_album_assignees x WHERE x.album_id = a.id AND x.user_id = ?)) `

// albumWriter limits a query on albums a to those a user may add photos to: its creator,
// and of the people it concerns all or the ones chosen. It takes the user id three times.
const albumWriter = ` AND (a.created_by = ?
	OR ((a.assignees_all = 1 OR EXISTS (SELECT 1 FROM photo_album_assignees x WHERE x.album_id = a.id AND x.user_id = ?))
		AND (a.writers_all = 1 OR EXISTS (SELECT 1 FROM photo_album_writers y WHERE y.album_id = a.id AND y.user_id = ?)))) `

const albumReadOnly = "In dieses Album kannst du keine Fotos hinzufügen."

func (s *Server) albumAccess(ctx context.Context, c reqCtx, id string) error {
	var found int
	err := s.db.QueryRowContext(ctx, `SELECT 1 FROM photo_albums a WHERE a.id = ? AND a.family_id = ?`+albumVisible,
		id, c.familyID, c.userID, c.userID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return errNotFound
	}
	return err
}

// albumChangeAccess is for the settings of an album, its cover and deleting it: up to
// its creator and the managers.
func (s *Server) albumChangeAccess(ctx context.Context, c reqCtx, id string) error {
	if err := s.albumAccess(ctx, c, id); err != nil {
		return err
	}
	if c.isManager() || c.isAdmin {
		return nil
	}
	var creator sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT created_by FROM photo_albums WHERE id = ?`, id).Scan(&creator); err != nil {
		return err
	}
	if creator.String != c.userID {
		return fail(http.StatusForbidden, "Alben anderer Mitglieder können nur Manager ändern.")
	}
	return nil
}

func (s *Server) albumWriteAccess(ctx context.Context, c reqCtx, id string) error {
	if err := s.albumAccess(ctx, c, id); err != nil {
		return err
	}
	var found int
	err := s.db.QueryRowContext(ctx, `SELECT 1 FROM photo_albums a WHERE a.id = ?`+albumWriter,
		id, c.userID, c.userID, c.userID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return fail(http.StatusForbidden, albumReadOnly)
	}
	return err
}

// photoAccess is for looking at a photo: one's own, or one in an album one sees.
func (s *Server) photoAccess(ctx context.Context, c reqCtx, id string) error {
	var found int
	err := s.db.QueryRowContext(ctx,
		`SELECT 1 FROM photos p WHERE p.file_id = ? AND p.family_id = ? AND (p.user_id = ?
			OR EXISTS (SELECT 1 FROM photo_album_photos ap JOIN photo_albums a ON a.id = ap.album_id
				WHERE ap.file_id = p.file_id`+albumVisible+`))`,
		id, c.familyID, c.userID, c.userID, c.userID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return errNotFound
	}
	return err
}

// --- Meine Fotos ---

// listMyPhotos returns the user's own photos, the latest taken first, with how many
// albums each is in.
func (s *Server) listMyPhotos(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	rows, err := queryRows(r.Context(), s.db,
		`SELECT p.file_id AS id, f.name, p.taken_at, p.width, p.height, p.description, p.created_at,
			(SELECT COUNT(*) FROM photo_album_photos ap WHERE ap.file_id = p.file_id) AS album_count
		 FROM photos p JOIN files f ON f.id = p.file_id
		 WHERE p.family_id = ? AND p.user_id = ? ORDER BY p.taken_at DESC, p.created_at DESC, p.file_id`,
		c.familyID, c.userID)
	if err != nil {
		return err
	}
	writeJSON(w, http.StatusOK, rows)
	return nil
}

// uploadPhoto takes one photo into Meine Fotos, and with ?album= also into that album.
func (s *Server) uploadPhoto(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx := r.Context()
	album := r.URL.Query().Get("album")
	if album != "" {
		if err := s.albumWriteAccess(ctx, c, album); err != nil {
			return err
		}
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadSize+64<<10)
	mr, err := r.MultipartReader()
	if err != nil {
		return fail(http.StatusBadRequest, "Ungültiger Upload")
	}
	part, err := mr.NextPart()
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return fail(http.StatusRequestEntityTooLarge, "Das Foto ist größer als 25 MB.")
		}
		return fail(http.StatusBadRequest, "Ungültiger Upload")
	}
	defer part.Close()
	name, err := required(filepath.Base(part.FileName()), "Dateiname", 255)
	if err != nil {
		return err
	}
	data, err := io.ReadAll(io.LimitReader(part, maxUploadSize+1))
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return fail(http.StatusRequestEntityTooLarge, "Das Foto ist größer als 25 MB.")
		}
		return err
	}
	if len(data) > maxUploadSize {
		return fail(http.StatusRequestEntityTooLarge, "Das Foto ist größer als 25 MB.")
	}
	if len(data) == 0 {
		return fail(http.StatusBadRequest, "Die Datei ist leer.")
	}
	contentType := http.DetectContentType(data)
	if !photoTypes[contentType] {
		return fail(http.StatusBadRequest, "Nur JPEG, PNG, GIF und WebP werden unterstützt.")
	}
	info := readExif(data)
	keepOriginal, err := s.boolSetting(ctx, settingKeepOriginal)
	if err != nil {
		return err
	}
	release, err := takeScaleSlot(ctx)
	if err != nil {
		return err
	}
	set, err := photoVersions(data, info.orientation, keepOriginal)
	release()
	if errors.Is(err, errPhotoTooLarge) {
		return err
	}
	if err != nil {
		return fail(http.StatusBadRequest, "Das Foto lässt sich nicht lesen.")
	}
	// Kept smaller: as a JPEG, also when it came in another format.
	if set.original != nil {
		data = set.original
		if contentType != "image/jpeg" {
			contentType = "image/jpeg"
			name = strings.TrimSuffix(name, filepath.Ext(name)) + ".jpg"
		}
	}
	width, height := set.width, set.height
	created := now()
	// The camera's clock has no zone; it stays as it showed, which is what one remembers.
	takenAt := created
	if !info.takenAt.IsZero() {
		takenAt = info.takenAt.Format("2006-01-02T15:04:05")
	}

	id := newID()
	key := fileKey(c.familyID, id)
	stored := false
	defer func() {
		if !stored {
			s.deleteStored(context.WithoutCancel(ctx), key)
		}
	}()
	if _, err := s.files.Put(ctx, key, bytes.NewReader(data), contentType); err != nil {
		return err
	}
	if _, err := s.files.Put(ctx, photoViewKey(key), bytes.NewReader(set.view), "image/jpeg"); err != nil {
		return err
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO files (id, family_id, kind, name, mime, size, uploaded_by, created_at) VALUES (?, ?, 'photo', ?, ?, ?, ?, ?)`,
		id, c.familyID, name, contentType, len(data), c.userID, created); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO photos (file_id, family_id, user_id, taken_at, width, height, thumb, view_ready, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		id, c.familyID, c.userID, takenAt, width, height, set.thumb, viewReady, created); err != nil {
		return err
	}
	if album != "" {
		if _, err := tx.ExecContext(ctx, `INSERT INTO photo_album_photos (album_id, file_id, added_at) VALUES (?, ?, ?)`,
			album, id, addedAt(0)); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	stored = true
	writeJSON(w, http.StatusCreated, map[string]any{"id": id, "taken_at": takenAt, "width": width, "height": height})
	return nil
}

// addedAt is when a photo came into an album, finer than seconds, so that of several
// added at once the first stays first, as for the cover.
func addedAt(i int) string {
	return time.Now().UTC().Add(time.Duration(i) * time.Microsecond).Format("2006-01-02T15:04:05.000000Z")
}

// deleteMyPhoto deletes one of one's own photos, which leaves every album with it.
func (s *Server) deleteMyPhoto(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	id := r.PathValue("id")
	var found int
	err := s.db.QueryRowContext(r.Context(), `SELECT 1 FROM photos WHERE file_id = ? AND family_id = ? AND user_id = ?`,
		id, c.familyID, c.userID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return errNotFound
	}
	if err != nil {
		return err
	}
	return s.removeFile(w, r, c.familyID, id)
}

func (s *Server) getPhotoThumb(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.photoAccess(ctx, c, id); err != nil {
		return err
	}
	var thumb []byte
	if err := s.db.QueryRowContext(ctx, `SELECT thumb FROM photos WHERE file_id = ?`, id).Scan(&thumb); err != nil {
		return err
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", photoCaching)
	_, err := w.Write(thumb)
	return err
}

// photoCaching lets the browser keep the versions of a photo made for showing, which
// never change: a photo is not edited, only deleted.
const photoCaching = "private, max-age=31536000, immutable"

// getPhotoDisplay is the photo as large as a screen, the version made once (see
// photo_views.go). Without it yet, the answer is 202 with nothing, and the photo goes to
// the front of the queue: the app shows the thumbnail and hears when it is there.
func (s *Server) getPhotoDisplay(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	return s.servePhotoView(w, r, c, func() error {
		w.Header().Set("Retry-After", "5")
		w.WriteHeader(http.StatusAccepted)
		return nil
	})
}

// getPhotoView is getPhotoDisplay for apps from before, which ask with ?size= for their
// screen and keep what comes: without the version yet they get an error, which they
// do not keep, and the photo once they ask again.
func (s *Server) getPhotoView(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	return s.servePhotoView(w, r, c, func() error {
		w.Header().Set("Retry-After", "5")
		// Written here, as it is no fault for the error log.
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Das Foto wird gerade vorbereitet. Bitte gleich noch einmal öffnen."})
		return nil
	})
}

func (s *Server) servePhotoView(w http.ResponseWriter, r *http.Request, c reqCtx, pending func() error) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.photoAccess(ctx, c, id); err != nil {
		return err
	}
	var state int
	var thumb []byte
	if err := s.db.QueryRowContext(ctx, `SELECT view_ready, thumb FROM photos WHERE file_id = ?`, id).Scan(&state, &thumb); err != nil {
		return err
	}
	w.Header().Set("X-Content-Type-Options", "nosniff")
	switch state {
	case viewReady:
		f, size, err := s.files.Get(ctx, photoViewKey(fileKey(c.familyID, id)))
		if err == nil {
			defer f.Close()
			w.Header().Set("Content-Type", "image/jpeg")
			w.Header().Set("Cache-Control", photoCaching)
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
			_, err = io.Copy(w, f)
			return err
		}
		if !errors.Is(err, storage.ErrNotFound) {
			return err
		}
		// Lost from the storage: made again.
		if _, err := s.db.ExecContext(ctx, `UPDATE photos SET view_ready = ? WHERE file_id = ?`, viewMissing, id); err != nil {
			return err
		}
	case viewFailed:
		w.Header().Set("Content-Type", "image/jpeg")
		w.Header().Set("Cache-Control", photoCaching)
		_, err := w.Write(thumb)
		return err
	}
	s.photoViews.request(photoRef{familyID: c.familyID, id: id})
	w.Header().Set("Cache-Control", "no-store")
	return pending()
}

func (s *Server) getPhoto(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.photoAccess(ctx, c, id); err != nil {
		return err
	}
	var name, contentType string
	if err := s.db.QueryRowContext(ctx, `SELECT name, mime FROM files WHERE id = ?`, id).Scan(&name, &contentType); err != nil {
		return err
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	return s.serveFile(w, r, fileKey(c.familyID, id), name, contentType, "inline")
}

// photoLink is a short-lived link to download a photo in the system browser.
func (s *Server) photoLink(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	id := r.PathValue("id")
	if err := s.photoAccess(r.Context(), c, id); err != nil {
		return err
	}
	return s.writeDownloadLink(w, r, id)
}

// --- Albums ---

// albumCover is the cover chosen if it is still in the album, else the photo added first.
const albumCover = `COALESCE(
	(SELECT ap.file_id FROM photo_album_photos ap WHERE ap.album_id = a.id AND ap.file_id = a.cover_id),
	(SELECT ap.file_id FROM photo_album_photos ap WHERE ap.album_id = a.id ORDER BY ap.added_at, ap.file_id LIMIT 1), '')`

func (s *Server) listAlbums(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx := r.Context()
	rows, err := queryRows(ctx, s.db,
		`SELECT a.id, a.name, a.created_by, a.assignees_all, a.writers_all, a.visibility, a.sort_order,
			COALESCE(a.category_id, '') AS category_id, COALESCE(k.name, '') AS category_name, COALESCE(k.color, '') AS category_color,
			(SELECT COUNT(*) FROM photo_album_photos ap WHERE ap.album_id = a.id) AS photo_count,
			`+albumCover+` AS cover_id,
			EXISTS (SELECT 1 FROM photo_albums b WHERE b.id = a.id`+strings.ReplaceAll(albumWriter, "a.", "b.")+`) AS may_add
		 FROM photo_albums a LEFT JOIN categories k ON k.id = a.category_id
		 WHERE a.family_id = ?`+albumVisible+`ORDER BY a.name, a.id`,
		c.userID, c.userID, c.userID, c.familyID, c.userID, c.userID)
	if err != nil {
		return err
	}
	people := func(table string) (map[string][]string, error) {
		rows, err := queryRows(ctx, s.db,
			`SELECT x.album_id, x.user_id FROM `+table+` x JOIN photo_albums a ON a.id = x.album_id
			 WHERE a.family_id = ? ORDER BY x.user_id`, c.familyID)
		if err != nil {
			return nil, err
		}
		by := map[string][]string{}
		for _, row := range rows {
			by[row["album_id"].(string)] = append(by[row["album_id"].(string)], row["user_id"].(string))
		}
		return by, nil
	}
	assignees, err := people("photo_album_assignees")
	if err != nil {
		return err
	}
	writers, err := people("photo_album_writers")
	if err != nil {
		return err
	}
	for _, row := range rows {
		id := row["id"].(string)
		row["assignee_ids"] = orEmpty(assignees[id])
		row["writer_ids"] = orEmpty(writers[id])
		creator, _ := row["created_by"].(string)
		row["can_edit"] = c.isManager() || c.isAdmin || creator == c.userID
		// EXISTS comes as a number from SQLite and as a bool from Postgres.
		row["can_write"] = row["may_add"] == true || row["may_add"] == int64(1)
		delete(row, "may_add")
	}
	writeJSON(w, http.StatusOK, rows)
	return nil
}

func orEmpty(ids []string) []string {
	if ids == nil {
		return []string{}
	}
	return ids
}

type albumInput struct {
	Name         string   `json:"name"`
	SortOrder    string   `json:"sort_order"`
	AssigneesAll *bool    `json:"assignees_all"`
	AssigneeIDs  []string `json:"assignee_ids"`
	WritersAll   *bool    `json:"writers_all"`
	WriterIDs    []string `json:"writer_ids"`
	Visibility   string   `json:"visibility"`
	CategoryID   string   `json:"category_id"`
	everyone     bool
	allWrite     bool
}

func (s *Server) readAlbum(w http.ResponseWriter, r *http.Request, c reqCtx) (albumInput, error) {
	var in albumInput
	if err := readJSON(w, r, &in); err != nil {
		return in, err
	}
	var err error
	if in.Name, err = required(in.Name, "Titel", 100); err != nil {
		return in, err
	}
	if in.SortOrder == "" {
		in.SortOrder = "asc"
	}
	if in.SortOrder != "asc" && in.SortOrder != "desc" {
		return in, fail(http.StatusBadRequest, "Ungültige Sortierung")
	}
	if in.Visibility == "" {
		in.Visibility = "participants"
	}
	if in.Visibility != "all" && in.Visibility != "participants" {
		return in, fail(http.StatusBadRequest, "Ungültige Sichtbarkeit")
	}
	clean := func(ids []string) []string {
		ids = slices.Clone(ids)
		slices.Sort(ids)
		return slices.Compact(ids)
	}
	in.everyone = in.AssigneesAll == nil || *in.AssigneesAll
	in.allWrite = in.WritersAll == nil || *in.WritersAll
	if in.everyone {
		in.AssigneeIDs = nil
	}
	if in.allWrite {
		in.WriterIDs = nil
	}
	in.AssigneeIDs, in.WriterIDs = clean(in.AssigneeIDs), clean(in.WriterIDs)
	for _, id := range append(slices.Clone(in.AssigneeIDs), in.WriterIDs...) {
		var found int
		err := s.db.QueryRowContext(r.Context(), `SELECT 1 FROM memberships WHERE family_id = ? AND user_id = ?`, c.familyID, id).Scan(&found)
		if errors.Is(err, sql.ErrNoRows) {
			return in, fail(http.StatusBadRequest, "Diese Person gehört nicht "+familyTypes[c.familyType].to+".")
		}
		if err != nil {
			return in, err
		}
	}
	if !in.everyone {
		for _, id := range in.WriterIDs {
			if !slices.Contains(in.AssigneeIDs, id) {
				return in, fail(http.StatusBadRequest, "Hinzufügen dürfen nur Personen, die das Album betrifft.")
			}
		}
	}
	if in.CategoryID != "" {
		var found int
		err := s.db.QueryRowContext(r.Context(), `SELECT 1 FROM categories WHERE id = ? AND family_id = ?`, in.CategoryID, c.familyID).Scan(&found)
		if errors.Is(err, sql.ErrNoRows) {
			return in, fail(http.StatusBadRequest, "Unbekannte Kategorie")
		}
		if err != nil {
			return in, err
		}
	}
	return in, nil
}

func setAlbumPeople(ctx context.Context, tx *database.Tx, albumID string, in albumInput) error {
	for table, ids := range map[string][]string{"photo_album_assignees": in.AssigneeIDs, "photo_album_writers": in.WriterIDs} {
		if _, err := tx.ExecContext(ctx, `DELETE FROM `+table+` WHERE album_id = ?`, albumID); err != nil {
			return err
		}
		for _, id := range ids {
			if _, err := tx.ExecContext(ctx, `INSERT INTO `+table+` (album_id, user_id) VALUES (?, ?)`, albumID, id); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *Server) createAlbum(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	in, err := s.readAlbum(w, r, c)
	if err != nil {
		return err
	}
	// The creator is always in; they need not be named.
	drop := func(ids []string) []string {
		return slices.DeleteFunc(ids, func(u string) bool { return u == c.userID })
	}
	in.AssigneeIDs, in.WriterIDs = drop(in.AssigneeIDs), drop(in.WriterIDs)
	ctx := r.Context()
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	id := newID()
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO photo_albums (id, family_id, name, category_id, created_by, assignees_all, writers_all, visibility, sort_order, created_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		id, c.familyID, in.Name, nullable(in.CategoryID), c.userID, in.everyone, in.allWrite, in.Visibility, in.SortOrder, now()); err != nil {
		return err
	}
	if err := setAlbumPeople(ctx, tx, id, in); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	writeJSON(w, http.StatusCreated, map[string]string{"id": id})
	return nil
}

func (s *Server) updateAlbum(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.albumChangeAccess(ctx, c, id); err != nil {
		return err
	}
	in, err := s.readAlbum(w, r, c)
	if err != nil {
		return err
	}
	// The creator stays in, also when a manager changes it.
	var creator sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT created_by FROM photo_albums WHERE id = ?`, id).Scan(&creator); err != nil {
		return err
	}
	drop := func(ids []string) []string {
		return slices.DeleteFunc(ids, func(u string) bool { return u == creator.String })
	}
	in.AssigneeIDs, in.WriterIDs = drop(in.AssigneeIDs), drop(in.WriterIDs)
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx,
		`UPDATE photo_albums SET name = ?, category_id = ?, assignees_all = ?, writers_all = ?, visibility = ?, sort_order = ?
		 WHERE id = ? AND family_id = ?`,
		in.Name, nullable(in.CategoryID), in.everyone, in.allWrite, in.Visibility, in.SortOrder, id, c.familyID); err != nil {
		return err
	}
	if err := setAlbumPeople(ctx, tx, id, in); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return noContent(w)
}

// deleteAlbum deletes the album; its photos stay in the Meine Fotos of their owners.
func (s *Server) deleteAlbum(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.albumChangeAccess(ctx, c, id); err != nil {
		return err
	}
	res, err := s.db.ExecContext(ctx, `DELETE FROM photo_albums WHERE id = ? AND family_id = ?`, id, c.familyID)
	if err := requireAffected(res, err); err != nil {
		return err
	}
	return noContent(w)
}

// listAlbumPhotos returns the photos of an album by when they were taken, as the album
// is sorted, with who they belong to and whether the user may take them out.
func (s *Server) listAlbumPhotos(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.albumAccess(ctx, c, id); err != nil {
		return err
	}
	var order string
	var creator sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT sort_order, created_by FROM photo_albums WHERE id = ?`, id).Scan(&order, &creator); err != nil {
		return err
	}
	direction := "ASC"
	if order == "desc" {
		direction = "DESC"
	}
	rows, err := queryRows(ctx, s.db,
		`SELECT p.file_id AS id, f.name, p.taken_at, p.width, p.height, p.description, p.user_id, COALESCE(NULLIF(m.name, ''), u.name, '') AS owner_name, ap.added_at
		 FROM photo_album_photos ap JOIN photos p ON p.file_id = ap.file_id JOIN files f ON f.id = p.file_id
		 LEFT JOIN memberships m ON m.family_id = p.family_id AND m.user_id = p.user_id LEFT JOIN users u ON u.id = p.user_id
		 WHERE ap.album_id = ? ORDER BY p.taken_at `+direction+`, ap.added_at `+direction+`, p.file_id`, id)
	if err != nil {
		return err
	}
	editor := c.isManager() || c.isAdmin || creator.String == c.userID
	for _, row := range rows {
		row["can_remove"] = editor || row["user_id"] == c.userID
	}
	writeJSON(w, http.StatusOK, rows)
	return nil
}

// setMyAlbumPhotos is PUT /albums/{id}/mine: which of the user's own photos are in the
// album. Adding needs the right to add; taking one's own out is always possible.
func (s *Server) setMyAlbumPhotos(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.albumAccess(ctx, c, id); err != nil {
		return err
	}
	var in struct {
		PhotoIDs []string `json:"photo_ids"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	mine, err := queryRows(ctx, s.db, `SELECT file_id FROM photos WHERE family_id = ? AND user_id = ?`, c.familyID, c.userID)
	if err != nil {
		return err
	}
	own := map[string]bool{}
	for _, row := range mine {
		own[row["file_id"].(string)] = true
	}
	wanted := map[string]bool{}
	for _, pid := range in.PhotoIDs {
		if !own[pid] {
			return fail(http.StatusBadRequest, "Das ist nicht dein Foto.")
		}
		wanted[pid] = true
	}
	inAlbum, err := queryRows(ctx, s.db,
		`SELECT ap.file_id FROM photo_album_photos ap JOIN photos p ON p.file_id = ap.file_id
		 WHERE ap.album_id = ? AND p.user_id = ?`, id, c.userID)
	if err != nil {
		return err
	}
	there := map[string]bool{}
	for _, row := range inAlbum {
		there[row["file_id"].(string)] = true
	}
	var add, remove []string
	for _, pid := range in.PhotoIDs {
		if !there[pid] && !slices.Contains(add, pid) {
			add = append(add, pid)
		}
	}
	for pid := range there {
		if !wanted[pid] {
			remove = append(remove, pid)
		}
	}
	if len(add) > 0 {
		if err := s.albumWriteAccess(ctx, c, id); err != nil {
			return err
		}
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for i, pid := range add {
		if _, err := tx.ExecContext(ctx, `INSERT INTO photo_album_photos (album_id, file_id, added_at) VALUES (?, ?, ?)`, id, pid, addedAt(i)); err != nil {
			return err
		}
	}
	for _, pid := range remove {
		if _, err := tx.ExecContext(ctx, `DELETE FROM photo_album_photos WHERE album_id = ? AND file_id = ?`, id, pid); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return noContent(w)
}

// removeAlbumPhoto takes a photo out of an album: its owner may, and who may change the album.
func (s *Server) removeAlbumPhoto(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id, pid := r.Context(), r.PathValue("id"), r.PathValue("pid")
	if err := s.albumAccess(ctx, c, id); err != nil {
		return err
	}
	var owner string
	err := s.db.QueryRowContext(ctx,
		`SELECT p.user_id FROM photo_album_photos ap JOIN photos p ON p.file_id = ap.file_id WHERE ap.album_id = ? AND ap.file_id = ?`,
		id, pid).Scan(&owner)
	if errors.Is(err, sql.ErrNoRows) {
		return errNotFound
	}
	if err != nil {
		return err
	}
	if owner != c.userID {
		if err := s.albumChangeAccess(ctx, c, id); err != nil {
			var apiErr *apiError
			if errors.As(err, &apiErr) && apiErr.status == http.StatusForbidden {
				return fail(http.StatusForbidden, "Fotos anderer nehmen nur sie selbst oder wer das Album angelegt hat heraus.")
			}
			return err
		}
	}
	res, err := s.db.ExecContext(ctx, `DELETE FROM photo_album_photos WHERE album_id = ? AND file_id = ?`, id, pid)
	if err := requireAffected(res, err); err != nil {
		return err
	}
	return noContent(w)
}

// setAlbumCover chooses the cover of an album among its photos.
func (s *Server) setAlbumCover(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.albumChangeAccess(ctx, c, id); err != nil {
		return err
	}
	var in struct {
		PhotoID string `json:"photo_id"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	var found int
	err := s.db.QueryRowContext(ctx, `SELECT 1 FROM photo_album_photos WHERE album_id = ? AND file_id = ?`, id, in.PhotoID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return fail(http.StatusBadRequest, "Das Foto ist nicht in diesem Album.")
	}
	if err != nil {
		return err
	}
	if _, err := s.db.ExecContext(ctx, `UPDATE photo_albums SET cover_id = ? WHERE id = ?`, in.PhotoID, id); err != nil {
		return err
	}
	return noContent(w)
}

// deleteMemberPhotos is the part of deleteMemberData for albums, which works like that
// for shopping lists: an album only the member could see goes, others stay. Their
// photos go with their files.
func deleteMemberPhotos(ctx context.Context, tx *database.Tx, familyID, userID string) error {
	const ownAlbums = `SELECT a.id FROM photo_albums a WHERE a.family_id = ?1 AND a.created_by = ?2 AND a.visibility = 'participants'
		AND a.assignees_all = 0 AND NOT EXISTS (SELECT 1 FROM photo_album_assignees x WHERE x.album_id = a.id AND x.user_id <> ?2)`
	const inFamily = `album_id IN (SELECT id FROM photo_albums WHERE family_id = ?1)`
	for _, query := range []string{
		`DELETE FROM photo_albums WHERE id IN (` + ownAlbums + `)`,
		`DELETE FROM photo_album_assignees WHERE user_id = ?2 AND ` + inFamily,
		`DELETE FROM photo_album_writers WHERE user_id = ?2 AND ` + inFamily,
		`UPDATE photo_albums SET created_by = NULL WHERE family_id = ?1 AND created_by = ?2`,
	} {
		if _, err := tx.ExecContext(ctx, query, familyID, userID); err != nil {
			return err
		}
	}
	for _, query := range []string{
		// Nobody could see it any more.
		`DELETE FROM photo_albums WHERE family_id = ?1 AND created_by IS NULL AND assignees_all = 0 AND visibility = 'participants'
		 AND NOT EXISTS (SELECT 1 FROM photo_album_assignees x WHERE x.album_id = photo_albums.id)`,
		// Nobody could add to it any more: then all it concerns may.
		`UPDATE photo_albums SET writers_all = 1 WHERE family_id = ?1 AND writers_all = 0 AND created_by IS NULL
		 AND NOT EXISTS (SELECT 1 FROM photo_album_writers y WHERE y.album_id = photo_albums.id)`,
	} {
		if _, err := tx.ExecContext(ctx, query, familyID); err != nil {
			return err
		}
	}
	return nil
}

// exifHead is how much of a photo is read for its details: EXIF sits at the start.
const exifHead = 256 << 10

// photoInfo tells what is known about a photo: the file, when it was taken and the
// description, and what the camera wrote into it (device, exposure, place). The details
// are read from the photo each time, so they hold for photos from before as well.
func (s *Server) photoInfo(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.photoAccess(ctx, c, id); err != nil {
		return err
	}
	var name, mime, takenAt, description, owner, ownerName, created string
	var size int64
	var width, height int
	if err := s.db.QueryRowContext(ctx,
		`SELECT f.name, f.mime, f.size, p.taken_at, p.description, p.width, p.height, p.user_id, COALESCE(m.name, ''), p.created_at
		 FROM photos p JOIN files f ON f.id = p.file_id LEFT JOIN users m ON m.id = p.user_id WHERE p.file_id = ?`, id).
		Scan(&name, &mime, &size, &takenAt, &description, &width, &height, &owner, &ownerName, &created); err != nil {
		return err
	}
	out := map[string]any{
		"id": id, "name": name, "mime": mime, "size": size, "taken_at": takenAt, "description": description,
		"width": width, "height": height, "user_id": owner, "owner_name": ownerName, "created_at": created,
		"can_edit": owner == c.userID,
	}
	if body, _, err := s.files.Get(ctx, fileKey(c.familyID, id)); err == nil {
		head, _ := io.ReadAll(io.LimitReader(body, exifHead))
		body.Close()
		info := readExif(head)
		if info.make != "" || info.model != "" {
			out["camera"] = cameraName(info.make, info.model)
		}
		if info.lens != "" {
			out["lens"] = info.lens
		}
		if info.fNumber > 0 {
			out["f_number"] = info.fNumber
		}
		if info.exposure > 0 {
			out["exposure"] = info.exposure
		}
		if info.iso > 0 {
			out["iso"] = info.iso
		}
		if info.focalLength > 0 {
			out["focal_length"] = info.focalLength
		}
		if info.focal35 > 0 {
			out["focal_35mm"] = info.focal35
		}
		if info.hasGPS {
			out["latitude"], out["longitude"] = info.latitude, info.longitude
			if info.hasAltitude {
				out["altitude"] = info.altitude
			}
		}
	}
	writeJSON(w, http.StatusOK, out)
	return nil
}

// cameraName joins maker and model, without the maker twice as in "Canon Canon EOS R6".
func cameraName(maker, model string) string {
	if maker == "" || strings.HasPrefix(strings.ToLower(model), strings.ToLower(strings.Fields(maker)[0])) {
		return model
	}
	if model == "" {
		return maker
	}
	return maker + " " + model
}

// updatePhoto changes the description and when the photo was taken; only its owner may.
func (s *Server) updatePhoto(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	var in struct {
		Description string `json:"description"`
		TakenAt     string `json:"taken_at"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	description := strings.TrimSpace(in.Description)
	if len([]rune(description)) > 2000 {
		return fail(http.StatusBadRequest, "Die Beschreibung ist zu lang")
	}
	// As the camera's clock: the time as one remembers it, without a zone.
	taken, err := time.Parse("2006-01-02T15:04:05", in.TakenAt)
	if err != nil || taken.Year() < 1800 || taken.Year() > 2200 {
		return fail(http.StatusBadRequest, "Ungültiges Aufnahmedatum")
	}
	if err := requireAffected(s.db.ExecContext(r.Context(),
		`UPDATE photos SET description = ?, taken_at = ? WHERE file_id = ? AND family_id = ? AND user_id = ?`,
		description, taken.Format("2006-01-02T15:04:05"), r.PathValue("id"), c.familyID, c.userID)); err != nil {
		return err
	}
	return noContent(w)
}
