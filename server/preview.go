package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"strings"
	"unicode"

	"github.com/gorilla/websocket"
)

// Each request names exactly one pane and one literal path. Terminal downloads
// resolve the path on the host, without shell expansion or archive extraction.
// The local AppKit reader gets a big-endian byte count followed by the file.
func previewStream(c *websocket.Conn, host, sid, bid string, args []string, out io.Writer) error {
	if !strings.HasPrefix(sid, "session:") || !strings.HasPrefix(bid, "block:") || len(args) != 1 || args[0] == "" || strings.IndexFunc(args[0], unicode.IsControl) >= 0 {
		return fmt.Errorf("expected a session ID, a terminal block ID and a single file path")
	}
	if _, err := rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return err
	}
	result, err := rpc(c, terminal+".download_begin", M{"session_id": sid, "block_id": bid, "args": M{"ref": id("download"), "path": args[0]}})
	if err != nil {
		return err
	}
	size := num(result, "size", -1)
	if size < 0 || size > 1<<52 || float64(int64(size)) != size {
		return fmt.Errorf("invalid file length")
	}
	stream, err := openStream(host, str(result, "ticket"))
	if err != nil {
		return err
	}
	defer stream.conn.Close()
	if err := binary.Write(out, binary.BigEndian, uint64(size)); err != nil {
		return err
	}
	if err := copyPreview(out, stream, int64(size)); err != nil {
		return err
	}
	return stream.ack()
}

func copyPreview(out io.Writer, in io.Reader, size int64) error {
	if _, err := io.CopyN(out, in, size); err != nil {
		return fmt.Errorf("incomplete file: %w", err)
	}
	// Require the explicit end marker after the last byte, even on empty files.
	var extra [1]byte
	if n, err := in.Read(extra[:]); n != 0 || err != io.EOF {
		return fmt.Errorf("file changed during transfer")
	}
	return nil
}
