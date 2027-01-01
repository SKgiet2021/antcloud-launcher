package main

import "testing"

func TestPCFieldSameControlEveryKind(t *testing.T) {
	cases := []struct {
		raw     RawControl
		kind    string
		macWord string
	}{
		{RawControl{Type: uiaButton}, "button", "button"},
		{RawControl{Type: uiaButton, Toggle: true}, "switch", "switch"},
		{RawControl{Type: uiaCheckBox}, "checkbox", "checkbox"},
		{RawControl{Type: uiaRadioButton}, "radio", "radiobutton"},
		{RawControl{Type: uiaSlider}, "slider", "slider"},
		{RawControl{Type: uiaTabItem}, "tab", "tabitem"},
		{RawControl{Type: uiaMenuItem}, "menu item", "menuitem"},
		{RawControl{Type: uiaListItem}, "list item", "listitem"},
		{RawControl{Type: uiaTreeItem}, "tree item", "treeitem"},
		{RawControl{Type: uiaHyperlink}, "link", "hyperlink"},
		{RawControl{Type: uiaEdit}, "edit", "edit"},
		{RawControl{Type: uiaComboBox}, "combo box", "combobox"},
		{RawControl{Type: uiaSplitButton}, "split button", "splitbutton"},
		{RawControl{Type: uiaButton, Password: true}, "password", "password"},
	}
	for _, c := range cases {
		kind, ok := pcControlKind(c.raw)
		if !ok || kind != c.kind {
			t.Fatalf("pcControlKind(%+v) = %q, %v, want %q", c.raw, kind, ok, c.kind)
		}
		if !pcFieldSameControl(c.raw, "", c.macWord) {
			t.Errorf("kind %q refused the Mac word %q", c.kind, c.macWord)
		}
		if !pcFieldSameControl(c.raw, "", c.kind) {
			t.Errorf("kind %q refused its own word", c.kind)
		}
		if pcKindWord(c.kind) != pcKindWord(c.macWord) {
			t.Errorf("kind %q and Mac word %q are not the same word", c.kind, c.macWord)
		}
		for _, other := range cases {
			if other.kind == c.kind {
				continue
			}
			if pcFieldSameControl(c.raw, "", other.macWord) {
				t.Errorf("kind %q accepted the word %q of kind %q", c.kind, other.macWord, other.kind)
			}
			if pcFieldSameControl(c.raw, "", other.kind) {
				t.Errorf("kind %q accepted the word %q of kind %q", c.kind, other.kind, other.kind)
			}
		}
	}
	// A control of a kind that is not listed is refused when a kind is asked.
	unknown := RawControl{Type: 50006, Name: "Picture"}
	if kind, ok := pcControlKind(unknown); ok || kind != "" {
		t.Fatalf("unknown control has kind %q, %v", kind, ok)
	}
	if pcFieldSameControl(unknown, "", "button") {
		t.Error("unknown control accepted button")
	}
}

func TestPCFieldSameControlSynonymWords(t *testing.T) {
	pairs := [][2]string{
		{"link", "hyperlink"},
		{"tab", "tabitem"},
		{"radio", "radiobutton"},
		{"list item", "listitem"},
		{"tree item", "treeitem"},
		{"combo box", "combobox"},
		{"split button", "splitbutton"},
		{"menu item", "menuitem"},
	}
	for _, p := range pairs {
		if pcKindWord(p[0]) != pcKindWord(p[1]) || pcKindWord(p[0]) == "" {
			t.Errorf("%q and %q are not the same kind", p[0], p[1])
		}
	}
	for _, c := range []struct{ word, want string }{
		{"radio button", "radio"},
		{"RadioButton", "radio"},
		{"tab item", "tab"},
		{"list  item", "listitem"},
		{"combo  box", "combobox"},
		{"split  button", "splitbutton"},
		{"menu  item", "menuitem"},
		{"tree  item", "treeitem"},
	} {
		if got := pcKindWord(c.word); got != c.want {
			t.Errorf("%q compares as %q, want %q", c.word, got, c.want)
		}
	}
	if pcKindWord("button") == pcKindWord("link") || pcKindWord("button") == pcKindWord("hyperlink") {
		t.Error("button and link compare equal")
	}
	if pcKindWord("tab") == pcKindWord("button") || pcKindWord("tabitem") == pcKindWord("button") {
		t.Error("tab and button compare equal")
	}
}
