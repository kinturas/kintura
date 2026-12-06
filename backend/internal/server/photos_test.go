package server

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/kinturas/kintura/backend/internal/storage"
)

// photoJPEG makes a JPEG of w×h, with an EXIF block saying when it was taken and how it
// is turned unless taken is empty.
func photoJPEG(t *testing.T, w, h int, taken string, orientation uint16) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for x := range w {
		img.Set(x, 0, color.RGBA{R: 255, A: 255})
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, img, nil); err != nil {
		t.Fatal(err)
	}
	data := out.Bytes()
	if taken == "" {
		return data
	}
	// TIFF, little endian: IFD0 at 8 with orientation and the pointer to the EXIF IFD at
	// 38, which holds DateTimeOriginal, its text at 56.
	le := binary.LittleEndian
	tiff := make([]byte, 76)
	copy(tiff, "II")
	le.PutUint16(tiff[2:], 42)
	le.PutUint32(tiff[4:], 8)
	le.PutUint16(tiff[8:], 2)
	entry := func(at int, tag, typ uint16, count, value uint32) {
		le.PutUint16(tiff[at:], tag)
		le.PutUint16(tiff[at+2:], typ)
		le.PutUint32(tiff[at+4:], count)
		le.PutUint32(tiff[at+8:], value)
	}
	entry(10, tagOrientation, 3, 1, uint32(orientation))
	entry(22, tagExifIFD, 4, 1, 38)
	le.PutUint16(tiff[38:], 1)
	entry(40, tagDateTimeOriginal, 2, 20, 56)
	copy(tiff[56:], taken+"\x00")
	segment := append([]byte("Exif\x00\x00"), tiff...)
	app1 := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(app1[2:], uint16(len(segment)+2))
	return append(append(append([]byte{0xFF, 0xD8}, app1...), segment...), data[2:]...)
}

func TestReadExif(t *testing.T) {
	info := readExif(photoJPEG(t, 8, 4, "2024:07:14 18:30:05", 6))
	if info.orientation != 6 || info.takenAt.Format("2006-01-02T15:04:05") != "2024-07-14T18:30:05" {
		t.Fatalf("exif: %+v", info)
	}
	if info := readExif(photoJPEG(t, 8, 4, "", 0)); !info.takenAt.IsZero() || info.orientation != 1 {
		t.Fatalf("without: %+v", info)
	}
	// Broken blocks give nothing, and never a panic.
	broken := photoJPEG(t, 8, 4, "2024:07:14 18:30:05", 6)
	binary.LittleEndian.PutUint32(broken[4+6+4+4:], 9999)
	_ = readExif(broken)
	_ = readExif([]byte{0xFF, 0xD8, 0xFF, 0xE1, 0, 200, 'E'})
}

func TestPhotoThumbnailIsUpright(t *testing.T) {
	thumb, w, h, err := photoThumbnail(photoJPEG(t, 1600, 800, "", 0), 6)
	if err != nil {
		t.Fatal(err)
	}
	// Turned a quarter: stored wide, it stands upright.
	if w != 800 || h != 1600 {
		t.Fatalf("size %dx%d", w, h)
	}
	config, _, err := image.DecodeConfig(bytes.NewReader(thumb))
	if err != nil || config.Width != 400 || config.Height != 800 {
		t.Fatalf("thumb %v %v", config, err)
	}
}

// getImage asks for a photo's picture with a token.
func (e *testEnv) getImage(token, path string) (int, []byte, http.Header) {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.srv.URL+path, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer res.Body.Close()
	body, _ := io.ReadAll(res.Body)
	return res.StatusCode, body, res.Header
}

func (e *testEnv) stored(key string) bool {
	e.t.Helper()
	f, _, err := e.server.files.Get(context.Background(), key)
	if errors.Is(err, storage.ErrNotFound) {
		return false
	}
	if err != nil {
		e.t.Fatal(err)
	}
	f.Close()
	return true
}

// forgetView makes a photo as from before there were versions made on upload, with one
// of the versions made on request then.
func (e *testEnv) forgetView(id string) {
	e.t.Helper()
	key := e.files.keyOf(id)
	ctx := context.Background()
	if err := e.server.files.Delete(ctx, photoViewKey(key)); err != nil {
		e.t.Fatal(err)
	}
	if _, err := e.server.files.Put(ctx, key+"-view-1280", bytes.NewReader([]byte("alt")), "image/jpeg"); err != nil {
		e.t.Fatal(err)
	}
	if _, err := e.server.db.ExecContext(ctx, `UPDATE photos SET view_ready = 0 WHERE file_id = ?`, id); err != nil {
		e.t.Fatal(err)
	}
}

func TestPhotoViewIsMadeOnUpload(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, _ := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos"
	_, out := e.uploadTo(a, base+"/mine", "weit.jpg", photoJPEG(t, 3000, 1000, "2024:07:14 18:30:05", 6))
	id := out["id"].(string)

	if status, _, _ := e.getImage(b, base+"/images/"+id+"/display"); status != 404 {
		t.Fatalf("b: %d", status)
	}
	// Upright and its long side 1600, for every screen; the old route ignores the size.
	for _, path := range []string{"/display", "/view?size=1000", "/view?size=4000"} {
		status, body, header := e.getImage(a, base+"/images/"+id+path)
		if status != 200 || header.Get("Cache-Control") != photoCaching {
			t.Fatalf("%s: %d %v", path, status, header)
		}
		config, _, err := image.DecodeConfig(bytes.NewReader(body))
		if err != nil || config.Width != 533 || config.Height != 1600 {
			t.Fatalf("%s: %v %v", path, config, err)
		}
	}
	viewKey := photoViewKey(e.files.keyOf(id))
	if !e.stored(viewKey) {
		t.Fatal("not kept")
	}
	e.expect(204, "DELETE", base+"/mine/"+id, a, nil)
	if e.stored(viewKey) {
		t.Fatal("view left behind")
	}
}

