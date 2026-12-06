package server

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"strconv"
	"sync"
	"time"
)

// Anzeigebilder: every photo is shown on a whole screen in one version, its long side
// photoViewSide pixels, which is made once and kept next to the photo. A photo that
// comes in gets it right away. For one without, as from before, a request never makes
// it, since making them for a whole row of photos at once took the server down: the app
// shows the thumbnail meanwhile, and the photo goes to the front of a queue. When the
// version is there, a live message with the photo's id tells the app to load it. The
// job photo-views makes it for all the others, one after the other.

// photos.view_ready
const (
	viewMissing = 0
	viewReady   = 1
	viewFailed  = 2 // the photo could not be read; the thumbnail stands in
)

// photoViewKey is where the version of a photo for the screen is kept, next to the
// photo under key; see fileKey.
func photoViewKey(key string) string { return key + "-view-" + strconv.Itoa(photoViewSide) }

// oldPhotoViewSides are the sizes made for screens before, on request, which go when
// the photo goes or gets its one version.
var oldPhotoViewSides = []int{1280, 1920, 2560, 3840}

// photoScaleSlots limits how many photos are made smaller at once, on upload and in the
// background: each decoded photo takes up to a few hundred MB and a processor for a while.
var photoScaleSlots = make(chan struct{}, 2)

func takeScaleSlot(ctx context.Context) (release func(), err error) {
	select {
	case photoScaleSlots <- struct{}{}:
		return func() { <-photoScaleSlots }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// photoViewJobPause is the rest between two photos of the job.
var photoViewJobPause = 200 * time.Millisecond

type photoRef struct{ familyID, id string }

// maxUrgentViews bounds the queue: the app asks for a photo and up to 20 around it.
const maxUrgentViews = 60

// photoViewQueue holds the photos someone wants to see before the job comes to them,
// and which are being made, so that none is made twice at once.
type photoViewQueue struct {
	mu      sync.Mutex
	urgent  []photoRef
	pending map[string]bool // queued or being made
	wake    chan struct{}
}

func newPhotoViewQueue() *photoViewQueue {
	return &photoViewQueue{pending: map[string]bool{}, wake: make(chan struct{}, 1)}
}

// request puts a photo at the front of the queue unless it is in it already.
func (q *photoViewQueue) request(ref photoRef) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.pending[ref.id] {
		return
	}
	q.pending[ref.id] = true
	// In the order asked for: the app asks for the photo on the screen first, then for
	// those next to it, nearest first.
	q.urgent = append(q.urgent, ref)
	// A long list starts with photos long swiped past; the job gets to them.
	if drop := len(q.urgent) - maxUrgentViews; drop > 0 {
		for _, old := range q.urgent[:drop] {
			delete(q.pending, old.id)
		}
		q.urgent = q.urgent[drop:]
	}
	select {
	case q.wake <- struct{}{}:
	default:
	}
}

func (q *photoViewQueue) next() (photoRef, bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.urgent) == 0 {
		return photoRef{}, false
	}
	ref := q.urgent[0]
	q.urgent = q.urgent[1:]
	return ref, true
}

// claim marks a photo as being made by the job; false if it is queued or being made.
func (q *photoViewQueue) claim(id string) bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.pending[id] {
		return false
	}
	q.pending[id] = true
	return true
}

func (q *photoViewQueue) release(id string) {
	q.mu.Lock()
	delete(q.pending, id)
	q.mu.Unlock()
}

// servePhotoViewQueue makes the photos someone waits for, as long as ctx lasts.
func (s *Server) servePhotoViewQueue(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.photoViews.wake:
		}
		s.makeRequestedViews(ctx)
	}
}

// makeRequestedViews makes the photos in the queue, in the order asked for.
func (s *Server) makeRequestedViews(ctx context.Context) {
	for ctx.Err() == nil {
		ref, ok := s.photoViews.next()
		if !ok {
			return
		}
		err := s.makePhotoView(ctx, ref)
		s.photoViews.release(ref.id)
		if err != nil && ctx.Err() == nil {
			s.logEntry("Anzeigebild", logScope{familyID: ref.familyID}, 0, err.Error())
		}
	}
}

