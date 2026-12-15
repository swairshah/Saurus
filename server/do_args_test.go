package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestDoArgumentSources(t *testing.T) {
	file := filepath.Join(t.TempDir(), "input.json")
	const json = `{"name":42}`
	if err := os.WriteFile(file, []byte(json), 0600); err != nil {
		t.Fatal(err)
	}
	schema := M{"properties": M{"name": M{"type": "string"}}}
	for _, input := range []string{json, "@" + file, "-"} {
		args, err := readDoArguments(nil, map[string]string{"--args": input}, strings.NewReader(json))
		if err != nil {
			t.Fatal(err)
		}
		values, err := args.resolve(schema)
		if err != nil || values["name"] != float64(42) {
			t.Fatal(values, err)
		}
	}
	for _, input := range []string{"", "[]", "null", "12", "invalid"} {
		if _, err := readDoArguments(nil, map[string]string{"--args": input}, nil); err == nil {
			t.Errorf("accepted %q", input)
		}
	}
	if _, err := readDoArguments([]string{"key=1"}, map[string]string{"--args": "-"}, nil); err == nil {
		t.Fatal("mixed sources")
	}
}

func TestDoArgumentTypes(t *testing.T) {
	schema := M{"properties": M{"name": M{"type": "string"}, "a": M{"type": "array"}, "n": M{"type": "integer"}, "f": M{"type": "boolean"}, "v": M{}}, "required": []any{"name"}}
	args := doArguments{pairs: []string{"name=42", "n=1.5", "f=YES", "a=[1,2]", "v=a=b"}}
	for _, test := range []struct {
		schema M
		want   string
	}{
		{nil, `{"a":[1,2],"f":"YES","n":1.5,"name":42,"v":"a=b"}`},
		{schema, `{"a":[1,2],"f":true,"n":1.5,"name":"42","v":"a=b"}`},
	} {
		values, err := args.resolve(test.schema)
		if err != nil || string(encoded(values)) != test.want {
			t.Fatal(values, err)
		}
	}
	for _, pairs := range [][]string{{"abc"}, {"=x"}, {"name=null", "name=duplicate"}, {"n=01"}, {"f=on"}, {"a=true"}, {"x=b"}} {
		if _, err := (doArguments{pairs: pairs}).resolve(schema); err == nil {
			t.Errorf("accepted %v", pairs)
		}
	}
	if names := argumentNames(schema); names != "name, a?, f?, n?, v?" {
		t.Fatal(names)
	}
}
