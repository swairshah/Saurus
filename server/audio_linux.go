package main

import (
	"context"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/unix"
)

// Use only the local user's native Pulse socket. A private directory contains
// each FIFO. No capture client ever opens a hardware or default input.
func newAudioBackend(server *Server) audioBackend {
	if os.Getenv("SAURUS_AUDIO") == "pipe" {
		return pipeBackend{}
	}
	ctl, err := exec.LookPath("pactl")
	if err != nil || !filepath.IsAbs(ctl) {
		return pipeBackend{}
	}
	socket := strings.TrimPrefix(os.Getenv("PULSE_SERVER"), "unix:")
	if socket == "" {
		runtime := first(os.Getenv("XDG_RUNTIME_DIR"), fmt.Sprintf("/run/user/%d", os.Getuid()))
		socket = filepath.Join(runtime, "pulse", "native")
	}
	if !filepath.IsAbs(socket) || strings.ContainsAny(socket, " \t\n") {
		return pipeBackend{}
	}
	return &pulseAudio{server: server, ctl: ctl, socket: socket, slots: make(map[bool]*pulseSlot), stop: make(chan struct{})}
}

type pulseAudio struct {
	server      *Server
	ctl, socket string
	mu          sync.Mutex
	slots       map[bool]*pulseSlot
	stop        chan struct{}
	workers     sync.WaitGroup
}
type pulseSlot struct {
	device  *pulseDevice
	state   M
	claimed bool
	reset   chan struct{}
}
type pulseDevice struct {
	host                                           *pulseAudio
	mic                                            bool
	kind, name, title, dir, path, module, previous string
	route                                          sync.Mutex
	closed                                         bool
}

func (p *pulseAudio) call(args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 1300*time.Millisecond)
	defer cancel()
	cmd := exec.CommandContext(ctx, p.ctl, append([]string{"--server=unix:" + p.socket}, args...)...)
	cmd.Env = append(os.Environ(), "LC_ALL=C")
	out, err := cmd.Output()
	return strings.TrimSpace(string(out)), err
}
func pulseProblem(code, description string) M {
	return M{"backend": "pulseaudio", "ready": false, "listening": false, "problems": []M{{"code": code, "message": description}}}
}
func (p *pulseAudio) status(mic bool) M {
	p.mu.Lock()
	defer p.mu.Unlock()
	if slot := p.slots[mic]; slot != nil {
		select {
		case <-slot.reset:
			return pulseProblem("driver_starting", "Releasing the previous stream.")
		default:
			return maps.Clone(slot.state)
		}
	}
	return pulseProblem("device_not_connected", "The virtual audio device starts when a client takes ownership.")
}
func (p *pulseAudio) prepare(mic bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	select {
	case <-p.stop:
		return
	default:
	}
	if p.slots[mic] != nil {
		return
	}
	slot := &pulseSlot{state: pulseProblem("driver_starting", "Preparing virtual audio."), reset: make(chan struct{})}
	p.slots[mic] = slot
	p.workers.Add(1)
	go p.monitor(mic, slot)
}
func (p *pulseAudio) shutdown() {
	p.mu.Lock()
	close(p.stop)
	p.mu.Unlock()
	p.workers.Wait()
}

// Never run pactl while holding either the session lock or the status lock.
func (p *pulseAudio) wanted(mic bool, notify bool) bool {
	d := p.server
	d.Lock()
	defer d.Unlock()
	if d.stopping {
		return false
	}
	needed := false
	for _, b := range d.blocks {
		if b.Creator != audio || (b.Flavor == audio+".microphone") != mic || b.closed || b.held || b.Owner == "" || (b.audio != nil && b.audio.device != nil) {
			continue
		}
		needed = true
		if notify && b.audio == nil {
			d.audioChanged(b)
		}
	}
	return needed
}
func (p *pulseAudio) monitor(mic bool, slot *pulseSlot) {
	defer p.workers.Done()
	var dev *pulseDevice
	defer func() {
		p.mu.Lock()
		slot.device = nil
		slot.state = pulseProblem("driver_starting", "Releasing virtual audio.")
		p.mu.Unlock()
		if dev != nil {
			dev.remove()
		}
		p.mu.Lock()
		delete(p.slots, mic)
		p.mu.Unlock()
	}()
	last := ""
	for p.wanted(mic, false) {
		var state M
		if dev == nil {
			dev = p.create(mic)
		}
		if dev == nil {
			state = pulseProblem("driver_unavailable", "Could not create a virtual device. Check the local PulseAudio server and its pipe modules, or use a local Saurus PCM pipe.")
		} else {
			state = dev.status()
		}
		current := string(encoded(state))
		p.mu.Lock()
		slot.state = state
		slot.device = dev
		claimed := slot.claimed
		p.mu.Unlock()
		if current != last {
			p.wanted(mic, true)
			last = current
		}
		delay := 200 * time.Millisecond
		if !flag(state, "ready", false) {
			if claimed {
				return
			}
			if dev != nil {
				dev.remove()
				dev = nil
			}
			delay = time.Second
		}
		select {
		case <-p.stop:
			return
		case <-slot.reset:
			return
		case <-time.After(delay):
		}
	}
}

