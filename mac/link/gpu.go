package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	gpuSmiTimeout      = 2 * time.Second
	gpuDialTimeout     = 300 * time.Millisecond
	gpuFetchTimeout    = 1500 * time.Millisecond
	gpuLookTimeout     = 3 * time.Second // keeps the whole answer under 4 s
	gpuStaticTTL       = 10 * time.Minute
	gpuDynamicTTL      = 2 * time.Second
	gpuMaxModels       = 30
	gpuMaxModelLen     = 100
	gpuMaxBody         = 1 << 20
	gpuSmiQuery        = "--query-gpu=name,memory.total,memory.used,utilization.gpu"
	gpuSmiFormat       = "--format=csv,noheader,nounits"
	gpuNvidiaSmiName   = "nvidia-smi.exe"
	gpuRegClassKey     = `SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}`
	gpuHardwareQwSize  = "HardwareInformation.qwMemorySize"
	gpuHardwareSize    = "HardwareInformation.MemorySize"
	gpuDriverDescValue = "DriverDesc"
)

// GPUCard is one graphics card on the cloud PC. UsedMB and BusyPercent are
// null when they are not known.
type GPUCard struct {
	Name        string `json:"name"`
	MemoryMB    int    `json:"memoryMB"`
	UsedMB      *int   `json:"usedMB"`
	BusyPercent *int   `json:"busyPercent"`
}

// GPUProgram is one of the programs the graphics card switch can open.
type GPUProgram struct {
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	Port    int      `json:"port"`
	Running bool     `json:"running"`
	Web     bool     `json:"web"`
	Models  []string `json:"models"`
}

// GPUAnswer is what GET /gpu sends. The slices are never null.
type GPUAnswer struct {
	GPUs     []GPUCard    `json:"gpus"`
	Programs []GPUProgram `json:"programs"`
}

// gpuRegEntry is one adapter key from the display class registry.
type gpuRegEntry struct {
	DriverDesc string
	QwMemory   *uint64
	MemorySize *uint64
}

// GPU reports the graphics cards and the shared programs on the PC.
type GPU struct {
	Logf     func(string, ...any)
	SMIPaths []string
	Run      func(ctx context.Context, exe string, args ...string) ([]byte, error)
	Dial     func(ctx context.Context, network, address string) (net.Conn, error)
	Registry func() ([]gpuRegEntry, error)
	Fetch    func(ctx context.Context, url string) ([]byte, error)
	Now      func() time.Time

	mu           sync.Mutex
	looking      chan struct{}
	staticCards  []GPUCard
	staticSrc    string // smi, registry or empty
	staticAt     time.Time
	staticOK     bool
	dynamicCards []GPUCard
	programs     []GPUProgram
	dynamicAt    time.Time
	dynamicOK    bool
}

// Status returns the cards and programs, using the short and long caches.
func (g *GPU) Status(ctx context.Context) GPUAnswer {
	g.mu.Lock()
	now := g.now()
	if g.staticOK && g.dynamicOK &&
		now.Sub(g.staticAt) < gpuStaticTTL && now.Sub(g.dynamicAt) < gpuDynamicTTL {
		answer := g.snapshotLocked()
		g.mu.Unlock()
		return answer
	}
	if g.looking != nil {
		done := g.looking
		g.mu.Unlock()
		select {
		case <-done:
		case <-ctx.Done():
		}
		g.mu.Lock()
		answer := g.snapshotLocked()
		g.mu.Unlock()
		return answer
	}
	done := make(chan struct{})
	g.looking = done
	g.mu.Unlock()

	// A look has its own deadline, so a request that goes away does not cut
	// off the look that others are waiting for.
	lookCtx, cancel := context.WithTimeout(context.Background(), gpuLookTimeout)
	g.look(lookCtx)
	cancel()

	g.mu.Lock()
	g.looking = nil
	close(done)
	answer := g.snapshotLocked()
	g.mu.Unlock()
	return answer
}

