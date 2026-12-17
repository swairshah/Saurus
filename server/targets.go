package main

import (
	"cmp"
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/google/uuid"
)

// Resolve the scope once for the whole batch. A tab number is local to a
// session. An unscoped query must keep all candidates, even for tab 1.
type targetSet struct {
	kinds      []string
	rows       []target
	defaults   targetMatch
	scopeError *targetMatch
}

type targetMatch struct {
	hits   []target
	reason string
}

func (t target) id() string { return first(t.Block, t.Window, t.Session, t.Client) }

func kindNames(kinds []string) string {
	switch len(kinds) {
	case 1:
		return kinds[0]
	case 2:
		return strings.Join(kinds, " or ")
	default:
		return strings.Join(kinds[:len(kinds)-1], ", ") + ", or " + kinds[len(kinds)-1]
	}
}

// Full IDs always specify a kind. Labels take precedence over interpreting
// numeric text as an ordinal or a hexadecimal suffix as an abbreviated ID.
func matchTargets(rows []target, kinds []string, q string) targetMatch {
	q = strings.TrimSpace(q)
	prefix, raw, tagged := strings.Cut(q, ":")
	if tagged && slices.Contains([]string{"session", "window", "layer", "block", "client"}, prefix) {
		alias := prefix == "block" && !slices.Contains(kinds, "block") && slices.Contains(kinds, "session")
		if !alias && !slices.Contains(kinds, prefix) {
			if len(kinds) == 1 {
				return targetMatch{reason: fmt.Sprintf("%q is a %s ID, not a %s", q, prefix, kinds[0])}
			}
			return targetMatch{reason: fmt.Sprintf("%q is a %s ID; expected %s", q, prefix, kindNames(kinds))}
		}
		parsed, err := uuid.Parse(raw)
		if err != nil {
			return targetMatch{reason: fmt.Sprintf("%q is not a valid %s ID", q, prefix)}
		}
		key := prefix + ":" + parsed.String()
		for _, row := range rows {
			if row.id() != key {
				continue
			}
			if alias {
				for _, session := range rows {
					if session.Kind == "session" && session.Session == row.Session {
						return targetMatch{hits: []target{session}}
					}
				}
				break
			}
			return targetMatch{hits: []target{row}}
		}
		return targetMatch{}
	}
	n, _ := strconv.ParseUint(q, 10, 32)
	var labels, ordinals, ids []target
	suffix := strings.ToLower(q)
	for _, row := range rows {
		if !slices.Contains(kinds, row.Kind) {
			continue
		}
		if strings.EqualFold(row.Label, q) {
			labels = append(labels, row)
		}
		if n > 0 && row.Ordinal == int(n) {
			ordinals = append(ordinals, row)
		}
		if len(suffix) >= 4 && strings.HasSuffix(row.id(), suffix) {
			ids = append(ids, row)
		}
	}
	for _, hits := range [][]target{labels, ordinals, ids} {
		if len(hits) > 0 {
			return targetMatch{hits: hits}
		}
	}
	if len(kinds) > 1 {
		return targetMatch{reason: "no " + kindNames(kinds) + " matched"}
	}
	return targetMatch{}
}

func (s *targetSet) scope(kind, q string) *target {
	match := matchTargets(s.rows, []string{kind}, q)
	if len(match.hits) == 1 {
		return &match.hits[0]
	}
	if match.reason == "" {
		how := "not found"
		if len(match.hits) > 1 {
			how = "is ambiguous"
		}
		match.reason = fmt.Sprintf("%s %q %s", kind, q, how)
	}
	match.reason = kind + " scope: " + match.reason
	s.scopeError = &match
	return nil
}

