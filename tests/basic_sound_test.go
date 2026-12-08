package clementina

import "testing"

// TestBasicTrackNumberRange checks TRACK's music numbers are range-checked
// before they wrap: they used to be read modulo 256, so T300 played as T44,
// O256 as O0 and L260 as L4. T0 is outside T's 1-255 too, lengths are 1-64,
// and W takes WAVEFORM bits: bits 0-2 must be clear. M takes MOD's flags and
// a source 0-3, and Y FILTER's cutoff 0-20000, resonance and mode 0-7.
func TestBasicTrackNumberRange(t *testing.T) {
	for _, tc := range []struct {
		music string
		ok    bool
	}{
		{"T255 O7 W248 V15 L64 C64", true},
		{"W0 C", true},
		{"T1 L1 C1...", true},
		{"T300 C", false},
		{"T256 C", false},
		{"T0 C", false},
		{"O256 C", false},
		{"W260 C", false},
		{"W4 C", false},
		{"W9 C", false},
		{"V16 C", false},
		{"L260 C", false},
		{"L65 C", false},
		{"L0 C", false},
		{"C65", false},
		{"C264", false},
		{"R0", false},
		{"R260", false},
		{"M28 3 Y20000 255 7 C", true},
		{"M0,0 Y0,0,0 C", true},
		{"M2 C", false},
		{"M32 C", false},
		{"M4 4 C", false},
		{"Y20001 C", false},
		{"Y65536 C", false},
		{"Y500 256 C", false},
		{"Y500 0 8 C", false},
	} {
		t.Run(tc.music, func(t *testing.T) {
			c, step := bootClementinaToPrompt(t)
			vr := c.chips.mia.(videoReader)
			typeLine(c, step, "CLS")
			typeLine(c, step, `TRACK 0,"`+tc.music+`"`)
			_, bad := screenContainsRow(vr, "?ILLEGAL QUANTITY")
			if bad == tc.ok {
				dumpScreen(t, vr)
				t.Fatalf("%q: want ok=%v", tc.music, tc.ok)
			}
		})
	}
}

// TestBasicTrackMML checks TRACK's MML timing and volume: T is quarter notes a
// minute (120 by default), lengths are 1-64 with any number of dots, and V n
// emits SET_VOL n*17. At T130 a quarter note is 11076.92 sequencer ticks: the
// remainder carries into the next note, so three quarters end at tick 33230,
// floor(3*1440000/130), instead of drifting.
func TestBasicTrackMML(t *testing.T) {
	c, step := bootClementinaToPrompt(t)
	typeLine(c, step, `10 TRACK 0,"C"`)
	typeLine(c, step, `20 TRACK 1,"C64 C3 C4.. L12 C R8."`)
	typeLine(c, step, `30 TRACK 2,"T130 C C C"`)
	typeLine(c, step, `40 TRACK 3,"V15 V0 V8 C"`)
	typeLine(c, step, "50 GOTO 50")
	typeLine(c, step, "RUN")
	editorTickN(c, step, 3_000_000)

	dur := func(voice, offset uint32) int {
		return int(peekSeq(c, voice, offset)) | int(peekSeq(c, voice, offset+1))<<8 | int(peekSeq(c, voice, offset+2))<<16
	}
	for _, tc := range []struct {
		voice, offset uint32
		want          int
		what          string
	}{
		{0, 3, 12000, "a quarter note at the default T120"},
		{1, 3, 750, "C64"},
		{1, 9, 16000, "C3, a third of a whole note"},
		{1, 15, 21000, "C4.., a quarter and two dots"},
		{1, 21, 4000, "L12 C"},
		{1, 25, 9000, "R8., a dotted eighth rest"},
		{2, 3, 11076, "the first T130 quarter"},
		{2, 9, 11077, "the second, with the first's remainder"},
		{2, 15, 11077, "the third, ending at tick 33230"},
	} {
		if got := dur(tc.voice, tc.offset); got != tc.want {
			t.Errorf("%s: want %d ticks, got %d", tc.what, tc.want, got)
		}
	}
	require_eq(t, 0x02, peekSeq(c, 1, 24), "REST after the notes")
	for i, want := range []int{0x06, 255, 0x06, 0, 0x06, 136, 0x01} {
		require_eq(t, want, peekSeq(c, 3, uint32(i)), "V15 V0 V8 as SET_VOL 255, 0 and 136, then the note")
	}
}

