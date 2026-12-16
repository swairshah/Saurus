// A local test program for check_resume.py. Only the writer emits OSC 7577.
package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func main() {
	name := filepath.Base(os.Args[0])
	cwd, err := os.Getwd()
	if err != nil {
		panic(err)
	}
	log, err := os.OpenFile(name+".jsonl", os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		panic(err)
	}
	json.NewEncoder(log).Encode(map[string]any{"argv": os.Args, "cwd": cwd, "color": os.Getenv("LAB_COLOR"), "temp": os.Getenv("LAB_TEMP"), "pid": os.Getpid()})
	log.Close()
	if name == "writer" {
		var words []string
		for _, word := range []string{"writer", "--resume", "case_123"} {
			words = append(words, base64.StdEncoding.EncodeToString([]byte(word)))
		}
		report := func(field string) {
			body := fmt.Sprintf("pid=%d:time=%d:%s", os.Getpid(), time.Now().Unix(), field)
			fmt.Fprintf(os.Stderr, "\x1b]7577;%s:mac=%x\x1b\\", body, sha256.Sum256([]byte(body+":"+os.Getenv("OSC7577_TOKEN"))))
		}
		command := "argv=" + strings.Join(words, ",")
		report(command)
		if os.Getenv("LAB_REPORT_CONTROL") == "1" {
			input := bufio.NewScanner(os.Stdin)
			for input.Scan() {
				switch strings.TrimSpace(input.Text()) {
				case "report":
					report(command)
				case "clear":
					report("clear=1")
				case "reject":
					report("argv=AA==")
				case "exit":
					return
				}
			}
			return
		}
	}
	fmt.Println("resume fixture ready")
	time.Sleep(40 * time.Second)
}