func TestPhotoViewOfOldPhotoIsQueued(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	base := "/api/families/" + fid + "/photos"
	_, out := e.uploadTo(a, base+"/mine", "alt.jpg", photoJPEG(t, 2000, 1000, "", 0))
	id := out["id"].(string)
	e.forgetView(id)
	var userID string
	if err := e.server.db.QueryRow(`SELECT id FROM users WHERE email = 'a@example.de'`).Scan(&userID); err != nil {
		t.Fatal(err)
	}
	sub := e.server.live.subscribe(userID)
	defer e.server.live.unsubscribe(sub)

	// Never made on request: the app hears to wait, an app from before gets an error it
	// does not keep.
	status, body, header := e.getImage(a, base+"/images/"+id+"/display")
	if status != 202 || len(body) != 0 || header.Get("Cache-Control") != "no-store" {
		t.Fatalf("display: %d %q %v", status, body, header)
	}
	status, body, _ = e.getImage(a, base+"/images/"+id+"/view?size=1280")
	if status != 503 || !strings.Contains(string(body), "vorbereitet") {
		t.Fatalf("view: %d %s", status, body)
	}
	if ref, ok := e.server.photoViews.next(); !ok || ref.id != id || ref.familyID != fid {
		t.Fatalf("queue: %v %v", ref, ok)
	}
	e.server.photoViews.release(id)
	e.server.photoViews.request(photoRef{familyID: fid, id: id})
	e.server.makeRequestedViews(t.Context())

	select {
	case msg := <-sub.ch:
		if msg != (liveMessage{Family: fid, Topic: "photo-view", Photo: id}) {
			t.Fatalf("live: %+v", msg)
		}
	default:
		t.Fatal("nobody told")
	}
	status, body, _ = e.getImage(a, base+"/images/"+id+"/display")
	if config, _, err := image.DecodeConfig(bytes.NewReader(body)); status != 200 || err != nil || config.Width != 1600 || config.Height != 800 {
		t.Fatalf("display: %d %v %v", status, config, err)
	}
	if e.stored(e.files.keyOf(id) + "-view-1280") {
		t.Fatal("old version left behind")
	}
}

func TestPhotoViewJob(t *testing.T) {
	e := newEnv(t)
	photoViewJobPause = 0
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	base := "/api/families/" + fid + "/photos"
	var ids []string
	for range 3 {
		_, out := e.uploadTo(a, base+"/mine", "x.jpg", photoJPEG(t, 1000, 2000, "", 0))
		ids = append(ids, out["id"].(string))
	}
	for _, id := range ids {
		e.forgetView(id)
	}
	// The last one was lost to something unreadable.
	broken := ids[2]
	if err := e.server.files.Delete(context.Background(), e.files.keyOf(broken)); err != nil {
		t.Fatal(err)
	}
	if _, err := e.server.files.Put(context.Background(), e.files.keyOf(broken), bytes.NewReader([]byte("kaputt")), "image/jpeg"); err != nil {
		t.Fatal(err)
	}
	progress := &jobProgress{}
	err := e.server.makeMissingPhotoViews(t.Context(), progress)
	if err == nil || !strings.Contains(err.Error(), "1 Bilder") {
		t.Fatalf("err %v", err)
	}
	if progress.done != 3 || progress.total != 3 {
		t.Fatalf("progress %d/%d", progress.done, progress.total)
	}
	for _, id := range ids {
		var state int
		if err := e.server.db.QueryRow(`SELECT view_ready FROM photos WHERE file_id = ?`, id).Scan(&state); err != nil {
			t.Fatal(err)
		}
		want := viewReady
		if id == broken {
			want = viewFailed
		}
		if state != want {
			t.Fatalf("%s: %d, want %d", id, state, want)
		}
	}
	// The thumbnail stands in for one that cannot be made.
	status, body, _ := e.getImage(a, base+"/images/"+broken+"/display")
	if config, _, err := image.DecodeConfig(bytes.NewReader(body)); status != 200 || err != nil || config.Width != 400 {
		t.Fatalf("broken: %d %v %v", status, config, err)
	}
	// Nothing left to do.
	progress = &jobProgress{}
	if err := e.server.makeMissingPhotoViews(t.Context(), progress); err != nil || progress.total != 0 {
		t.Fatalf("again: %v %d", err, progress.total)
	}
}

