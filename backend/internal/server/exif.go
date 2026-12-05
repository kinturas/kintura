package server

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/jpeg"
	"strings"
	"time"

	"golang.org/x/image/draw"
)

// exifInfo is what a photo says about itself: when it was taken, as the camera's clock
// showed it, and how to turn it to stand upright (1 to 8, as in EXIF; 1 is as stored).
type exifInfo struct {
	takenAt     time.Time
	orientation int

	// What the camera tells besides, for the photo's details; empty or 0 where it is silent.
	make, model, lens string
	fNumber           float64 // f/1.8
	exposure          float64 // seconds
	iso               int
	focalLength       float64 // mm
	focal35           int     // mm, as on 35 mm film
	hasGPS            bool
	latitude          float64
	longitude         float64
	altitude          float64 // m above sea level
	hasAltitude       bool
}

// readExif looks for the EXIF block of a JPEG. Other formats and photos without it give
// nothing, and so does anything broken: it never fails.
func readExif(data []byte) (info exifInfo) {
	info.orientation = 1
	defer func() {
		// A broken block of a camera is no reason to refuse the photo.
		if recover() != nil {
			info = exifInfo{orientation: 1}
		}
	}()
	if len(data) < 4 || data[0] != 0xFF || data[1] != 0xD8 {
		return info
	}
	for pos := 2; pos+4 <= len(data); {
		if data[pos] != 0xFF {
			return info
		}
		marker := data[pos+1]
		if marker == 0xD8 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01 {
			pos += 2
			continue
		}
		// The image data starts; EXIF comes before it.
		if marker == 0xDA || marker == 0xD9 {
			return info
		}
		length := int(binary.BigEndian.Uint16(data[pos+2:]))
		if length < 2 || pos+2+length > len(data) {
			return info
		}
		segment := data[pos+4 : pos+2+length]
		if marker == 0xE1 && bytes.HasPrefix(segment, []byte("Exif\x00\x00")) {
			return parseTIFF(segment[6:])
		}
		pos += 2 + length
	}
	return info
}

const (
	tagMake             = 0x010F
	tagModel            = 0x0110
	tagOrientation      = 0x0112
	tagDateTime         = 0x0132
	tagExposureTime     = 0x829A
	tagFNumber          = 0x829D
	tagExifIFD          = 0x8769
	tagISO              = 0x8827
	tagGPSIFD           = 0x8825
	tagDateTimeOriginal = 0x9003
	tagFocalLength      = 0x920A
	tagFocal35          = 0xA405
	tagLensModel        = 0xA434

	gpsLatitudeRef  = 1
	gpsLatitude     = 2
	gpsLongitudeRef = 3
	gpsLongitude    = 4
	gpsAltitudeRef  = 5
	gpsAltitude     = 6
)