// makePhotoView makes the version of a photo for the screen and tells the circle; a
// photo that cannot be read is marked so, and the thumbnail stands in for it.
func (s *Server) makePhotoView(ctx context.Context, ref photoRef) error {
	var state int
	err := s.db.QueryRowContext(ctx, `SELECT view_ready FROM photos WHERE file_id = ?`, ref.id).Scan(&state)
	if err != nil || state == viewReady {
		// Deleted meanwhile, or made by someone else.
		return nil
	}
	release, err := takeScaleSlot(ctx)
	if err != nil {
		return err
	}
	view, err := s.scalePhotoView(ctx, fileKey(ref.familyID, ref.id))
	release()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		if _, dbErr := s.db.ExecContext(ctx, `UPDATE photos SET view_ready = ? WHERE file_id = ?`, viewFailed, ref.id); dbErr != nil {
			return dbErr
		}
		return fmt.Errorf("Foto %s: %w", ref.id, err)
	}
	key := fileKey(ref.familyID, ref.id)
	if _, err := s.files.Put(ctx, photoViewKey(key), bytes.NewReader(view), "image/jpeg"); err != nil {
		return err
	}
	if _, err := s.db.ExecContext(ctx, `UPDATE photos SET view_ready = ? WHERE file_id = ?`, viewReady, ref.id); err != nil {
		return err
	}
	for _, side := range oldPhotoViewSides {
		s.files.Delete(ctx, key+"-view-"+strconv.Itoa(side))
	}
	s.publishPhotoView(ref)
	return nil
}

func (s *Server) scalePhotoView(ctx context.Context, key string) ([]byte, error) {
	f, _, err := s.files.Get(ctx, key)
	if err != nil {
		return nil, err
	}
	data, err := io.ReadAll(f)
	f.Close()
	if err != nil {
		return nil, err
	}
	return photoView(data, readExif(data).orientation)
}

func (s *Server) photoViewJob() job {
	return job{
		name:  "photo-views",
		title: "Anzeigebilder für Fotos",
		description: fmt.Sprintf("Verkleinert Fotos ohne Anzeigebild einmalig auf %d Pixel an der langen Seite, eins nach dem anderen. "+
			"Neue Fotos bekommen es schon beim Hochladen. Will jemand ein Foto ohne Anzeigebild ansehen, kommt es auch bei "+
			"ausgeschaltetem Job sofort dran; bis dahin zeigt die App das Vorschaubild.", photoViewSide),
		every:       time.Hour,
		onByDefault: true,
		run:         s.makeMissingPhotoViews,
	}
}

// makeMissingPhotoViews makes the version for the screen of every photo without, the
// latest first, as they are the most likely to be looked at.
func (s *Server) makeMissingPhotoViews(ctx context.Context, p *jobProgress) error {
	var total int
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM photos WHERE view_ready = ?`, viewMissing).Scan(&total); err != nil {
		return err
	}
	p.setTotal(total)
	var failed int
	// Those the queue is making are left out, for the next round.
	skip := map[string]bool{}
	for {
		rows, err := queryRows(ctx, s.db,
			`SELECT file_id, family_id FROM photos WHERE view_ready = ? ORDER BY created_at DESC, file_id LIMIT 50`, viewMissing)
		if err != nil {
			return err
		}
		var todo []photoRef
		for _, row := range rows {
			if id := row["file_id"].(string); !skip[id] {
				todo = append(todo, photoRef{familyID: row["family_id"].(string), id: id})
			}
		}
		if len(todo) == 0 {
			break
		}
		for _, ref := range todo {
			if !jobPause(ctx, photoViewJobPause) {
				return ctx.Err()
			}
			if !s.photoViews.claim(ref.id) {
				skip[ref.id] = true
				continue
			}
			err := s.makePhotoView(ctx, ref)
			s.photoViews.release(ref.id)
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if err != nil {
				// Marked as failed, or a passing fault of the database or storage.
				failed++
				skip[ref.id] = true
				s.logEntry("job photo-views", logScope{familyID: ref.familyID}, 0, err.Error())
			}
			p.add(1)
		}
	}
	if failed > 0 {
		return fmt.Errorf("%d Fotos ließen sich nicht verkleinern, siehe Log", failed)
	}
	return nil
}

// deleteStored deletes a stored file and, for a photo, the versions made to show it.
func (s *Server) deleteStored(ctx context.Context, key string) error {
	err := s.files.Delete(ctx, key)
	err = errors.Join(err, s.files.Delete(ctx, photoViewKey(key)))
	for _, side := range oldPhotoViewSides {
		err = errors.Join(err, s.files.Delete(ctx, key+"-view-"+strconv.Itoa(side)))
	}
	return err
}