func (d *Server) selectTargets(kinds []string, ctx, scope M) targetSet {
	set := targetSet{kinds: kinds, rows: d.targets("*", "", nil)}
	block := str(ctx, "block_id")
	session := d.session(block)
	if session == nil {
		session = d.session(str(ctx, "session_id"))
	}
	if q := strings.TrimSpace(str(scope, "session")); q != "" {
		hit := set.scope("session", q)
		if hit == nil {
			return set
		}
		session = d.session(hit.Session)
	}
	var sessions []target
	// A session selector is global even when the calling pane supplies
	// context. Only its windows and blocks are limited by that context.
	many := session == nil && len(d.Sessions) > 1
	allowBlockAlias := slices.Contains(kinds, "session") && !slices.Contains(kinds, "block")
	var ordinal int
	var name string
	rows := set.rows[:0]
	for _, row := range set.rows {
		if row.Kind == "session" {
			sessions = append(sessions, row)
			name = row.Label
		} else if session != nil && row.Session != session.ID &&
			!(row.Kind == "block" && allowBlockAlias) {
			// A block ID can name its containing session even outside the
			// caller's context. Such rows are only used for that conversion.
			continue
		}
		switch row.Kind {
		case "window":
			ordinal = row.Ordinal
			if many {
				row.Where = "in " + name
			}
		case "block":
			if row.Window == "" {
				row.Where = "detached"
				if many {
					row.Where += " in " + name
				}
			} else {
				row.Where = "window " + strconv.Itoa(ordinal)
				if many {
					row.Where += " of " + name
				}
			}
		}
		rows = append(rows, row)
	}
	set.rows = rows
	var window *Window
	if q := strings.TrimSpace(str(scope, "window")); q != "" {
		hit := set.scope("window", q)
		if hit == nil {
			return set
		}
		session = d.session(hit.Session)
		window = session.window(hit.Window)
		set.rows = slices.DeleteFunc(set.rows, func(t target) bool { return t.Window != hit.Window })
	}
	if session == nil {
		switch len(sessions) {
		case 0:
			set.defaults.reason = "no sessions"
			return set
		case 1:
			session = d.Sessions[0]
		default:
			set.defaults = targetMatch{hits: sessions, reason: "multiple sessions are available"}
			if len(kinds) != 1 || kinds[0] != "session" {
				set.defaults.reason += ". Pass -s to select one"
			}
			return set
		}
	}
	if window == nil {
		window = session.window(block)
	}
	if window == nil {
		window = session.window(session.Active)
	}
	key := session.ID
	if slices.Contains(kinds, "block") {
		if session.detached(block) != nil && str(scope, "window") == "" {
			key = block
		} else if window == nil {
			set.defaults.reason = "no windows"
			return set
		} else if window.layer(block) != nil {
			key = block
		} else {
			key = window.Focus
		}
	} else if slices.Contains(kinds, "window") {
		if window == nil {
			set.defaults.reason = "no windows"
			return set
		}
		key = window.ID
	}
	for _, row := range set.rows {
		if row.id() == key {
			set.defaults.hits = []target{row}
			break
		}
	}
	return set
}

func (s targetSet) resolve(q string) targetMatch {
	if s.scopeError != nil {
		return *s.scopeError
	}
	if strings.TrimSpace(q) == "" {
		return s.defaults
	}
	return matchTargets(s.rows, s.kinds, q)
}

func (m targetMatch) result(q string) M {
	r := M{"query": q, "status": "not_found"}
	if len(m.hits) == 1 {
		r["status"], r["target"] = "resolved", m.hits[0]
	} else if len(m.hits) > 1 {
		r["status"], r["candidates"] = "ambiguous", m.hits
	}
	if m.reason != "" {
		r["reason"] = m.reason
	}
	return r
}

// Labels and abbreviated IDs belong to target.resolve. An addressed call
// must not select another client just because its label looks like an ID.
func canonicalTargetID(method, kind, id string) (string, error) {
	invalid := func(message string) error {
		if kind == "session" && strings.HasPrefix(method, "session.") {
			message = "session_id: " + message
		}
		return badRequest(fmt.Sprintf("netapi: decoding args for %q: %s", method, message))
	}
	raw, ok := strings.CutPrefix(id, kind+":")
	if !ok {
		return "", invalid(fmt.Sprintf("%s ID must start with %q: %q", kind, kind+":", id))
	}
	parsed, err := uuid.Parse(raw)
	if err != nil {
		return "", invalid(fmt.Sprintf("invalid %s ID UUID: invalid uuid", kind))
	}
	return kind + ":" + parsed.String(), nil
}

// The client directory takes an optional filter. Session methods always
// name one session, even when the caller attached to all of them.
func requestSessionID(method string, p M) (string, error) {
	if raw := p["session_id"]; raw != nil {
		value, ok := raw.(string)
		if !ok {
			return "", badRequest(fmt.Sprintf("netapi: decoding args for %q: session_id must be a string", method))
		}
		sid, err := canonicalTargetID(method, "session", value)
		if err != nil || sid != "session:00000000-0000-0000-0000-000000000000" {
			return sid, err
		}
	}
	if method != "client.list" {
		return "", badRequest(fmt.Sprintf("netapi: decoding args for %q: session_id is required", method))
	}
	return "", nil
}