func parseTIFF(tiff []byte) exifInfo {
	info := exifInfo{orientation: 1}
	if len(tiff) < 8 {
		return info
	}
	var order binary.ByteOrder
	switch string(tiff[:2]) {
	case "II":
		order = binary.LittleEndian
	case "MM":
		order = binary.BigEndian
	default:
		return info
	}
	if order.Uint16(tiff[2:]) != 42 {
		return info
	}
	// entries calls fn with tag, type, count and the 4 bytes of value or offset.
	entries := func(offset uint32, fn func(tag, typ uint16, count uint32, value []byte)) {
		if int(offset)+2 > len(tiff) {
			return
		}
		n := int(order.Uint16(tiff[offset:]))
		for i := range n {
			at := int(offset) + 2 + i*12
			if at+12 > len(tiff) {
				return
			}
			fn(order.Uint16(tiff[at:]), order.Uint16(tiff[at+2:]), order.Uint32(tiff[at+4:]), tiff[at+8:at+12])
		}
	}
	date := func(count uint32, value []byte) time.Time {
		offset := order.Uint32(value)
		if count < 19 || int(offset)+19 > len(tiff) {
			return time.Time{}
		}
		t, err := time.Parse("2006:01:02 15:04:05", string(tiff[offset:offset+19]))
		if err != nil || t.Year() < 1900 {
			return time.Time{}
		}
		return t
	}
	// text reads an ASCII value, held in place when it fits into 4 bytes.
	text := func(count uint32, value []byte) string {
		raw := value
		if count > 4 {
			offset := order.Uint32(value)
			if int(offset)+int(count) > len(tiff) {
				return ""
			}
			raw = tiff[offset : offset+count]
		} else if int(count) <= len(value) {
			raw = value[:count]
		}
		return strings.TrimSpace(strings.TrimRight(string(raw), "\x00"))
	}
	// rationals reads n unsigned fractions; nil if they are not there.
	rationals := func(typ uint16, count uint32, value []byte, n int) []float64 {
		if (typ != 5 && typ != 10) || int(count) < n {
			return nil
		}
		offset := int(order.Uint32(value))
		if offset+8*n > len(tiff) {
			return nil
		}
		out := make([]float64, n)
		for i := range n {
			num, den := order.Uint32(tiff[offset+8*i:]), order.Uint32(tiff[offset+8*i+4:])
			if den == 0 {
				return nil
			}
			if typ == 10 {
				out[i] = float64(int32(num)) / float64(int32(den))
			} else {
				out[i] = float64(num) / float64(den)
			}
		}
		return out
	}
	short := func(typ uint16, value []byte) int {
		switch typ {
		case 3:
			return int(order.Uint16(value))
		case 4:
			return int(order.Uint32(value))
		}
		return 0
	}
	var exifIFD, gpsIFD uint32
	var changed time.Time
	entries(order.Uint32(tiff[4:]), func(tag, typ uint16, count uint32, value []byte) {
		switch tag {
		case tagMake:
			info.make = text(count, value)
		case tagModel:
			info.model = text(count, value)
		case tagGPSIFD:
			gpsIFD = order.Uint32(value)
		case tagOrientation:
			if typ == 3 {
				if o := int(order.Uint16(value)); o >= 1 && o <= 8 {
					info.orientation = o
				}
			}
		case tagDateTime:
			changed = date(count, value)
		case tagExifIFD:
			exifIFD = order.Uint32(value)
		}
	})
	if exifIFD != 0 {
		entries(exifIFD, func(tag, typ uint16, count uint32, value []byte) {
			switch tag {
			case tagDateTimeOriginal:
				info.takenAt = date(count, value)
			case tagExposureTime:
				if v := rationals(typ, count, value, 1); v != nil {
					info.exposure = v[0]
				}
			case tagFNumber:
				if v := rationals(typ, count, value, 1); v != nil {
					info.fNumber = v[0]
				}
			case tagFocalLength:
				if v := rationals(typ, count, value, 1); v != nil {
					info.focalLength = v[0]
				}
			case tagISO:
				info.iso = short(typ, value)
			case tagFocal35:
				info.focal35 = short(typ, value)
			case tagLensModel:
				info.lens = text(count, value)
			}
		})
	}
	if gpsIFD != 0 {
		var latRef, lonRef string
		var lat, lon []float64
		altRef := 0
		entries(gpsIFD, func(tag, typ uint16, count uint32, value []byte) {
			switch tag {
			case gpsLatitudeRef:
				latRef = text(count, value)
			case gpsLongitudeRef:
				lonRef = text(count, value)
			case gpsLatitude:
				lat = rationals(typ, count, value, 3)
			case gpsLongitude:
				lon = rationals(typ, count, value, 3)
			case gpsAltitudeRef:
				altRef = int(value[0])
			case gpsAltitude:
				if v := rationals(typ, count, value, 1); v != nil {
					info.altitude, info.hasAltitude = v[0], true
				}
			}
		})
		if info.hasAltitude && altRef == 1 {
			info.altitude = -info.altitude
		}
		if lat != nil && lon != nil {
			info.latitude = lat[0] + lat[1]/60 + lat[2]/3600
			info.longitude = lon[0] + lon[1]/60 + lon[2]/3600
			if latRef == "S" {
				info.latitude = -info.latitude
			}
			if lonRef == "W" {
				info.longitude = -info.longitude
			}
			// Cameras without a fix write zeros.
			info.hasGPS = (info.latitude != 0 || info.longitude != 0) &&
				info.latitude >= -90 && info.latitude <= 90 && info.longitude >= -180 && info.longitude <= 180
		}
	}
	if info.takenAt.IsZero() {
		info.takenAt = changed
	}
	return info
}

