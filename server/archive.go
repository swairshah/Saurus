package main

import (
	"archive/tar"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type archiveEntry struct {
	path   string
	header *tar.Header
	info   fs.FileInfo
}
type archivePlan struct {
	entries []archiveEntry
	roots   int
	size    int64
}

func pathAt(dir, name string) string {
	name = expand(name)
	if !filepath.IsAbs(name) {
		name = filepath.Join(dir, name)
	}
	return filepath.Clean(name)
}
func planArchive(dir string, patterns []string, recursive bool) (*archivePlan, error) {
	return planSources(dir, patterns, recursive, false)
}

// Finder hands us literal URLs. Never expand a name such as "notes[1]*"
// into other files on the sender's machine.
func planSources(dir string, patterns []string, recursive, literal bool) (*archivePlan, error) {
	a := &archivePlan{}
	roots := map[string]bool{}
	for _, pattern := range patterns {
		path := pathAt(dir, pattern)
		matches := []string{path}
		if !literal {
			var e error
			matches, e = filepath.Glob(path)
			if e != nil {
				return nil, e
			}
		}
		if len(matches) == 0 {
			return nil, fmt.Errorf("no matches for %q", pattern)
		}
		for _, root := range matches {
			name := filepath.Base(root)
			if name == "." || name == "/" || roots[name] {
				return nil, fmt.Errorf("invalid or duplicate name %q", name)
			}
			roots[name] = true
			a.roots++
			source, e := filepath.EvalSymlinks(root)
			if e != nil {
				return nil, e
			}
			e = filepath.WalkDir(source, func(path string, de fs.DirEntry, err error) error {
				if err != nil {
					return err
				}
				info, e := de.Info()
				if e != nil {
					return e
				}
				link := ""
				switch {
				case info.IsDir():
					if !recursive {
						return fmt.Errorf("use -r for directories")
					}
				case info.Mode().IsRegular():
					a.size += info.Size()
				case info.Mode()&os.ModeSymlink != 0:
					link, e = os.Readlink(path)
					if e != nil {
						return e
					}
				default:
					if path == source {
						return fmt.Errorf("unsupported file type")
					}
					return nil
				}
				rel, e := filepath.Rel(source, path)
				if e != nil {
					return e
				}
				h, e := tar.FileInfoHeader(info, link)
				if e != nil {
					return e
				}
				h.Name = filepath.ToSlash(filepath.Join(name, rel))
				h.Format = tar.FormatPAX
				h.Uid = 0
				h.Gid = 0
				h.Uname = ""
				h.Gname = ""
				a.entries = append(a.entries, archiveEntry{path, h, info})
				return nil
			})
			if e != nil {
				return nil, e
			}
		}
	}
	if a.roots == 0 {
		return nil, fmt.Errorf("missing source")
	}
	return a, nil
}
func (a *archivePlan) send(w io.Writer) error {
	return a.sendProgress(w, nil)
}

func (a *archivePlan) sendProgress(w io.Writer, progress io.Writer) error {
	tw := tar.NewWriter(w)
	var payload io.Writer = tw
	if progress != nil {
		payload = io.MultiWriter(tw, progress)
	}
	for _, entry := range a.entries {
		if e := tw.WriteHeader(entry.header); e != nil {
			return e
		}
		if entry.header.Typeflag == tar.TypeReg {
			file, e := os.Open(entry.path)
			if e != nil {
				return e
			}
			current, err := file.Stat()
			if err != nil || !os.SameFile(entry.info, current) || current.Size() != entry.header.Size {
				file.Close()
				return fmt.Errorf("file changed during upload: %s", entry.path)
			}
			_, e = io.CopyN(payload, file, entry.header.Size)
			file.Close()
			if e != nil {
				return e
			}
		}
	}
	return tw.Close()
}

// Extract through os.Root and reject traversal, device entries, duplicate
// names and hard links. No destination entry is touched before validation.
func unpack(reader io.Reader, stage string, roots, entries int, size int64) error {
	root, e := os.OpenRoot(stage)
	if e != nil {
		return e
	}
	defer root.Close()
	tr := tar.NewReader(reader)
	seen := map[string]bool{}
	names := map[string]bool{}
	var dirs []*tar.Header
	for {
		h, e := tr.Next()
		if e == io.EOF {
			break
		}
		if e != nil {
			return e
		}
		name := strings.TrimSuffix(h.Name, "/")
		if name == "." || !fs.ValidPath(name) || !filepath.IsLocal(name) || seen[name] || entries <= 0 || h.Size > size {
			return fmt.Errorf("invalid archive entry %q", name)
		}
		parent := filepath.Dir(name)
		if parent != "." {
			info, err := root.Lstat(parent)
			if err != nil || !info.IsDir() {
				return fmt.Errorf("invalid parent directory for %q", name)
			}
		}
		seen[name] = true
		first, _, _ := strings.Cut(name, "/")
		names[first] = true
		entries--
		mode := h.FileInfo().Mode().Perm()
		switch h.Typeflag {
		case tar.TypeDir:
			if e := root.Mkdir(name, 0700); e != nil {
				return e
			}
			h.Name = name
			dirs = append(dirs, h)
		case tar.TypeReg:
			out, e := root.OpenFile(name, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
			if e != nil {
				return e
			}
			n, e := io.Copy(out, tr)
			if e == nil {
				e = out.Chmod(mode)
			}
			err := out.Close()
			if e != nil {
				return e
			}
			if err != nil {
				return err
			}
			size -= n
			if e = root.Chtimes(name, time.Now(), h.ModTime); e != nil {
				return e
			}
		case tar.TypeSymlink:
			if e := root.Symlink(h.Linkname, name); e != nil {
				return e
			}
		default:
			return fmt.Errorf("unsupported archive entry")
		}
	}
	if entries != 0 || len(names) != roots || size != 0 {
		return fmt.Errorf("archive counts differ from announced size")
	}
	for i := len(dirs) - 1; i >= 0; i-- {
		h := dirs[i]
		if e := root.Chmod(h.Name, h.FileInfo().Mode().Perm()); e != nil {
			return e
		}
		if e := root.Chtimes(h.Name, time.Now(), h.ModTime); e != nil {
			return e
		}
	}
	return nil
}

type renameStep struct{ from, to, backup string }

func commitTree(stage, dest string, roots int) error {
	files, e := os.ReadDir(stage)
	if e != nil {
		return e
	}
	info, e := os.Lstat(dest)
	isDir := e == nil && info.IsDir()
	if e != nil && !os.IsNotExist(e) {
		return e
	}
	if !isDir && roots != 1 {
		return fmt.Errorf("destination must be a directory")
	}
	plan := []renameStep{}
	var add func(string, string) error
	add = func(from, to string) error {
		old, e := os.Lstat(to)
		if os.IsNotExist(e) {
			plan = append(plan, renameStep{from: from, to: to})
			return nil
		}
		if e != nil {
			return e
		}
		next, e := os.Lstat(from)
		if e != nil {
			return e
		}
		if next.IsDir() != old.IsDir() {
			return fmt.Errorf("directory and file conflict at %s", to)
		}
		if old.IsDir() {
			children, e := os.ReadDir(from)
			if e != nil {
				return e
			}
			for _, child := range children {
				if e := add(filepath.Join(from, child.Name()), filepath.Join(to, child.Name())); e != nil {
					return e
				}
			}
			return nil
		}
		if !old.Mode().IsRegular() && old.Mode()&os.ModeSymlink == 0 {
			return fmt.Errorf("cannot replace special file")
		}
		plan = append(plan, renameStep{from: from, to: to, backup: filepath.Join(stage, id("backup"))})
		return nil
	}
	for _, de := range files {
		path := dest
		if isDir {
			path = filepath.Join(dest, de.Name())
		}
		if e = add(filepath.Join(stage, de.Name()), path); e != nil {
			return e
		}
	}
	undo := func(n int) {
		for i := n - 1; i >= 0; i-- {
			step := plan[i]
			os.Rename(step.to, step.from)
			if step.backup != "" {
				os.Rename(step.backup, step.to)
			}
		}
	}
	for i, step := range plan {
		if step.backup != "" {
			if e = os.Rename(step.to, step.backup); e != nil {
				undo(i)
				return e
			}
		}
		if e = os.Rename(step.from, step.to); e != nil {
			if step.backup != "" {
				os.Rename(step.backup, step.to)
			}
			undo(i)
			return e
		}
	}
	return nil
}