// Handler answers GET /gpu through the link, with the same gate as downloads.
func (g *GPU) Handler(allow func(net.Addr) bool, port int) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /gpu", func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), gpuLookTimeout+300*time.Millisecond)
		defer cancel()
		answer := g.Status(ctx)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(answer)
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(gamesHeader) != "1" || r.Host != "127.0.0.1:"+strconv.Itoa(port) ||
			!allow(textAddr(r.RemoteAddr)) {
			http.Error(w, "not allowed", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func (g *GPU) snapshotLocked() GPUAnswer {
	answer := GPUAnswer{GPUs: []GPUCard{}, Programs: []GPUProgram{}}
	if len(g.dynamicCards) > 0 {
		answer.GPUs = make([]GPUCard, len(g.dynamicCards))
		copy(answer.GPUs, g.dynamicCards)
	}
	if len(g.programs) > 0 {
		answer.Programs = make([]GPUProgram, len(g.programs))
		for i, p := range g.programs {
			if len(p.Models) > 0 {
				p.Models = append([]string{}, p.Models...)
			} else {
				p.Models = []string{}
			}
			answer.Programs[i] = p
		}
	}
	return answer
}

type gpuCardLook struct {
	static    []GPUCard
	dynamic   []GPUCard
	staticAt  time.Time
	dynamicAt time.Time
	src       string
}

func (g *GPU) look(ctx context.Context) {
	g.mu.Lock()
	now := g.now()
	staticFresh := g.staticOK && now.Sub(g.staticAt) < gpuStaticTTL
	dynamicFresh := g.dynamicOK && now.Sub(g.dynamicAt) < gpuDynamicTTL
	src := g.staticSrc
	oldStatic := append([]GPUCard{}, g.staticCards...)
	oldStaticAt := g.staticAt
	oldPrograms := append([]GPUProgram{}, g.programs...)
	g.mu.Unlock()

	needCards := !staticFresh || !dynamicFresh
	needPrograms := !dynamicFresh
	cardCh := make(chan gpuCardLook, 1)
	progCh := make(chan []GPUProgram, 1)
	if needCards {
		go func() {
			cardCh <- g.lookCards(ctx, staticFresh, oldStaticAt, src, oldStatic)
		}()
	}
	if needPrograms {
		go func() {
			progCh <- g.lookPrograms(ctx)
		}()
	}

	var cards gpuCardLook
	cardsDone := false
	if needCards {
		cards, cardsDone = gpuResult(ctx, cardCh)
	} else {
		cards = gpuCardLook{static: oldStatic, dynamic: stripDynamic(oldStatic),
			staticAt: oldStaticAt, dynamicAt: now, src: src}
		cardsDone = true
	}

	programs := oldPrograms
	progsDone := false
	if needPrograms {
		if found, ok := gpuResult(ctx, progCh); ok {
			programs, progsDone = found, true
		}
	} else {
		progsDone = true
	}

	g.mu.Lock()
	if cardsDone {
		g.staticCards = cards.static
		g.staticSrc = cards.src
		g.staticAt = cards.staticAt
		g.dynamicCards = cards.dynamic
		g.staticOK = true
	}
	if progsDone {
		g.programs = programs
	}
	if cardsDone || progsDone {
		g.dynamicAt = g.now()
		g.dynamicOK = true
	}
	g.mu.Unlock()
}

// gpuResult waits for one part of the look until the time is up. A part that is
// ready by then always counts, also when another part used up all the time.
func gpuResult[T any](ctx context.Context, ch <-chan T) (T, bool) {
	select {
	case v := <-ch:
		return v, true
	case <-ctx.Done():
	}
	select {
	case v := <-ch:
		return v, true
	default:
		var zero T
		return zero, false
	}
}

// lookCards refreshes the card list. With a fresh long cache it only asks
// nvidia-smi again for the changing numbers; the name and memory stay.
func (g *GPU) lookCards(ctx context.Context, staticFresh bool, oldStaticAt time.Time, src string, oldStatic []GPUCard) gpuCardLook {
	now := g.now()
	if staticFresh {
		if src == "smi" {
			if fresh := g.querySMICards(ctx); len(fresh) > 0 {
				return gpuCardLook{static: oldStatic, dynamic: applyDynamic(oldStatic, fresh),
					staticAt: oldStaticAt, dynamicAt: now, src: "smi"}
			}
		}
		return gpuCardLook{static: oldStatic, dynamic: stripDynamic(oldStatic),
			staticAt: oldStaticAt, dynamicAt: now, src: src}
	}

	if fresh := g.querySMICards(ctx); len(fresh) > 0 {
		return gpuCardLook{static: stripDynamic(fresh), dynamic: fresh,
			staticAt: now, dynamicAt: now, src: "smi"}
	}

	cards := []GPUCard{}
	if entries, err := gpuCall(ctx, func() ([]gpuRegEntry, error) { return g.registry() }); err != nil {
		g.logf("gpu: could not read the list of graphics cards")
	} else {
		cards = cardsFromRegistry(entries)
	}
	if len(cards) > 0 {
		g.logf("gpu: read %d graphics card(s) from the registry", len(cards))
	}
	if len(cards) == 0 && ctx.Err() != nil {
		// Out of time: keep what was known and try the long look again next time.
		return gpuCardLook{static: oldStatic, dynamic: stripDynamic(oldStatic),
			staticAt: oldStaticAt, dynamicAt: now, src: src}
	}
	st := stripDynamic(cards)
	return gpuCardLook{static: st, dynamic: stripDynamic(cards),
		staticAt: now, dynamicAt: now, src: "registry"}
}

func (g *GPU) querySMICards(ctx context.Context) []GPUCard {
	ctx, cancel := context.WithTimeout(ctx, gpuSmiTimeout)
	defer cancel()
	args := []string{gpuSmiQuery, gpuSmiFormat}
	for _, exe := range g.smiPaths() {
		if ctx.Err() != nil {
			return nil
		}
		out, err := gpuCall(ctx, func() ([]byte, error) { return g.run(ctx, exe, args...) })
		if err != nil {
			continue
		}
		if cards := parseNvidiaSMI(out); len(cards) > 0 {
			return cards
		}
	}
	return nil
}

func (g *GPU) lookPrograms(ctx context.Context) []GPUProgram {
	programs := make([]GPUProgram, len(sharedPrograms))
	var wg sync.WaitGroup
	for i, sp := range sharedPrograms {
		programs[i] = GPUProgram{ID: sp.ID, Name: sp.Name, Port: sp.Port, Web: sp.Web, Models: []string{}}
		wg.Add(1)
		go func(i int, sp sharedProgram) {
			defer wg.Done()
			if !g.probeTCP(ctx, sp.Port) {
				return
			}
			programs[i].Running = true
			switch sp.ID {
			case "ollama":
				programs[i].Models = g.fetchModelList(ctx,
					"http://127.0.0.1:"+strconv.Itoa(sp.Port)+"/api/tags", parseOllamaModels)
			case "lmstudio":
				programs[i].Models = g.fetchModelList(ctx,
					"http://127.0.0.1:"+strconv.Itoa(sp.Port)+"/v1/models", parseLMStudioModels)
			}
		}(i, sp)
	}
	wg.Wait()
	return programs
}

func (g *GPU) probeTCP(ctx context.Context, port int) bool {
	ctx, cancel := context.WithTimeout(ctx, gpuDialTimeout)
	defer cancel()
	addr := "127.0.0.1:" + strconv.Itoa(port)
	_, err := gpuCall(ctx, func() (struct{}, error) {
		// The caller may have stopped waiting by the time the dial succeeds.
		conn, err := g.dial(ctx, "tcp", addr)
		if conn != nil {
			_ = conn.Close()
		}
		return struct{}{}, err
	})
	return err == nil
}

func (g *GPU) fetchModelList(ctx context.Context, url string, parse func([]byte) []string) []string {
	ctx, cancel := context.WithTimeout(ctx, gpuFetchTimeout)
	defer cancel()
	data, err := gpuCall(ctx, func() ([]byte, error) { return g.fetch(ctx, url) })
	if err != nil {
		return []string{}
	}
	if models := parse(data); len(models) > 0 {
		return models
	}
	return []string{}
}

// gpuCall runs f and gives up at the context deadline even if f ignores it.
func gpuCall[T any](ctx context.Context, f func() (T, error)) (T, error) {
	type result struct {
		value T
		err   error
	}
	var zero T
	ch := make(chan result, 1)
	go func() {
		value, err := f()
		ch <- result{value: value, err: err}
	}()
	select {
	case r := <-ch:
		return r.value, r.err
	case <-ctx.Done():
		return zero, ctx.Err()
	}
}

func (g *GPU) now() time.Time {
	if g.Now != nil {
		return g.Now()
	}
	return time.Now()
}

func (g *GPU) logf(format string, args ...any) {
	if g.Logf != nil {
		g.Logf(format, args...)
	}
}

func (g *GPU) smiPaths() []string {
	if len(g.SMIPaths) > 0 {
		return g.SMIPaths
	}
	return gpuSMIPaths()
}

func (g *GPU) run(ctx context.Context, exe string, args ...string) ([]byte, error) {
	if g.Run != nil {
		return g.Run(ctx, exe, args...)
	}
	return runCommand(ctx, exe, args...)
}

func (g *GPU) dial(ctx context.Context, network, address string) (net.Conn, error) {
	if g.Dial != nil {
		return g.Dial(ctx, network, address)
	}
	d := net.Dialer{Timeout: gpuDialTimeout}
	return d.DialContext(ctx, network, address)
}

func (g *GPU) registry() ([]gpuRegEntry, error) {
	if g.Registry != nil {
		return g.Registry()
	}
	return readRegistry()
}

func (g *GPU) fetch(ctx context.Context, url string) ([]byte, error) {
	if g.Fetch != nil {
		return g.Fetch(ctx, url)
	}
	return fetchModelsHTTP(ctx, url)
}

func gpuSMIPathsFrom(systemRoot, programFiles string) []string {
	if systemRoot == "" {
		systemRoot = `C:\Windows`
	}
	if programFiles == "" {
		programFiles = `C:\Program Files`
	}
	return []string{
		filepath.Join(systemRoot, "System32", gpuNvidiaSmiName),
		filepath.Join(programFiles, "NVIDIA Corporation", "NVSMI", gpuNvidiaSmiName),
	}
}

// fetchModelsHTTP asks a local program for its models. No proxy, no redirects
// and at most 1 MB are read.
func fetchModelsHTTP(ctx context.Context, url string) ([]byte, error) {
	client := &http.Client{
		Timeout: gpuFetchTimeout,
		Transport: &http.Transport{
			Proxy:             nil,
			DialContext:       (&net.Dialer{Timeout: gpuFetchTimeout}).DialContext,
			DisableKeepAlives: true,
		},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, errors.New("unexpected answer")
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, gpuMaxBody+1))
	if err != nil {
		return nil, err
	}
	if len(data) > gpuMaxBody {
		data = data[:gpuMaxBody]
	}
	return data, nil
}

func parseOllamaModels(data []byte) []string {
	var body struct {
		Models []struct {
			Name string `json:"name"`
		} `json:"models"`
	}
	if json.Unmarshal(data, &body) != nil {
		return []string{}
	}
	names := make([]string, 0, len(body.Models))
	for _, m := range body.Models {
		names = append(names, m.Name)
	}
	return cleanModels(names)
}

func parseLMStudioModels(data []byte) []string {
	var body struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if json.Unmarshal(data, &body) != nil {
		return []string{}
	}
	names := make([]string, 0, len(body.Data))
	for _, m := range body.Data {
		names = append(names, m.ID)
	}
	return cleanModels(names)
}

func cleanModels(names []string) []string {
	out := make([]string, 0, len(names))
	for _, name := range names {
		name = cleanText(name)
		if name == "" {
			continue
		}
		if r := []rune(name); len(r) > gpuMaxModelLen {
			name = string(r[:gpuMaxModelLen])
		}
		out = append(out, name)
		if len(out) >= gpuMaxModels {
			break
		}
	}
	return out
}

// cleanText removes control characters and trims the ends.
func cleanText(s string) string {
	var b strings.Builder
	for _, r := range s {
		if unicode.IsControl(r) {
			continue
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
}

// parseNvidiaSMI reads the CSV lines of nvidia-smi. Lines that make no sense
// are left out.
func parseNvidiaSMI(data []byte) []GPUCard {
	var cards []GPUCard
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(strings.TrimSuffix(line, "\r"))
		if line == "" {
			continue
		}
		parts := strings.Split(line, ",")
		if len(parts) < 4 {
			continue
		}
		n := len(parts)
		name := cleanText(strings.Join(parts[:n-3], ","))
		if name == "" {
			continue
		}
		memory, ok := parseNvsmiInt(parts[n-3])
		if !ok || memory < 0 {
			continue
		}
		card := GPUCard{Name: name, MemoryMB: memory}
		if used, ok := parseNvsmiInt(parts[n-2]); ok && used >= 0 {
			card.UsedMB = &used
		}
		if busy, ok := parseNvsmiInt(parts[n-1]); ok && busy >= 0 {
			card.BusyPercent = &busy
		}
		cards = append(cards, card)
	}
	return filterCards(cards)
}

// parseNvsmiInt reads one number of nvidia-smi; [N/A] and other non-numbers
// answer false.
func parseNvsmiInt(s string) (int, bool) {
	s = strings.TrimSpace(s)
	if s == "" || strings.HasPrefix(s, "[") || strings.EqualFold(s, "N/A") || strings.EqualFold(s, "Disabled") {
		return 0, false
	}
	if v, err := strconv.Atoi(s); err == nil {
		return v, true
	}
	if f, err := strconv.ParseFloat(s, 64); err == nil && !math.IsNaN(f) && !math.IsInf(f, 0) {
		return int(math.Round(f)), true
	}
	return 0, false
}

func stripDynamic(cards []GPUCard) []GPUCard {
	out := make([]GPUCard, len(cards))
	for i, c := range cards {
		c.UsedMB = nil
		c.BusyPercent = nil
		out[i] = c
	}
	return out
}

// applyDynamic keeps the remembered name and memory and only takes the
// changing numbers from the fresh nvidia-smi answer.
func applyDynamic(static, fresh []GPUCard) []GPUCard {
	out := stripDynamic(static)
	for i := range out {
		for _, f := range fresh {
			if f.Name == out[i].Name {
				out[i].UsedMB = f.UsedMB
				out[i].BusyPercent = f.BusyPercent
				break
			}
		}
	}
	return out
}

var gpuVirtualNames = []string{"Virtual", "Basic Display", "Remote", "SudoVDA", "Parsec", "IddCx"}

func gpuIsVirtualName(name string) bool {
	lower := strings.ToLower(name)
	for _, v := range gpuVirtualNames {
		if strings.Contains(lower, strings.ToLower(v)) {
			return true
		}
	}
	return false
}

// filterCards leaves out virtual display adapters that have no memory, but
// never drops a card that has memory.
func filterCards(cards []GPUCard) []GPUCard {
	kept := []GPUCard{}
	withMemory := []GPUCard{}
	for _, c := range cards {
		c.Name = cleanText(c.Name)
		if c.Name == "" {
			continue
		}
		if c.MemoryMB > 0 {
			withMemory = append(withMemory, c)
		}
		if c.MemoryMB == 0 && gpuIsVirtualName(c.Name) {
			continue
		}
		kept = append(kept, c)
	}
	if len(kept) == 0 && len(withMemory) > 0 {
		return withMemory
	}
	return kept
}

func gpuInstanceKey(name string) bool {
	if len(name) != 4 {
		return false
	}
	for i := 0; i < len(name); i++ {
		if name[i] < '0' || name[i] > '9' {
			return false
		}
	}
	return true
}

func cardsFromRegistry(entries []gpuRegEntry) []GPUCard {
	cards := make([]GPUCard, 0, len(entries))
	for _, e := range entries {
		var bytes uint64
		if e.QwMemory != nil {
			bytes = *e.QwMemory
		} else if e.MemorySize != nil {
			bytes = *e.MemorySize
		}
		cards = append(cards, GPUCard{
			Name:     e.DriverDesc,
			MemoryMB: int(bytes / (1024 * 1024)),
		})
	}
	return filterCards(cards)
}
