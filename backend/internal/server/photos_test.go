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
	"io"
	"net/http"
	"testing"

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

func TestPhotoViewSide(t *testing.T) {
	for screen, want := range map[int]int{0: 1280, 800: 1280, 1280: 1280, 1281: 1920, 2400: 2560, 9000: 3840} {
		if got := photoViewSide(screen); got != want {
			t.Errorf("%d: %d, want %d", screen, got, want)
		}
	}
}

func TestPhotoViewForTheScreen(t *testing.T) {
	e := newEnv(t)
	a := e.register("a@example.de", "A", "F")
	fid := e.firstFamily(a)
	b, _ := e.addMember(fid, a, "b@example.de")
	base := "/api/families/" + fid + "/photos"
	_, out := e.uploadTo(a, base+"/mine", "weit.jpg", photoJPEG(t, 3000, 1000, "2024:07:14 18:30:05", 6))
	id := out["id"].(string)

	get := func(token, path string) (int, []byte, http.Header) {
		t.Helper()
		req, _ := http.NewRequest("GET", e.srv.URL+path, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		body, _ := io.ReadAll(res.Body)
		return res.StatusCode, body, res.Header
	}
	if status, _, _ := get(b, base+"/images/"+id+"/view?size=1000"); status != 404 {
		t.Fatalf("b: %d", status)
	}
	// Made once for screens up to 1280 pixels, upright and not larger, then kept.
	for range 2 {
		status, body, header := get(a, base+"/images/"+id+"/view?size=1000")
		if status != 200 || header.Get("Cache-Control") != photoCaching {
			t.Fatalf("view: %d %v", status, header)
		}
		config, _, err := image.DecodeConfig(bytes.NewReader(body))
		if err != nil || config.Width != 426 || config.Height != 1280 {
			t.Fatalf("view %v %v", config, err)
		}
	}
	viewKey := photoViewKey(e.files.keyOf(id), 1280)
	if f, _, err := e.server.files.Get(context.Background(), viewKey); err != nil {
		t.Fatalf("not kept: %v", err)
	} else {
		f.Close()
	}
	e.expect(204, "DELETE", base+"/mine/"+id, a, nil)
	if _, _, err := e.server.files.Get(context.Background(), viewKey); !errors.Is(err, storage.ErrNotFound) {
		t.Fatalf("view left behind: %v", err)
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