func (d *Server) targetRequest(method string, p M) (M, error) {
	ctx, scope := obj(p, "context"), obj(p, "scope")
	for _, kind := range []string{"session", "block", "client"} {
		field := kind + "_id"
		if ctx[field] == nil {
			continue
		}
		id, err := canonicalTargetID(method, kind, str(ctx, field))
		if err != nil {
			return nil, err
		}
		ctx[field] = id
	}
	var kinds []string
	for i, v := range list(p, "kinds") {
		kind, _ := v.(string)
		switch kind {
		case "session", "window", "block", "client":
		default:
			return nil, badRequest("target requests support sessions, windows, blocks, and clients only")
		}
		if slices.Contains(kinds, kind) {
			return nil, badRequest(fmt.Sprintf("kinds[%d] duplicates %q", i, kind))
		}
		kinds = append(kinds, kind)
	}
	if len(kinds) == 0 {
		return nil, badRequest("target requests require at least one kind")
	}
	clients := slices.Contains(kinds, "client")
	if clients && len(kinds) > 1 {
		return nil, badRequest("client targets cannot be resolved together with sessions, windows, or blocks")
	}
	if slices.Contains(kinds, "session") && p["scope"] != nil {
		return nil, badRequest("session target requests do not accept a scope")
	}
	if slices.Contains(kinds, "window") && str(scope, "window") != "" {
		return nil, badRequest("window target requests do not accept a window scope")
	}
	var set targetSet
	if clients {
		set = d.selectClients(str(ctx, "client_id"))
	} else {
		set = d.selectTargets(kinds, ctx, scope)
	}
	if method == "target.complete" {
		return set.complete(str(p, "prefix")), nil
	}
	queries := list(p, "queries")
	if len(queries) == 0 {
		return nil, badRequest("target resolution requires at least one query")
	}
	results := make([]M, 0, len(queries))
	for _, raw := range queries {
		q, _ := raw.(string)
		results = append(results, set.resolve(q).result(q))
	}
	return M{"results": results}, nil
}

func (s targetSet) complete(prefix string) M {
	type item struct {
		kind, form int
		value      string
		target     target
	}
	prefix = strings.ToLower(strings.TrimSpace(prefix))
	var matches []item
	forms := []string{"label", "ordinal", "id"}
	for _, row := range s.rows {
		kind := slices.Index(s.kinds, row.Kind)
		if kind < 0 || s.scopeError != nil {
			continue
		}
		ordinal := ""
		if row.Ordinal != 0 {
			ordinal = strconv.Itoa(row.Ordinal)
		}
		for form, value := range []string{row.Label, ordinal, displayID(row.id(), true)} {
			if value != "" && strings.HasPrefix(strings.ToLower(value), prefix) {
				matches = append(matches, item{kind, form, value, row})
			}
		}
	}
	slices.SortStableFunc(matches, func(a, b item) int {
		if a.kind != b.kind {
			return cmp.Compare(a.kind, b.kind)
		}
		if a.form != b.form {
			return cmp.Compare(a.form, b.form)
		}
		if a.form == 1 {
			return cmp.Compare(a.target.Ordinal, b.target.Ordinal)
		}
		return strings.Compare(a.value, b.value)
	})
	out := make([]M, 0, len(matches))
	for _, v := range matches {
		out = append(out, M{"value": v.value, "form": forms[v.form], "target": v.target})
	}
	return M{"completions": out}
}

// An empty client selector names the caller's client when it is known.
// Owning the focused PTY does not grant priority over another app here.
func (d *Server) selectClients(caller string) targetSet {
	set := targetSet{kinds: []string{"client"}}
	var apps []target
	for _, row := range d.clients("", false) {
		info := obj(row, "info")
		candidate := target{
			Kind: "client", Client: str(row, "client_id"),
			Label: first(str(row, "label"), str(info, "label")),
			Where: strings.TrimSpace(str(info, "name") + " " + str(info, "version")),
		}
		set.rows = append(set.rows, candidate)
		if candidate.Client == caller {
			set.defaults.hits = []target{candidate}
		}
		if str(info, "kind") == "app" {
			apps = append(apps, candidate)
		}
	}
	if len(set.defaults.hits) == 0 {
		set.defaults.hits = apps
		if len(apps) == 0 {
			set.defaults.reason = "no app client is connected"
		} else if len(apps) > 1 {
			set.defaults.reason = "multiple app clients are connected"
		}
	}
	return set
}
