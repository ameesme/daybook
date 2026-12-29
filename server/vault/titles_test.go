package vault

import "testing"

func TestTitles(t *testing.T) {
	for text, want := range map[string]string{
		"# Lieve mams\n\nhoi":                          "Lieve mams",
		"\n\n- [ ] **gifts** for _december_\n":         "gifts for december",
		"---\ntitle: no\n---\n> a [link](https://x.y)": "a link",
		"```js\nlet snake_case = 1":                    "let snake_case = 1",
		"---\n***\n":                                   "",
		"":                                             "",
	} {
		if got := Title(text); got != want {
			t.Errorf("%q: got %q, want %q", text, got, want)
		}
	}
	v := open(t, t.TempDir())
	r := put(t, v, "book/a.md", "", "# one\n")
	put(t, v, "book/plan.json", "", "{}\n")
	put(t, v, "daily/2026/2026-12-26/note.md", "", "a day\n")
	if got := v.Titles(); len(got) != 1 || got["book/a.md"] != "one" {
		t.Fatal(got)
	}
	put(t, v, "book/a.md", r.Hash, "# two\n")
	if got := v.Titles(); got["book/a.md"] != "two" {
		t.Fatal("a changed note keeps its old title", got)
	}
}
