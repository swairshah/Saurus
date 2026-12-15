// A standalone block server for Rex and Saurus.
// Build from server/ with go build -o ../.build/counter ../examples/counter.go.
package main

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

type object = map[string]any

const creator = "org.example.counter"
const flavor = creator + ".default"

func declaration() object {
	integer := object{"type": "integer"}
	schema := func(name string) object { return object{"type": "object", "properties": object{name: integer}} }
	return object{
		"name": creator, "title": "Counter", "description": "A persistent counter for each block.",
		"flavors": []object{{"name": "default", "title": "Counter", "flavor": flavor, "description": "Start at an optional initial value.", "options_schema": schema("begin")}},
		"api": object{"methods": object{
			"value": object{"description": "Read the current value.", "output_schema": schema("number")},
			"add":   object{"description": "Add a signed amount, defaulting to one.", "input_schema": schema("amount"), "output_schema": schema("number")},
			"stats": object{"description": "Read the event count and plugin instance."},
		}, "events": object{"changed": object{"description": "The value changed.", "payload_schema": schema("number")}}},
	}
}

type counter struct {
	Number int `json:"number"`
	Events int `json:"events"`
}

func serve(w http.ResponseWriter, r *http.Request) {
	up := websocket.Upgrader{Subprotocols: []string{"rex.control.v1"}}
	ws, err := up.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer ws.Close()
	ws.SetReadLimit(16 << 20)
	var hello object
	if ws.ReadJSON(&hello) != nil || hello["type"] != "hello" {
		return
	}
	host, client := uuid.NewString(), "client:"+uuid.NewString()
	if ws.WriteJSON(object{"type": "welcome", "protocol": "rex.control.v1", "client": object{"client_id": client, "id": client}, "carriers": []string{"websocket"}, "limits": object{"max_message_bytes": 16777216}, "client_id": client, "host_id": host, "api_revision": 41, "api_server_revision": 41, "api_min_revision": 0, "server": object{"name": "counter", "version": "1"}}) != nil {
		return
	}
	blocks := map[string]*counter{}
	for {
		var req struct {
			Method, ID string
			Payload    struct {
				BlockID     string `json:"block_id"`
				Method, Dir string
				Options     struct{ Begin int }
				Args        struct{ Amount *int }
				Event       struct{ Type string }
			}
		}
		if ws.ReadJSON(&req) != nil {
			return
		}
		p := req.Payload
		id := p.BlockID
		b := blocks[id]
		reply := object{"type": "response", "id": req.ID}
		result := object{}
		switch req.Method {
		case "block_creator.list":
			decl := declaration()
			decl["host_id"] = host
			result["creators"] = []object{decl}
		case "block.create", "block.restore":
			b = &counter{Number: p.Options.Begin}
			if req.Method == "block.restore" {
				dst := filepath.Join(p.Dir, "counter.json")
				data, e := os.ReadFile(dst)
				if e != nil || json.Unmarshal(data, b) != nil {
					reply["error"] = object{"code": "invalid_snapshot", "status": 400, "message": "No saved counter"}
					break
				}
			}
			blocks[id] = b
			result["block_id"] = id
		case "block.close":
			delete(blocks, id)
		default:
			if b == nil {
				reply["error"] = object{"code": "not_found", "status": 404, "message": "No counter"}
				break
			}
			switch req.Method {
			case "block.event":
				b.Events++
			case "block.snapshot":
				data, _ := json.Marshal(b)
				if os.WriteFile(filepath.Join(p.Dir, "counter.json"), data, 0600) != nil {
					reply["error"] = object{"code": "io_error", "status": 500, "message": "Could not save counter"}
				}
			case "block.method":
				switch p.Method {
				case "add":
					amount := 1
					if p.Args.Amount != nil {
						amount = *p.Args.Amount
					}
					b.Number += amount
					event := object{"block_id": id, "creator_name": creator, "name": "changed", "payload": object{"number": b.Number}}
					if ws.WriteJSON(object{"type": "event", "payload": object{"type": "block_event", "payload": event}}) != nil {
						return
					}
				case "stats":
					result["events"], result["instance"] = b.Events, host
				case "value":
				default:
					reply["error"] = object{"code": "method_not_found", "status": 404, "message": "Unknown method"}
				}
				result["number"] = b.Number
			default:
				reply["error"] = object{"code": "method_not_found", "status": 404, "message": "Unsupported request"}
			}
		}
		if reply["error"] == nil {
			reply["payload"] = result
		}
		if ws.WriteJSON(reply) != nil {
			return
		}
	}
}
func main() {
	fd, err := strconv.Atoi(os.Getenv("REX_BLOCKSERVER_INFO_FD"))
	if err != nil || fd < 3 {
		fmt.Fprintln(os.Stderr, "Start this program from the block server.")
		os.Exit(1)
	}
	out := os.NewFile(uintptr(fd), "plugin-info")
	dir, err := os.MkdirTemp("", "counter-")
	if err != nil {
		panic(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "control.sock")
	listener, err := net.Listen("unix", path)
	if err != nil {
		panic(err)
	}
	defer listener.Close()
	stopping := make(chan os.Signal, 1)
	signal.Notify(stopping, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(stopping)
	go func() { <-stopping; listener.Close() }()
	var once sync.Once
	mux := http.NewServeMux()
	mux.HandleFunc("/api/control", func(w http.ResponseWriter, r *http.Request) {
		once.Do(func() { serve(w, r); listener.Close() })
	})
	if err = json.NewEncoder(out).Encode(object{"base_url": "http://localhost", "network": "unix", "addr": path}); err != nil {
		panic(err)
	}
	out.Close()
	server := http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	time.AfterFunc(10*time.Second, func() { once.Do(func() { listener.Close() }) })
	_ = server.Serve(listener)
}