func TestAdminJobs(t *testing.T) {
	e := newEnv(t)
	photoViewJobPause = 0
	token := e.activatedAdmin()
	other := e.register("b@example.de", "B", "B")
	e.expect(403, "GET", "/api/admin/jobs", other, nil)
	e.expect(403, "POST", "/api/admin/jobs/photo-views/run", other, nil)

	job := func() obj {
		var list []obj
		if err := e.getJSON("/api/admin/jobs", token, &list); err != nil {
			t.Fatal(err)
		}
		if len(list) != 1 || list[0]["name"] != "photo-views" {
			t.Fatalf("jobs %v", list)
		}
		return list[0]
	}
	if j := job(); j["enabled"] != true || j["running"] != false {
		t.Fatalf("job %v", j)
	}
	e.expect(404, "PUT", "/api/admin/jobs/gibtsnicht", token, obj{"enabled": true})
	e.expect(400, "PUT", "/api/admin/jobs/photo-views", token, obj{})
	if j := e.expect(200, "PUT", "/api/admin/jobs/photo-views", token, obj{"enabled": false}); j["enabled"] != false {
		t.Fatalf("off %v", j)
	}
	var enabled bool
	if err := e.server.db.QueryRow(`SELECT enabled = 1 FROM jobs WHERE name = 'photo-views'`).Scan(&enabled); err != nil || enabled {
		t.Fatalf("kept %v %v", enabled, err)
	}
	// Started by hand also when off.
	e.expect(200, "POST", "/api/admin/jobs/photo-views/run", token, nil)
	deadline := time.Now().Add(10 * time.Second)
	for job()["running"] == true {
		if time.Now().After(deadline) {
			t.Fatal("still running")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if j := job(); j["finished_at"] == "" || j["error"] != "" {
		t.Fatalf("run %v", j)
	}
	// A new server remembers it is off.
	all, err := e.server.loadJobs(t.Context())
	if err != nil || all.byName["photo-views"].enabled {
		t.Fatalf("reloaded %v", err)
	}
}

func (e *testEnv) photoList(token, path string) []obj {
	e.t.Helper()
	var out []obj
	if err := e.getJSON(path, token, &out); err != nil {
		e.t.Fatal(err)
	}
	return out
}

func photoIDs(rows []obj) string {
	out := ""
	for i, row := range rows {
		if i > 0 {
			out += ","
		}
		out += row["name"].(string)
	}
	return out
}

func TestMyPhotos(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, _ := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos"

	status, out := e.uploadTo(a, base+"/mine", "alt.jpg", photoJPEG(t, 40, 30, "2019:05:01 10:00:00", 1))
	if status != 201 || out["taken_at"] != "2019-05-01T10:00:00" {
		t.Fatalf("upload: %d %v", status, out)
	}
	old := out["id"].(string)
	_, out = e.uploadTo(a, base+"/mine", "neu.jpg", photoJPEG(t, 40, 30, "2023:12:24 18:00:00", 1))
	recent := out["id"].(string)
	// Without EXIF it counts from now: the newest.
	_, out = e.uploadTo(a, base+"/mine", "ohne.jpg", photoJPEG(t, 40, 30, "", 0))
	without := out["id"].(string)
	if status, _ := e.uploadTo(a, base+"/mine", "text.jpg", []byte("kein Bild")); status != 400 {
		t.Fatalf("text: %d", status)
	}
	if got := photoIDs(e.photoList(a, base+"/mine")); got != "ohne.jpg,neu.jpg,alt.jpg" {
		t.Fatalf("order: %s", got)
	}

	// Only for oneself: others see nothing, not even through the files of the circle.
	if got := e.photoList(b, base+"/mine"); len(got) != 0 {
		t.Fatalf("b sees: %v", got)
	}
	e.expect(404, "GET", base+"/images/"+recent+"/thumb", b, nil)
	e.expect(404, "GET", base+"/images/"+recent, b, nil)
	e.expect(404, "GET", "/api/families/"+fid+"/files/"+recent+"/content", a, nil)
	e.expect(404, "DELETE", "/api/families/"+fid+"/files/"+recent, a, nil)
	if got := e.photoList(a, "/api/families/"+fid+"/files?kind=photo"); len(got) != 0 {
		t.Fatalf("files: %v", got)
	}
	if status, _ := e.call("GET", base+"/images/"+recent+"/thumb", a, nil); status != 200 {
		t.Fatalf("thumb: %d", status)
	}
	if status, _ := e.call("GET", base+"/images/"+recent, a, nil); status != 200 {
		t.Fatalf("image: %d", status)
	}

	e.expect(404, "DELETE", base+"/mine/"+old, b, nil)
	e.expect(204, "DELETE", base+"/mine/"+old, a, nil)
	if e.fileStored(old) {
		t.Fatal("still stored")
	}
	if got := photoIDs(e.photoList(a, base+"/mine")); got != "ohne.jpg,neu.jpg" {
		t.Fatalf("after delete: %s", got)
	}
	_ = without
}

func TestAlbums(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, bID := e.addMember(fid, a, "b@example.de")
	c, cID := e.addMember(fid, a, "c@example.de")
	base := "/api/families/" + fid + "/photos"

	e.expect(400, "POST", base+"/albums", b, obj{"name": " "})
	e.expect(400, "POST", base+"/albums", b, obj{"name": "U", "sort_order": "zufällig"})
	// Writers must be among those it concerns.
	e.expect(400, "POST", base+"/albums", b, obj{"name": "U", "assignees_all": false, "assignee_ids": []string{cID},
		"writers_all": false, "writer_ids": []string{"x"}})
	// B's album for C, who may only look; seen by C and B, not by A, who is admin and may not add either.
	album := e.expect(201, "POST", base+"/albums", b, obj{
		"name": "Urlaub", "sort_order": "desc", "assignees_all": false, "assignee_ids": []string{cID},
		"writers_all": false, "writer_ids": []string{}, "visibility": "participants",
	})["id"].(string)
	albums := e.photoList(b, base+"/albums")
	if len(albums) != 1 || albums[0]["can_edit"] != true || albums[0]["can_write"] != true || albums[0]["sort_order"] != "desc" ||
		albums[0]["writers_all"] != false || fmt.Sprint(albums[0]["assignee_ids"]) != "["+cID+"]" || albums[0]["cover_id"] != "" {
		t.Fatalf("albums: %v", albums)
	}
	if got := e.photoList(c, base+"/albums"); len(got) != 1 || got[0]["can_write"] != false || got[0]["can_edit"] != false {
		t.Fatalf("c: %v", got)
	}

	// Uploading into the album keeps it in Meine Fotos too.
	_, out := e.uploadTo(b, base+"/mine?album="+album, "strand.jpg", photoJPEG(t, 40, 30, "2024:07:14 10:00:00", 1))
	beach := out["id"].(string)
	if got := photoIDs(e.photoList(b, base+"/mine")); got != "strand.jpg" {
		t.Fatalf("mine: %s", got)
	}
	_, out = e.uploadTo(b, base+"/mine", "berg.jpg", photoJPEG(t, 40, 30, "2024:07:20 10:00:00", 1))
	mountain := out["id"].(string)
	if status, _ := e.uploadTo(c, base+"/mine?album="+album, "c.jpg", photoJPEG(t, 40, 30, "", 0)); status != 403 {
		t.Fatalf("c may not add: %d", status)
	}
	_, out = e.uploadTo(c, base+"/mine", "c.jpg", photoJPEG(t, 40, 30, "", 0))
	cPhoto := out["id"].(string)
	e.expect(403, "PUT", base+"/albums/"+album+"/mine", c, obj{"photo_ids": []string{cPhoto}})
	// One's own only.
	e.expect(400, "PUT", base+"/albums/"+album+"/mine", b, obj{"photo_ids": []string{cPhoto}})
	e.expect(204, "PUT", base+"/albums/"+album+"/mine", b, obj{"photo_ids": []string{beach, mountain}})

	// Newest first, as chosen; the cover is the photo added first.
	if got := photoIDs(e.photoList(c, base+"/albums/"+album+"/photos")); got != "berg.jpg,strand.jpg" {
		t.Fatalf("album: %s", got)
	}
	if got := e.photoList(c, base+"/albums")[0]; got["cover_id"] != beach || fmt.Sprint(got["photo_count"]) != "2" {
		t.Fatalf("cover: %v", got)
	}
	// C sees the photos of the album, A does not.
	if status, _ := e.call("GET", base+"/images/"+beach+"/thumb", c, nil); status != 200 {
		t.Fatalf("c thumb: %d", status)
	}
	e.expect(404, "GET", base+"/images/"+beach+"/thumb", a, nil)
	e.expect(404, "GET", base+"/albums/"+album+"/photos", a, nil)

	e.expect(403, "PUT", base+"/albums/"+album+"/cover", c, obj{"photo_id": mountain})
	e.expect(400, "PUT", base+"/albums/"+album+"/cover", b, obj{"photo_id": cPhoto})
	e.expect(204, "PUT", base+"/albums/"+album+"/cover", b, obj{"photo_id": mountain})
	if got := e.photoList(b, base+"/albums")[0]["cover_id"]; got != mountain {
		t.Fatalf("chosen cover: %v", got)
	}

	// C may add once allowed; then only C and B take C's photo out.
	e.expect(204, "PUT", base+"/albums/"+album, b, obj{
		"name": "Urlaub", "sort_order": "asc", "assignees_all": false, "assignee_ids": []string{cID},
		"writers_all": true, "visibility": "participants",
	})
	e.expect(204, "PUT", base+"/albums/"+album+"/mine", c, obj{"photo_ids": []string{cPhoto}})
	if got := e.photoList(c, base+"/albums/"+album+"/photos"); len(got) != 3 || got[0]["can_remove"] != false || got[2]["can_remove"] != true {
		t.Fatalf("c album: %v", got)
	}
	e.expect(403, "DELETE", base+"/albums/"+album+"/photos/"+beach, c, nil)
	e.expect(204, "DELETE", base+"/albums/"+album+"/photos/"+cPhoto, b, nil)

	// Deleting a photo takes it out of every album, and with it the cover.
	e.expect(204, "DELETE", base+"/mine/"+mountain, b, nil)
	if got := e.photoList(b, base+"/albums")[0]; got["cover_id"] != beach || fmt.Sprint(got["photo_count"]) != "1" {
		t.Fatalf("after delete: %v", got)
	}
	if got := e.photoList(b, base+"/mine"); len(got) != 1 || fmt.Sprint(got[0]["album_count"]) != "1" {
		t.Fatalf("mine: %v", got)
	}

	// Deleting the album leaves the photos with their owners.
	e.expect(403, "DELETE", base+"/albums/"+album, c, nil)
	e.expect(204, "DELETE", base+"/albums/"+album, b, nil)
	if got := e.photoList(b, base+"/mine"); len(got) != 1 || fmt.Sprint(got[0]["album_count"]) != "0" {
		t.Fatalf("mine after album: %v", got)
	}
	_ = bID
}

func TestAlbumsWhenAMemberLeaves(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, bID := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos"

	private := e.expect(201, "POST", base+"/albums", b, obj{"name": "Nur ich", "assignees_all": false, "assignee_ids": []string{}})["id"].(string)
	shared := e.expect(201, "POST", base+"/albums", b, obj{"name": "Alle"})["id"].(string)
	_, out := e.uploadTo(b, base+"/mine?album="+shared, "b.jpg", photoJPEG(t, 40, 30, "", 0))
	photo := out["id"].(string)
	_, out = e.uploadTo(a, base+"/mine?album="+shared, "a.jpg", photoJPEG(t, 40, 30, "", 0))

	e.expect(204, "DELETE", "/api/families/"+fid+"/members/"+bID, a, nil)
	// Who left keeps everything until it is deleted for good.
	if got := e.photoList(a, base+"/albums"); len(got) != 1 || fmt.Sprint(got[0]["photo_count"]) != "2" {
		t.Fatalf("after leaving: %v", got)
	}
	e.expect(204, "DELETE", "/api/families/"+fid+"/former/"+bID, a, nil)
	albums := e.photoList(a, base+"/albums")
	if len(albums) != 1 || albums[0]["id"] != shared || fmt.Sprint(albums[0]["photo_count"]) != "1" || albums[0]["can_write"] != true {
		t.Fatalf("albums: %v", albums)
	}
	if e.fileStored(photo) {
		t.Fatal("b's photo still stored")
	}
	_ = private
}

// tiffEntry is one tag of a test EXIF block; data longer than 4 bytes goes after the IFDs.
type tiffEntry struct {
	tag, typ uint16
	count    uint32
	data     []byte
}

func asciiEntry(tag uint16, s string) tiffEntry {
	return tiffEntry{tag, 2, uint32(len(s) + 1), append([]byte(s), 0)}
}

func rationalEntry(tag uint16, values ...[2]uint32) tiffEntry {
	data := make([]byte, 8*len(values))
	for i, v := range values {
		binary.LittleEndian.PutUint32(data[8*i:], v[0])
		binary.LittleEndian.PutUint32(data[8*i+4:], v[1])
	}
	return tiffEntry{tag, 5, uint32(len(values)), data}
}

func shortEntry(tag uint16, v uint16) tiffEntry {
	return tiffEntry{tag, 3, 1, binary.LittleEndian.AppendUint16(nil, v)}
}

// exifJPEG makes a small JPEG with IFD0, an EXIF IFD and a GPS IFD; IFD0 gets the
// pointers to the other two.
func exifJPEG(t *testing.T, ifd0, exif, gps []tiffEntry) []byte {
	t.Helper()
	le := binary.LittleEndian
	size := func(entries []tiffEntry) int { return 2 + 12*len(entries) + 4 }
	ifd0 = append(ifd0, tiffEntry{tag: tagExifIFD, typ: 4, count: 1}, tiffEntry{tag: tagGPSIFD, typ: 4, count: 1})
	exifAt := 8 + size(ifd0)
	gpsAt := exifAt + size(exif)
	dataAt := gpsAt + size(gps)
	tiff := make([]byte, dataAt)
	copy(tiff, "II")
	le.PutUint16(tiff[2:], 42)
	le.PutUint32(tiff[4:], 8)
	write := func(at int, entries []tiffEntry) {
		le.PutUint16(tiff[at:], uint16(len(entries)))
		for i, e := range entries {
			p := at + 2 + 12*i
			le.PutUint16(tiff[p:], e.tag)
			le.PutUint16(tiff[p+2:], e.typ)
			le.PutUint32(tiff[p+4:], e.count)
			switch {
			case e.tag == tagExifIFD && e.data == nil:
				le.PutUint32(tiff[p+8:], uint32(exifAt))
			case e.tag == tagGPSIFD && e.data == nil:
				le.PutUint32(tiff[p+8:], uint32(gpsAt))
			case len(e.data) <= 4:
				copy(tiff[p+8:], e.data)
			default:
				le.PutUint32(tiff[p+8:], uint32(len(tiff)))
				tiff = append(tiff, e.data...)
			}
		}
	}
	write(8, ifd0)
	write(exifAt, exif)
	write(gpsAt, gps)
	data := photoJPEG(t, 40, 30, "", 0)
	segment := append([]byte("Exif\x00\x00"), tiff...)
	app1 := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(app1[2:], uint16(len(segment)+2))
	return append(append(append([]byte{0xFF, 0xD8}, app1...), segment...), data[2:]...)
}

func cameraJPEG(t *testing.T) []byte {
	return exifJPEG(t,
		[]tiffEntry{asciiEntry(tagMake, "Canon"), asciiEntry(tagModel, "Canon EOS R6")},
		[]tiffEntry{
			asciiEntry(tagDateTimeOriginal, "2024:07:14 18:30:05"),
			rationalEntry(tagFNumber, [2]uint32{28, 10}),
			rationalEntry(tagExposureTime, [2]uint32{1, 250}),
			shortEntry(tagISO, 400),
			rationalEntry(tagFocalLength, [2]uint32{50, 1}),
			asciiEntry(tagLensModel, "RF50mm F1.8 STM"),
		},
		[]tiffEntry{
			asciiEntry(gpsLatitudeRef, "N"),
			rationalEntry(gpsLatitude, [2]uint32{48, 1}, [2]uint32{8, 1}, [2]uint32{2400, 100}),
			asciiEntry(gpsLongitudeRef, "E"),
			rationalEntry(gpsLongitude, [2]uint32{11, 1}, [2]uint32{34, 1}, [2]uint32{3000, 100}),
			{gpsAltitudeRef, 1, 1, []byte{0}},
			rationalEntry(gpsAltitude, [2]uint32{519, 1}),
		})
}

func TestReadExifDetails(t *testing.T) {
	info := readExif(cameraJPEG(t))
	near := func(a, b float64) bool { return a-b < 1e-6 && b-a < 1e-6 }
	if info.make != "Canon" || info.model != "Canon EOS R6" || info.lens != "RF50mm F1.8 STM" ||
		!near(info.fNumber, 2.8) || !near(info.exposure, 0.004) || info.iso != 400 || !near(info.focalLength, 50) ||
		!info.hasGPS || !near(info.latitude, 48+8.0/60+24.0/3600) || !near(info.longitude, 11+34.0/60+30.0/3600) ||
		!info.hasAltitude || info.altitude != 519 || info.takenAt.Format("2006-01-02T15:04:05") != "2024-07-14T18:30:05" {
		t.Fatalf("exif: %+v", info)
	}
	// Zeros are no place.
	none := readExif(exifJPEG(t, nil, nil, []tiffEntry{
		asciiEntry(gpsLatitudeRef, "N"), rationalEntry(gpsLatitude, [2]uint32{0, 1}, [2]uint32{0, 1}, [2]uint32{0, 1}),
		asciiEntry(gpsLongitudeRef, "E"), rationalEntry(gpsLongitude, [2]uint32{0, 1}, [2]uint32{0, 1}, [2]uint32{0, 1}),
	}))
	if none.hasGPS {
		t.Fatalf("zeros: %+v", none)
	}
	if got := cameraName("Apple", "iPhone 15 Pro"); got != "Apple iPhone 15 Pro" {
		t.Fatal(got)
	}
	if got := cameraName("NIKON CORPORATION", "NIKON Z 6"); got != "NIKON Z 6" {
		t.Fatal(got)
	}
}

func TestPhotoInfoAndChanges(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, _ := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos"
	_, out := e.uploadTo(a, base+"/mine", "IMG_0001.JPG", cameraJPEG(t))
	id := out["id"].(string)
	_, older := e.uploadTo(a, base+"/mine", "alt.jpg", photoJPEG(t, 40, 30, "2020:01:01 10:00:00", 1))

	var info obj
	if err := e.getJSON(base+"/images/"+id+"/info", a, &info); err != nil {
		t.Fatal(err)
	}
	if info["name"] != "IMG_0001.JPG" || info["camera"] != "Canon EOS R6" || info["iso"] != float64(400) ||
		info["f_number"] != 2.8 || info["altitude"] != float64(519) || info["latitude"] == nil ||
		info["can_edit"] != true || info["size"].(float64) <= 0 || info["taken_at"] != "2024-07-14T18:30:05" {
		t.Fatalf("info: %v", info)
	}
	e.expect(404, "GET", base+"/images/"+id+"/info", b, nil)

	// Only the owner describes it and sets when it was taken; the order follows.
	e.expect(404, "PUT", base+"/images/"+id, b, obj{"description": "x", "taken_at": "2024-07-14T18:30:05"})
	e.expect(400, "PUT", base+"/images/"+id, a, obj{"description": "x", "taken_at": "gestern"})
	e.expect(204, "PUT", base+"/images/"+id, a, obj{"description": "  Am See  ", "taken_at": "2019-03-02T08:15:00"})
	rows := e.photoList(a, base+"/mine")
	if photoIDs(rows) != "alt.jpg,IMG_0001.JPG" || rows[1]["description"] != "Am See" || rows[1]["taken_at"] != "2019-03-02T08:15:00" {
		t.Fatalf("after: %v", rows)
	}
	_ = older
}

func TestSendPhotoToChat(t *testing.T) {
	e := newEnv(t)
	anna := e.register("a@example.de", "Anna", "F")
	fid := e.firstFamily(anna)
	ben, benID := e.addMember(fid, anna, "b@example.de")
	base := "/api/families/" + fid
	direct := e.expect(201, "POST", base+"/chats", anna, obj{"kind": "direct", "user_id": benID})["id"].(string)
	_, out := e.uploadTo(anna, base+"/photos/mine", "strand.jpg", photoJPEG(t, 40, 30, "", 0))
	photo := out["id"].(string)

	// Only a photo one sees: Ben's own photos are not Anna's.
	e.expect(404, "POST", base+"/chats/"+direct+"/photos", ben, obj{"photo_id": photo})
	sent := e.expect(201, "POST", base+"/chats/"+direct+"/photos", anna, obj{"photo_id": photo})
	msg := messageByID(t, e, ben, base, direct, sent["id"].(string))
	files := msg["attachments"].([]any)
	if len(files) != 1 || files[0].(obj)["kind"] != "photo" || files[0].(obj)["name"] != "strand.jpg" || files[0].(obj)["id"] == photo {
		t.Fatalf("sent: %v", msg)
	}
	// A copy: it stays when the photo goes.
	e.expect(204, "DELETE", base+"/photos/mine/"+photo, anna, nil)
	if status, _ := e.getRaw(base+"/chats/"+direct+"/attachments/"+sent["file_id"].(string), ben); status != 200 {
		t.Fatalf("copy gone: %d", status)
	}

	// A picture of a chat goes on as well, a document does not.
	group := e.expect(201, "POST", base+"/chats", anna, obj{"kind": "group", "name": "Alle", "assignees_all": true})["id"].(string)
	again := e.expect(201, "POST", base+"/chats/"+group+"/photos", ben, obj{"chat_id": direct, "file_id": sent["file_id"]})
	if again["file_id"] == sent["file_id"] {
		t.Fatalf("not a copy: %v", again)
	}
	_, doc := e.uploadTo(anna, base+"/chats/"+direct+"/attachments", "liste.txt", []byte("Badehose"))
	e.expect(404, "POST", base+"/chats/"+group+"/photos", anna, obj{"chat_id": direct, "file_id": doc["file_id"]})
	e.expect(404, "POST", base+"/chats/"+group+"/photos", anna, obj{"chat_id": group, "file_id": sent["file_id"]})

	// From another circle of the user, into a chat of this one.
	second := e.expect(201, "POST", "/api/families", anna, obj{"name": "Verein", "type": "friends"})["id"].(string)
	_, out = e.uploadTo(anna, "/api/families/"+second+"/photos/mine", "verein.jpg", photoJPEG(t, 40, 30, "", 0))
	other := out["id"].(string)
	e.expect(404, "POST", base+"/chats/"+direct+"/photos", anna, obj{"photo_id": other})
	e.expect(201, "POST", base+"/chats/"+direct+"/photos", anna, obj{"photo_id": other, "family_id": second})
	// Ben is not in that circle.
	e.expect(404, "POST", base+"/chats/"+direct+"/photos", ben, obj{"photo_id": other, "family_id": second})
}

func TestPhotoOriginalIsKeptSmaller(t *testing.T) {
	e := newEnv(t)
	token := e.activatedAdmin()
	fid := e.firstFamily(token)
	base := "/api/families/" + fid + "/photos"
	upload := func(name string, data []byte) (string, obj) {
		t.Helper()
		_, out := e.uploadTo(token, base+"/mine", name, data)
		return out["id"].(string), out
	}
	// On by default; here switched off.
	var settings []obj
	if err := e.getJSON("/api/admin/settings", token, &settings); err != nil || len(settings) != 1 || settings[0]["value"] != true {
		t.Fatalf("settings %v %v", settings, err)
	}
	e.expect(204, "PUT", "/api/admin/settings/"+settingKeepOriginal, token, obj{"value": false})

	// Too large: kept with 3840 pixels at the long side, as stored and with its EXIF,
	// which says how to turn it and when it was taken.
	large := photoJPEG(t, 5000, 1000, "2024:07:14 18:30:05", 6)
	id, out := upload("gross.jpg", large)
	if out["width"] != 768.0 || out["height"] != 3840.0 {
		t.Fatalf("size %v x %v", out["width"], out["height"])
	}
	status, body, _ := e.getImage(token, base+"/images/"+id)
	config, _, err := image.DecodeConfig(bytes.NewReader(body))
	if status != 200 || err != nil || config.Width != 3840 || config.Height != 768 {
		t.Fatalf("download: %d %v %v", status, config, err)
	}
	if info := readExif(body); info.orientation != 6 || info.takenAt.Format("2006-01-02T15:04:05") != "2024-07-14T18:30:05" {
		t.Fatalf("exif %+v", info)
	}
	var size int
	if err := e.server.db.QueryRow(`SELECT size FROM files WHERE id = ?`, id).Scan(&size); err != nil || size != len(body) {
		t.Fatalf("size %d, want %d (%v)", size, len(body), err)
	}

	// Small enough: as it came.
	small := photoJPEG(t, 2000, 1000, "", 0)
	id, _ = upload("klein.jpg", small)
	if _, body, _ := e.getImage(token, base+"/images/"+id); !bytes.Equal(body, small) {
		t.Fatal("small one changed")
	}

	// Other formats become a JPEG when made smaller.
	var pngData bytes.Buffer
	if err := png.Encode(&pngData, image.NewRGBA(image.Rect(0, 0, 4000, 100))); err != nil {
		t.Fatal(err)
	}
	id, _ = upload("breit.png", pngData.Bytes())
	var name, mime string
	if err := e.server.db.QueryRow(`SELECT name, mime FROM files WHERE id = ?`, id).Scan(&name, &mime); err != nil || name != "breit.jpg" || mime != "image/jpeg" {
		t.Fatalf("png: %q %q %v", name, mime, err)
	}

	// With the setting on, the original stays.
	other := e.register("b@example.de", "B", "B")
	e.expect(403, "PUT", "/api/admin/settings/"+settingKeepOriginal, other, obj{"value": true})
	e.expect(404, "PUT", "/api/admin/settings/gibtsnicht", token, obj{"value": true})
	e.expect(400, "PUT", "/api/admin/settings/"+settingKeepOriginal, token, obj{})
	e.expect(204, "PUT", "/api/admin/settings/"+settingKeepOriginal, token, obj{"value": true})
	if err := e.getJSON("/api/admin/settings", token, &settings); err != nil || settings[0]["value"] != true || settings[0]["section"] != "Fotos" {
		t.Fatalf("settings %v %v", settings, err)
	}
	id, out = upload("gross.jpg", large)
	if _, body, _ := e.getImage(token, base+"/images/"+id); !bytes.Equal(body, large) || out["width"] != 1000.0 {
		t.Fatalf("original changed, %v", out)
	}
}

func TestChatPictureVersions(t *testing.T) {
	e := newEnv(t)
	photoViewJobPause = 0
	anna := e.register("a@example.de", "Anna", "F")
	fid := e.firstFamily(anna)
	ben, benID := e.addMember(fid, anna, "b@example.de")
	base := "/api/families/" + fid
	chat := e.expect(201, "POST", base+"/chats", anna, obj{"kind": "direct", "user_id": benID})["id"].(string)
	attachments := base + "/chats/" + chat + "/attachments/"
	size := func(token, path string) (int, int) {
		t.Helper()
		status, body, _ := e.getImage(token, path)
		config, _, err := image.DecodeConfig(bytes.NewReader(body))
		if status != 200 || err != nil {
			t.Fatalf("%s: %d %v", path, status, err)
		}
		return config.Width, config.Height
	}

	// Made on upload: small for the message, as large as a screen, and the picture
	// itself for downloading.
	picture := photoJPEG(t, 3000, 1000, "", 0)
	_, out := e.uploadTo(anna, base+"/chats/"+chat+"/attachments", "strand.jpg", picture)
	id := out["file_id"].(string)
	if w, h := size(ben, attachments+id+"/thumb"); w != 1200 || h != 400 {
		t.Fatalf("thumb %dx%d", w, h)
	}
	if w, h := size(ben, attachments+id+"/display"); w != 1600 || h != 533 {
		t.Fatalf("display %dx%d", w, h)
	}
	if _, body, _ := e.getImage(ben, attachments+id); !bytes.Equal(body, picture) {
		t.Fatal("original changed")
	}
	cleo, _ := e.addMember(fid, anna, "c@example.de")
	if status, _, _ := e.getImage(cleo, attachments+id+"/thumb"); status != 404 {
		t.Fatalf("cleo: %d", status)
	}

	// From before: the job makes them, or the queue once someone asks.
	key := e.files.keyOf(id)
	forget := func() {
		t.Helper()
		for _, k := range []string{photoThumbKey(key), photoViewKey(key)} {
			if err := e.server.files.Delete(context.Background(), k); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := e.server.db.Exec(`UPDATE files SET view_ready = 0 WHERE id = ?`, id); err != nil {
			t.Fatal(err)
		}
	}
	forget()
	if err := e.server.makeMissingPhotoViews(t.Context(), &jobProgress{}); err != nil {
		t.Fatal(err)
	}
	if w, _ := size(ben, attachments+id+"/thumb"); w != 1200 {
		t.Fatalf("thumb %d", w)
	}
	forget()
	if status, body, _ := e.getImage(ben, attachments+id+"/display"); status != 202 || len(body) != 0 {
		t.Fatalf("pending: %d", status)
	}
	e.server.makeRequestedViews(t.Context())
	if w, _ := size(ben, attachments+id+"/display"); w != 1600 {
		t.Fatalf("display %d", w)
	}

	// A photo of Fotos sent into the chat brings its versions along.
	_, out = e.uploadTo(anna, base+"/photos/mine", "berg.jpg", photoJPEG(t, 1000, 2000, "", 0))
	sent := e.expect(201, "POST", base+"/chats/"+chat+"/photos", anna, obj{"photo_id": out["id"]})["file_id"].(string)
	if w, h := size(ben, attachments+sent+"/thumb"); w != 400 || h != 800 {
		t.Fatalf("sent thumb %dx%d", w, h)
	}
	if w, h := size(ben, attachments+sent+"/display"); w != 800 || h != 1600 {
		t.Fatalf("sent display %dx%d", w, h)
	}

	// What cannot be read is shown as it is.
	_, out = e.uploadTo(anna, base+"/chats/"+chat+"/attachments", "kaputt.png", pngHeader)
	broken := out["file_id"].(string)
	if status, body, _ := e.getImage(ben, attachments+broken+"/thumb"); status != 200 || !bytes.Equal(body, pngHeader) {
		t.Fatalf("broken: %d %q", status, body)
	}
	// Documents have no versions.
	_, out = e.uploadTo(anna, base+"/chats/"+chat+"/attachments", "liste.txt", []byte("Liste"))
	if status, _, _ := e.getImage(ben, attachments+out["file_id"].(string)+"/thumb"); status != 404 {
		t.Fatalf("document: %d", status)
	}

	// Taken back, the versions go too.
	e.expect(204, "DELETE", base+"/chats/"+chat+"/messages/"+out["id"].(string), anna, nil)
	var message string
	if err := e.server.db.QueryRow(`SELECT chat_message_id FROM files WHERE id = ?`, id).Scan(&message); err != nil {
		t.Fatal(err)
	}
	e.expect(204, "DELETE", base+"/chats/"+chat+"/messages/"+message, anna, nil)
	if e.stored(photoThumbKey(key)) || e.stored(photoViewKey(key)) {
		t.Fatal("versions left behind")
	}
}

func TestAlbumForTheCreatorOnly(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, _ := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos/albums"
	id := e.expect(201, "POST", base, a, obj{"name": "Privat", "assignees_all": false, "assignee_ids": []string{}})["id"].(string)
	if mine := e.photoList(a, base); len(mine) != 1 || mine[0]["id"] != id || mine[0]["can_write"] != true {
		t.Fatalf("a: %v", mine)
	}
	if theirs := e.photoList(b, base); len(theirs) != 0 {
		t.Fatalf("b: %v", theirs)
	}
	e.expect(404, "GET", base+"/"+id+"/photos", b, nil)
}
