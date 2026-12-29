package main

import (
	"bytes"
	"encoding/json"
	"regexp"
	"strings"
)

// node is a JSON value that can be edited and written back: keys keep their order, and every number,
// string, boolean and null keeps its bytes. encoding/json's maps would reorder keys and round big numbers.
type node struct {
	kind    byte // '{', '[' or 0 for any other value
	members []member
	elems   []*node
	raw     json.RawMessage
}

type member struct {
	key string
	val *node
}

// get is the value of key; of duplicate keys the last one counts, as for the readers of the file.
func (n *node) get(key string) *node {
	for i := len(n.members) - 1; i >= 0; i-- {
		if n.members[i].key == key {
			return n.members[i].val
		}
	}
	return nil
}

func (n *node) set(key string, val *node) *node {
	n.members = append(n.members, member{key, val})
	return val
}

// text is the value when it is a string.
func (n *node) text() (string, bool) {
	var s string
	if n == nil || n.kind != 0 || len(n.raw) == 0 || n.raw[0] != '"' {
		return "", false
	}
	return s, json.Unmarshal(n.raw, &s) == nil
}

func stringNode(s string) *node { return &node{raw: encodeString(s)} }

// encodeString leaves &, < and > as they are.
func encodeString(s string) []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.Encode(s)
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
}

func parseJSON(data []byte) (*node, error) {
	var raw json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, err
	}
	return parseNode(raw)
}

// parseNode reads a value that is known to be valid JSON.
func parseNode(raw json.RawMessage) (*node, error) {
	raw = bytes.TrimSpace(raw)
	if raw[0] != '{' && raw[0] != '[' {
		return &node{raw: raw}, nil
	}
	n := &node{kind: raw[0]}
	dec := json.NewDecoder(bytes.NewReader(raw))
	if _, err := dec.Token(); err != nil {
		return nil, err
	}
	for dec.More() {
		var key json.Token
		var val json.RawMessage
		var err error
		if n.kind == '{' {
			if key, err = dec.Token(); err != nil {
				return nil, err
			}
		}
		if err := dec.Decode(&val); err != nil {
			return nil, err
		}
		child, err := parseNode(val)
		if err != nil {
			return nil, err
		}
		if n.kind == '{' {
			n.members = append(n.members, member{key.(string), child})
		} else {
			n.elems = append(n.elems, child)
		}
	}
	return n, nil
}

var firstIndent = regexp.MustCompile(`\n([ \t]+)\S`)

// formatJSON writes doc in the style of original: its indent (two spaces when it has none) and its
// final newline. A nil original is a new file.
func formatJSON(doc *node, original []byte) []byte {
	indent := "  "
	if m := firstIndent.FindSubmatch(original); m != nil {
		indent = string(m[1])
	}
	var buf bytes.Buffer
	writeNode(&buf, doc, jsonStyle{indent: indent})
	if original == nil || bytes.HasSuffix(original, []byte("\n")) {
		buf.WriteByte('\n')
	}
	return buf.Bytes()
}

type jsonStyle struct {
	indent string
	depth  int
}

func writeNode(buf *bytes.Buffer, n *node, style jsonStyle) {
	if n.kind == 0 {
		buf.Write(n.raw)
		return
	}
	closing, count := byte('}'), len(n.members)
	if n.kind == '[' {
		closing, count = ']', len(n.elems)
	}
	buf.WriteByte(n.kind)
	inner := jsonStyle{style.indent, style.depth + 1}
	for i := range count {
		if i > 0 {
			buf.WriteByte(',')
		}
		buf.WriteString("\n" + strings.Repeat(inner.indent, inner.depth))
		if n.kind == '{' {
			buf.Write(encodeString(n.members[i].key))
			buf.WriteString(": ")
			writeNode(buf, n.members[i].val, inner)
		} else {
			writeNode(buf, n.elems[i], inner)
		}
	}
	if count > 0 {
		buf.WriteString("\n" + strings.Repeat(style.indent, style.depth))
	}
	buf.WriteByte(closing)
}