func (p *pulseAudio) create(mic bool) *pulseDevice {
	info, err := os.Stat(p.socket)
	if err != nil || info.Mode()&os.ModeSocket == 0 {
		return nil
	}
	dir, err := os.MkdirTemp("/tmp", "saurus-pcm-")
	if err != nil {
		return nil
	}
	dev := &pulseDevice{host: p, mic: mic, kind: "sink", name: "saurus_speaker_", title: "Saurus Speaker", dir: dir, path: filepath.Join(dir, "pcm")}
	rate, channels := "48000", "2"
	if mic {
		dev.kind, dev.name, dev.title = "source", "saurus_microphone_", "Saurus Microphone"
		rate, channels = "16000", "1"
	}
	dev.name += strings.TrimPrefix(filepath.Base(dir), "saurus-pcm-")
	dev.previous, _ = p.call("get-default-" + dev.kind)
	id, err := p.call("load-module", "module-pipe-"+dev.kind, dev.kind+"_name="+dev.name, "file="+dev.path, "format=s16le", "rate="+rate, "channels="+channels, dev.kind+`_properties='device.description="`+dev.title+`"'`)
	if _, parse := strconv.ParseUint(id, 10, 32); err != nil || parse != nil {
		os.Remove(dev.path)
		os.Remove(dir)
		return nil
	}
	dev.module = id
	if fi, e := os.Lstat(dev.path); e != nil || fi.Mode()&os.ModeNamedPipe == 0 {
		dev.remove()
		return nil
	}
	return dev
}

func (dev *pulseDevice) status() M {
	rows, err := dev.host.call("list", "short", dev.kind+"s")
	if err == nil {
		for _, line := range strings.Split(rows, "\n") {
			fields := strings.Fields(line)
			if len(fields) < 3 || fields[1] != dev.name {
				continue
			}
			state := M{"backend": "pipe_" + dev.kind, "device": dev.title, "ready": true, "listening": false}
			key := "playing"
			if dev.mic {
				key = "listening"
			}
			state[key] = fields[len(fields)-1] == "RUNNING"
			return state
		}
	}
	return pulseProblem("device_not_connected", "The virtual device disconnected.")
}

func (dev *pulseDevice) remove() {
	dev.route.Lock()
	defer dev.route.Unlock()
	if dev.closed {
		return
	}
	dev.closed = true
	defer os.Remove(dev.dir)
	defer os.Remove(dev.path)
	// Module numbers can be reused by a restarted sound server. Match the
	// module, device and private FIFO before changing or removing anything.
	modules, err := dev.host.call("list", "short", "modules")
	if err != nil {
		return
	}
	for _, line := range strings.Split(modules, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 3 || fields[0] != dev.module || fields[1] != "module-pipe-"+dev.kind || !strings.Contains(line, dev.path) || !strings.Contains(line, dev.name) {
			continue
		}
		if current, e := dev.host.call("get-default-" + dev.kind); e == nil && current == dev.name && dev.previous != "" && dev.previous != dev.name {
			dev.host.call("set-default-"+dev.kind, dev.previous)
		}
		dev.host.call("unload-module", dev.module)
		break
	}
}

func (p *pulseAudio) open(mic bool) audioEndpoint {
	p.mu.Lock()
	slot := p.slots[mic]
	if slot == nil || slot.device == nil || slot.claimed || !flag(slot.state, "ready", false) {
		p.mu.Unlock()
		return nil
	}
	slot.claimed = true
	dev := slot.device
	p.mu.Unlock()
	dev.route.Lock()
	defer dev.route.Unlock()
	ok := false
	defer func() {
		if !ok {
			close(slot.reset)
		}
	}()
	if dev.closed {
		return nil
	}
	direction := unix.O_RDONLY
	if mic {
		direction = unix.O_WRONLY
	}
	fd, err := unix.Open(dev.path, direction|unix.O_CLOEXEC|unix.O_NOFOLLOW|unix.O_NONBLOCK, 0)
	if err != nil {
		return nil
	}
	var info unix.Stat_t
	if unix.Fstat(fd, &info) != nil || info.Mode&unix.S_IFMT != unix.S_IFIFO {
		unix.Close(fd)
		return nil
	}
	if !mic {
		// A pipe sink can render ahead of the recording client. Discard only
		// the bytes already queued before it connected.
		n, _ := unix.IoctlGetInt(fd, unix.TIOCINQ)
		var tmp [4096]byte
		for n > 0 {
			read, _ := unix.Read(fd, tmp[:min(n, len(tmp))])
			if read <= 0 {
				break
			}
			n -= read
		}
		if os.Getenv("SAURUS_PULSE_DEFAULT_SINK") != "0" {
			if current, e := p.call("get-default-sink"); e == nil && current != dev.name {
				dev.previous = current
				if _, e = p.call("set-default-sink", dev.name); e != nil {
					unix.Close(fd)
					return nil
				}
			}
		}
	}
	ok = true
	return &pulseStream{fd: fd, mic: mic, slot: slot}
}

type pulseStream struct {
	fd   int
	mic  bool
	slot *pulseSlot
	next time.Time
}

func (s *pulseStream) close() { unix.Close(s.fd); close(s.slot.reset) }
func (s *pulseStream) pending() int {
	n, e := unix.IoctlGetInt(s.fd, unix.TIOCINQ)
	if e != nil {
		return -1
	}
	return n
}
func (s *pulseStream) transfer(buf []byte) int {
	var n int
	var err error
	if s.mic {
		n, err = unix.Write(s.fd, buf[:min(len(buf), 4096)])
	} else {
		now := time.Now()
		if now.Before(s.next) {
			return 0
		}
		n, err = unix.Read(s.fd, buf)
		// Idle pipe sinks may stop producing frames. Preserve the clock
		// of the recording instead of dropping the gaps between sounds.
		if err == unix.EAGAIN {
			clear(buf)
			n, err = len(buf), nil
		}
		if n > 0 {
			if now.Sub(s.next) > 50*time.Millisecond {
				s.next = now
			}
			s.next = s.next.Add(time.Second * time.Duration(n) / 192000)
		}
	}
	if err == unix.EAGAIN || err == unix.EINTR {
		return 0
	}
	if err != nil || n == 0 || n%2 != 0 || !s.mic && n%4 != 0 {
		return -1
	}
	return n
}
