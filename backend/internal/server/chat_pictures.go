package server

import (
	"context"
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/kinturas/kintura/backend/internal/storage"
)

// Bilder in Chats: like photos of Fotos, each gets a thumbnail for the message and a
// version for the whole screen, made once and kept beside it (see photo_views.go); the
// picture itself is only for downloading and sharing. Unless the setting keeps
// originals, a very large one is kept smaller, as in Fotos.

func viewStateOf(ready bool) int {
	if ready {
		return viewReady
	}
	return viewMissing
}

// prepareChatPicture makes the versions of a picture just stored for a chat and puts a
// smaller one in place of a very large one if so set. A picture that cannot be read
// stays as it is and is shown as it is.
func (s *Server) prepareChatPicture(ctx context.Context, familyID string, up *upload) (int, error) {
	key := fileKey(familyID, up.id)
	f, _, err := s.files.Get(ctx, key)
	if err != nil {
		return 0, err
	}
	data, err := io.ReadAll(f)
	f.Close()
	if err != nil {
		return 0, err
	}
	keepOriginal, err := s.boolSetting(ctx, settingKeepOriginal)
	if err != nil {
		return 0, err
	}
	release, err := takeScaleSlot(ctx)
	if err != nil {
		return 0, err
	}
	set, err := photoVersions(data, readExif(data).orientation, keepOriginal)
	release()
	if err != nil {
		return viewFailed, nil
	}
	if set.original != nil {
		if err := s.putStored(ctx, key, set.original); err != nil {
			return 0, err
		}
		up.size = int64(len(set.original))
		if up.mime != "image/jpeg" {
			up.mime = "image/jpeg"
			up.name = strings.TrimSuffix(up.name, filepath.Ext(up.name)) + ".jpg"
		}
	}
	if err := s.putStored(ctx, photoViewKey(key), set.view); err != nil {
		return 0, err
	}
	if err := s.putStored(ctx, photoThumbKey(key), set.thumb); err != nil {
		return 0, err
	}
	return viewReady, nil
}

// chatPictureThumb is GET .../chats/{id}/attachments/{fileId}/thumb, the picture small
// for the message.
func (s *Server) chatPictureThumb(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	return s.serveChatPicture(w, r, c, photoThumbKey)
}

// chatPictureDisplay is GET .../chats/{id}/attachments/{fileId}/display, the picture as
// large as a screen.
func (s *Server) chatPictureDisplay(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	return s.serveChatPicture(w, r, c, photoViewKey)
}

// serveChatPicture sends a version of a picture in a chat. Without it yet, the answer is
// 202 with nothing, and the picture goes to the front of the queue; a live message
// photo-view tells when it is there. Of a picture that cannot be made smaller, the
// picture itself stands in.
func (s *Server) serveChatPicture(w http.ResponseWriter, r *http.Request, c reqCtx, version func(string) string) error {
	id, _, mime, err := s.chatFile(r, c)
	if err != nil {
		return err
	}
	ctx := r.Context()
	var kind string
	var state int
	if err := s.db.QueryRowContext(ctx, `SELECT kind, view_ready FROM files WHERE id = ?`, id).Scan(&kind, &state); err != nil {
		return err
	}
	if kind != "photo" {
		return errNotFound
	}
	ref := photoRef{familyID: c.familyID, id: id, chat: true}
	key := fileKey(c.familyID, id)
	send := func(key, contentType string) (bool, error) {
		f, size, err := s.files.Get(ctx, key)
		if errors.Is(err, storage.ErrNotFound) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		defer f.Close()
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", photoCaching)
		w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		_, err = io.Copy(w, f)
		return true, err
	}
	switch state {
	case viewReady:
		if sent, err := send(version(key), "image/jpeg"); sent || err != nil {
			return err
		}
		// Lost from the storage: made again.
		if err := s.setViewState(ctx, ref, viewMissing); err != nil {
			return err
		}
	case viewFailed:
		if sent, err := send(key, mime); sent || err != nil {
			return err
		}
		return errNotFound
	}
	s.photoViews.request(ref)
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Retry-After", "5")
	w.WriteHeader(http.StatusAccepted)
	return nil
}