const (
	// Larger photos take too much memory to decode; phones make up to about 50 MP.
	maxPhotoPixels = 64_000_000
	// The thumbnail's short side, enough for a tile in a grid on a sharp screen.
	photoThumbSide = 400
)

// photoThumbnail makes the small JPEG for grids, upright as the photo is meant to be
// seen, and tells the photo's size the same way round.
func photoThumbnail(data []byte, orientation int) (thumb []byte, width, height int, err error) {
	return scalePhoto(data, orientation, func(w, h int) float64 { return float64(photoThumbSide) / float64(min(w, h)) },
		draw.ApproxBiLinear, 80)
}

// photoViewSides are the sizes, by the long side, in which photos are shown on a whole
// screen: a screen gets the smallest that covers it, so few versions are made and kept.
var photoViewSides = []int{1280, 1920, 2560, 3840}

// photoViewSide is the version for a screen whose long side has the given pixels.
func photoViewSide(screen int) int {
	for _, side := range photoViewSides {
		if screen <= side {
			return side
		}
	}
	return photoViewSides[len(photoViewSides)-1]
}

// photoView makes the JPEG to show a photo on a screen, upright, its long side at most
// side; a smaller photo keeps its size.
func photoView(data []byte, orientation, side int) ([]byte, error) {
	view, _, _, err := scalePhoto(data, orientation, func(w, h int) float64 { return float64(side) / float64(max(w, h)) },
		draw.BiLinear, 85)
	return view, err
}

// scalePhoto decodes a photo, shrinks it by what scale says for its stored size (never
// enlarging) and turns it upright as a JPEG; it tells the photo's own size upright.
func scalePhoto(data []byte, orientation int, scale func(w, h int) float64, scaler draw.Scaler, quality int) (out []byte, width, height int, err error) {
	config, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, 0, 0, err
	}
	if config.Width <= 0 || config.Height <= 0 || config.Width*config.Height > maxPhotoPixels {
		return nil, 0, 0, errPhotoTooLarge
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, 0, 0, err
	}
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	f := min(1, scale(w, h))
	tw, th := max(1, int(float64(w)*f)), max(1, int(float64(h)*f))
	small := image.NewRGBA(image.Rect(0, 0, tw, th))
	// White under transparent parts, as JPEG has no transparency.
	draw.Draw(small, small.Bounds(), image.White, image.Point{}, draw.Src)
	scaler.Scale(small, small.Bounds(), img, b, draw.Over, nil)
	upright := orient(small, orientation)
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, upright, &jpeg.Options{Quality: quality}); err != nil {
		return nil, 0, 0, err
	}
	if orientation >= 5 {
		w, h = h, w
	}
	return buf.Bytes(), w, h, nil
}

// orient turns and mirrors src as the EXIF orientation says.
func orient(src *image.RGBA, orientation int) *image.RGBA {
	if orientation <= 1 || orientation > 8 {
		return src
	}
	w, h := src.Bounds().Dx(), src.Bounds().Dy()
	dw, dh := w, h
	if orientation >= 5 {
		dw, dh = h, w
	}
	dst := image.NewRGBA(image.Rect(0, 0, dw, dh))
	for y := range h {
		for x := range w {
			var dx, dy int
			switch orientation {
			case 2:
				dx, dy = w-1-x, y
			case 3:
				dx, dy = w-1-x, h-1-y
			case 4:
				dx, dy = x, h-1-y
			case 5:
				dx, dy = y, x
			case 6:
				dx, dy = h-1-y, x
			case 7:
				dx, dy = h-1-y, w-1-x
			case 8:
				dx, dy = y, w-1-x
			}
			dst.SetRGBA(dx, dy, src.RGBAAt(x, y))
		}
	}
	return dst
}
