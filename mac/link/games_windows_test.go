package main

import (
	"bytes"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestIconsOfRealPrograms(t *testing.T) {
	data, err := fileIcon(filepath.Join(os.Getenv("WINDIR"), "explorer.exe"))
	if err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil || img.Bounds().Dx() < 32 {
		t.Fatal(img.Bounds(), err)
	}
	clear, solid := 0, 0
	for y := range img.Bounds().Dy() {
		for x := range img.Bounds().Dx() {
			if _, _, _, a := img.At(x, y).RGBA(); a == 0 {
				clear++
			} else {
				solid++
			}
		}
	}
	if clear == 0 || solid == 0 {
		t.Fatalf("%d clear and %d solid pixels", clear, solid)
	}
	if _, err := fileIcon(`C:\does\not\exist.exe`); err == nil {
		t.Fatal("no error for a missing file")
	}
}

// Prints what this PC would offer: go test -v -run ThisPC .
func TestListOfThisPC(t *testing.T) {
	for _, g := range (&Library{Find: findGames}).scan() {
		size := 0
		if g.picture != nil {
			data, _, err := g.picture()
			size = len(data)
			if err != nil {
				t.Errorf("%s: %v", g.Name, err)
			}
		}
		t.Logf("%-9s %-5s %6d bytes  %s", g.Source, g.Shape, size, g.Name)
	}
}