// TestBasicCueKeepsStatusIndexParked checks CUE leaves the voice's sequencer
// status index where PLAYING and the next CUE expect it. Selecting an index
// doesn't move it, so CUE once read two of the three bytes and left it on
// SEQ_STATUS: PLAYING then read 0 for a running track, and CUE returned 1,
// then 256, for a note index of 0.
func TestBasicCueKeepsStatusIndexParked(t *testing.T) {
	c, step := bootClementinaToPrompt(t)
	typeLine(c, step, `10 TRACK 0,"C1"`)
	typeLine(c, step, "20 BAND 0,1")
	typeLine(c, step, "30 POKE 752,PLAYING(0)")
	typeLine(c, step, "40 POKE 753,CUE(0)")
	typeLine(c, step, "50 POKE 754,PLAYING(0)")
	typeLine(c, step, "60 POKE 755,CUE(0)")
	typeLine(c, step, "70 POKE 756,CUE(0) AND 255")
	typeLine(c, step, "80 GOTO 80")
	typeLine(c, step, "RUN")
	editorTickN(c, step, 2_000_000)

	require_eq(t, 1, peek(c, 752), "PLAYING(0) after BAND")
	require_eq(t, 1, peek(c, 754), "PLAYING(0) after a CUE(0)")
	cue := peek(c, 753)
	require_eq(t, int(cue), peek(c, 755), "a second CUE(0)")
	require_eq(t, int(cue), peek(c, 756), "a third CUE(0)")
}

// TestBasicTrackModAndFilter checks M and Y compile to SET_MOD and SET_FILTER.
// M's left-out source is the voice before the track's; Y's left-out
// resonance and mode are the last Y's, and 0 and low-pass before any.
func TestBasicTrackModAndFilter(t *testing.T) {
	c, step := bootClementinaToPrompt(t)
	typeLine(c, step, `10 TRACK 2,"M20 Y500,150 C Y2000 M4,0 Y300 0 4 D M0"`)
	typeLine(c, step, `20 TRACK 0,"M8 Y1000"`)
	typeLine(c, step, "30 GOTO 30")
	typeLine(c, step, "RUN")
	editorTickN(c, step, 3_000_000)

	for _, tc := range []struct {
		voice, offset uint32
		want          []int
		what          string
	}{
		{2, 0, []int{0x0A, 20, 1}, "M20: SYNC and the filter, from voice 1"},
		{2, 3, []int{0x0B, 0xF4, 0x01, 150, 1}, "Y500,150: low-pass"},
		{2, 8, []int{0x01}, "the C"},
		{2, 14, []int{0x0B, 0xD0, 0x07, 150, 1}, "Y2000 keeps resonance and mode"},
		{2, 19, []int{0x0A, 4, 0}, "M4,0"},
		{2, 22, []int{0x0B, 0x2C, 0x01, 0, 4}, "Y300 0 4"},
		{2, 27, []int{0x01}, "the D"},
		{2, 33, []int{0x0A, 0, 1, 0x00}, "M0, then END"},
		{0, 0, []int{0x0A, 8, 3}, "M8 on voice 0: from voice 3"},
		{0, 3, []int{0x0B, 0xE8, 0x03, 0, 1, 0x00}, "Y1000 before any other Y, then END"},
	} {
		for i, want := range tc.want {
			require_eq(t, want, peekSeq(c, tc.voice, tc.offset+uint32(i)), tc.what)
		}
	}
}
