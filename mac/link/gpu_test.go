package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func newFakeClock() *fakeClock {
	return &fakeClock{t: time.Unix(1700000000, 0)}
}

func (c *fakeClock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *fakeClock) advance(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func gpuPtr[T any](v T) *T { return &v }

func testGPU(clk *fakeClock) *GPU {
	return &GPU{
		Now:      clk.now,
		SMIPaths: []string{"first-nvidia-smi", "second-nvidia-smi"},
		Run: func(ctx context.Context, exe string, args ...string) ([]byte, error) {
			return nil, errors.New("not there")
		},
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			return nil, errors.New("closed")
		},
		Registry: func() ([]gpuRegEntry, error) { return nil, nil },
		Fetch:    func(ctx context.Context, url string) ([]byte, error) { return nil, errors.New("no answer") },
	}
}

func TestParseNvidiaSMI(t *testing.T) {
	out := "NVIDIA GeForce RTX 4090, 24564, 1200, 3\r\n" +
		"NVIDIA RTX A6000, 49140, [N/A], [N/A]\n" +
		"NVIDIA, Inc. Odd Name, 8192, 100, [Not Supported]\n"
	cards := parseNvidiaSMI([]byte(out))
	if len(cards) != 3 {
		t.Fatalf("got %d cards: %+v", len(cards), cards)
	}
	if cards[0].Name != "NVIDIA GeForce RTX 4090" || cards[0].MemoryMB != 24564 ||
		cards[0].UsedMB == nil || *cards[0].UsedMB != 1200 ||
		cards[0].BusyPercent == nil || *cards[0].BusyPercent != 3 {
		t.Errorf("first card: %+v", cards[0])
	}
	if cards[1].Name != "NVIDIA RTX A6000" || cards[1].MemoryMB != 49140 ||
		cards[1].UsedMB != nil || cards[1].BusyPercent != nil {
		t.Errorf("second card: %+v", cards[1])
	}
	if cards[2].Name != "NVIDIA, Inc. Odd Name" || cards[2].MemoryMB != 8192 ||
		cards[2].UsedMB == nil || *cards[2].UsedMB != 100 || cards[2].BusyPercent != nil {
		t.Errorf("third card: %+v", cards[2])
	}

	rubbish := "rubbish\n\nNVIDIA Fake, abc, 1, 2\none, two\n[GONE]"
	if cards := parseNvidiaSMI([]byte(rubbish)); len(cards) != 0 {
		t.Errorf("rubbish gave %+v", cards)
	}
	if cards := parseNvidiaSMI(nil); len(cards) != 0 {
		t.Errorf("empty gave %+v", cards)
	}
}

func TestNvidiaSMIPathOrderAndFallback(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	var tried []string
	var gotArgs []string
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		tried = append(tried, exe)
		gotArgs = args
		if exe == "first-nvidia-smi" {
			return []byte("not nvidia output"), nil
		}
		return []byte("NVIDIA RTX 4090, 24576, 500, 10\n"), nil
	}
	answer := g.Status(context.Background())
	if len(tried) != 2 || tried[0] != "first-nvidia-smi" || tried[1] != "second-nvidia-smi" {
		t.Fatalf("tried %v", tried)
	}
	if len(gotArgs) != 2 || gotArgs[0] != gpuSmiQuery || gotArgs[1] != gpuSmiFormat {
		t.Fatalf("args %v", gotArgs)
	}
	if len(answer.GPUs) != 1 || answer.GPUs[0].Name != "NVIDIA RTX 4090" || answer.GPUs[0].MemoryMB != 24576 {
		t.Fatalf("answer %+v", answer.GPUs)
	}

	paths := gpuSMIPathsFrom(`C:\Windows`, `C:\Program Files`)
	if len(paths) != 2 || !strings.Contains(paths[0], "System32") || !strings.Contains(paths[1], "NVSMI") {
		t.Fatalf("paths %v", paths)
	}
}

func TestRegistryFallback(t *testing.T) {
	clk := newFakeClock()
	var logs []string
	g := testGPU(clk)
	g.Logf = func(format string, args ...any) { logs = append(logs, format) }
	regCalls := 0
	g.Registry = func() ([]gpuRegEntry, error) {
		regCalls++
		return []gpuRegEntry{
			{DriverDesc: "NVIDIA GeForce RTX 4070", QwMemory: gpuPtr(uint64(12884901888))},
			{DriverDesc: "Intel(R) UHD Graphics", MemorySize: gpuPtr(uint64(1073741824))},
			{DriverDesc: "Both Values", QwMemory: gpuPtr(uint64(2147483648)), MemorySize: gpuPtr(uint64(999))},
		}, nil
	}
	answer := g.Status(context.Background())
	if regCalls != 1 {
		t.Fatalf("registry calls %d", regCalls)
	}
	if len(answer.GPUs) != 3 {
		t.Fatalf("cards %+v", answer.GPUs)
	}
	if answer.GPUs[0].Name != "NVIDIA GeForce RTX 4070" || answer.GPUs[0].MemoryMB != 12288 ||
		answer.GPUs[0].UsedMB != nil || answer.GPUs[0].BusyPercent != nil {
		t.Errorf("card 0: %+v", answer.GPUs[0])
	}
	if answer.GPUs[1].Name != "Intel(R) UHD Graphics" || answer.GPUs[1].MemoryMB != 1024 {
		t.Errorf("card 1: %+v", answer.GPUs[1])
	}
	if answer.GPUs[2].MemoryMB != 2048 {
		t.Errorf("card 2: %+v", answer.GPUs[2])
	}
	for _, line := range logs {
		if strings.Contains(line, "GeForce") || strings.Contains(line, "Intel") {
			t.Errorf("card name in log: %q", line)
		}
	}
}

func TestVirtualAdaptersLeftOut(t *testing.T) {
	entries := []gpuRegEntry{
		{DriverDesc: "Microsoft Basic Display Adapter"},
		{DriverDesc: "Parsec Virtual Display Adapter", QwMemory: gpuPtr(uint64(0))},
		{DriverDesc: "SudoVDA"},
		{DriverDesc: "IddCx Monitor"},
		{DriverDesc: "Remote Display Adapter"},
		{DriverDesc: "Virtual Display Driver"},
		{DriverDesc: "NVIDIA GeForce RTX 4080", QwMemory: gpuPtr(uint64(17179869184))},
	}
	cards := cardsFromRegistry(entries)
	if len(cards) != 1 || cards[0].Name != "NVIDIA GeForce RTX 4080" || cards[0].MemoryMB != 16384 {
		t.Fatalf("cards %+v", cards)
	}
	// A card with memory is never dropped, even if its name looks virtual.
	only := filterCards([]GPUCard{{Name: "Parsec Virtual Display", MemoryMB: 4096}})
	if len(only) != 1 {
		t.Fatalf("card with memory was dropped: %+v", only)
	}
	for name, want := range map[string]bool{
		"0000": true, "0012": true, "Properties": false, "00": false, "00001": false, "00ab": false,
	} {
		if got := gpuInstanceKey(name); got != want {
			t.Errorf("gpuInstanceKey(%q) = %v", name, got)
		}
	}
}

func programByID(t *testing.T, answer GPUAnswer, id string) GPUProgram {
	t.Helper()
	for _, p := range answer.Programs {
		if p.ID == id {
			return p
		}
	}
	t.Fatalf("no program %s in %+v", id, answer.Programs)
	return GPUProgram{}
}

func TestOllamaAndLMStudioAnswers(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		return []byte("NVIDIA RTX 4090, 24576, 1200, 3\n"), nil
	}
	open := map[string]bool{":11434": true, ":1234": true, ":8188": true, ":8888": true}
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		for port := range open {
			if strings.HasSuffix(address, port) {
				return nil, nil
			}
		}
		return nil, errors.New("closed")
	}

	longName := strings.Repeat("x", 150)
	ollamaModels := []map[string]string{{"name": "llama3.2:3b"}, {"name": "bad\nname\x00here"}, {"name": longName}}
	for i := 0; i < 35; i++ {
		ollamaModels = append(ollamaModels, map[string]string{"name": "model-" + strings.Repeat("a", i%3)})
	}
	ollamaBody, _ := json.Marshal(map[string]any{"models": ollamaModels})
	lmModels := []map[string]string{{"id": "local-model"}}
	lmBody, _ := json.Marshal(map[string]any{"data": lmModels})

	var fetchMu sync.Mutex
	var fetchURLs []string
	g.Fetch = func(ctx context.Context, url string) ([]byte, error) {
		fetchMu.Lock()
		fetchURLs = append(fetchURLs, url)
		fetchMu.Unlock()
		switch url {
		case "http://127.0.0.1:11434/api/tags":
			return ollamaBody, nil
		case "http://127.0.0.1:1234/v1/models":
			return lmBody, nil
		}
		return nil, errors.New("unexpected url")
	}

	answer := g.Status(context.Background())
	if len(answer.Programs) != len(sharedPrograms) {
		t.Fatalf("programs %+v", answer.Programs)
	}
	ollama := programByID(t, answer, "ollama")
	if !ollama.Running || ollama.Port != 11434 || ollama.Name != "Ollama" || ollama.Web {
		t.Errorf("ollama %+v", ollama)
	}
	if len(ollama.Models) != 30 {
		t.Fatalf("ollama has %d models", len(ollama.Models))
	}
	if ollama.Models[0] != "llama3.2:3b" || ollama.Models[1] != "badnamehere" {
		t.Errorf("ollama first models %v", ollama.Models[:2])
	}
	if len([]rune(ollama.Models[2])) != 100 {
		t.Errorf("long model name has %d characters", len([]rune(ollama.Models[2])))
	}
	lm := programByID(t, answer, "lmstudio")
	if !lm.Running || lm.Port != 1234 || len(lm.Models) != 1 || lm.Models[0] != "local-model" {
		t.Errorf("lmstudio %+v", lm)
	}
	comfy := programByID(t, answer, "comfyui")
	if !comfy.Running || !comfy.Web || comfy.Models == nil || len(comfy.Models) != 0 {
		t.Errorf("comfyui %+v", comfy)
	}
	webui := programByID(t, answer, "webui")
	if webui.Running || !webui.Web || len(webui.Models) != 0 {
		t.Errorf("webui %+v", webui)
	}
	jupyter := programByID(t, answer, "jupyter")
	if !jupyter.Running || len(jupyter.Models) != 0 {
		t.Errorf("jupyter %+v", jupyter)
	}
	if len(fetchURLs) != 2 {
		t.Errorf("fetched %v", fetchURLs)
	}
}

func TestForeignAnswerKeepsRunningWithNoModels(t *testing.T) {
	for _, c := range []struct {
		name string
		body string
		err  error
		want int
	}{
		{"html from another program", "<html>hello</html>", nil, 0},
		{"json without models", `{"foo":1}`, nil, 0},
		{"wrong list type", `{"data":"nope"}`, nil, 0},
		{"fetch failed", "", errors.New("reset"), 0},
		{"real answer", `{"models":[{"name":"ok"}]}`, nil, 1},
	} {
		t.Run(c.name, func(t *testing.T) {
			clk := newFakeClock()
			g := testGPU(clk)
			g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
				if strings.HasSuffix(address, ":11434") {
					return nil, nil
				}
				return nil, errors.New("closed")
			}
			g.Fetch = func(ctx context.Context, url string) ([]byte, error) {
				if c.err != nil {
					return nil, c.err
				}
				return []byte(c.body), nil
			}
			answer := g.Status(context.Background())
			ollama := programByID(t, answer, "ollama")
			if !ollama.Running {
				t.Fatalf("ollama not running")
			}
			if ollama.Models == nil {
				t.Fatalf("models is nil")
			}
			if len(ollama.Models) != c.want {
				t.Fatalf("models %v", ollama.Models)
			}
		})
	}
}

func TestGPUClosesLateProbe(t *testing.T) {
	client, server := net.Pipe()
	defer client.Close()
	defer server.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	resume := make(chan struct{})
	g := &GPU{Dial: func(context.Context, string, string) (net.Conn, error) {
		cancel()
		<-resume
		return client, nil
	}}
	running := g.probeTCP(ctx, 1234)
	close(resume)
	if running {
		t.Fatal("cancelled probe reported a running program")
	}
	_ = server.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := server.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("late connection left open: %v", err)
	}
}

func TestHangingProgramIsCutOff(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		if strings.HasSuffix(address, ":11434") {
			return nil, nil
		}
		<-ctx.Done()
		return nil, ctx.Err()
	}
	g.Fetch = func(ctx context.Context, url string) ([]byte, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	start := time.Now()
	answer := g.Status(context.Background())
	took := time.Since(start)
	if took > 2500*time.Millisecond {
		t.Fatalf("took %v", took)
	}
	ollama := programByID(t, answer, "ollama")
	if !ollama.Running || len(ollama.Models) != 0 || ollama.Models == nil {
		t.Errorf("ollama %+v", ollama)
	}
	for _, id := range []string{"lmstudio", "comfyui", "webui", "jupyter"} {
		p := programByID(t, answer, id)
		if p.Running || p.Models == nil {
			t.Errorf("%s %+v", id, p)
		}
	}
}

func TestEverythingHangingStillAnswersInTime(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	block := make(chan struct{})
	t.Cleanup(func() { close(block) })
	g.Registry = func() ([]gpuRegEntry, error) {
		<-block // hangs; the look must not wait for it
		return nil, errors.New("stopped")
	}
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	g.Fetch = func(ctx context.Context, url string) ([]byte, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	start := time.Now()
	answer := g.Status(context.Background())
	took := time.Since(start)
	if took >= 4*time.Second {
		t.Fatalf("took %v, want under 4s", took)
	}
	if answer.GPUs == nil || answer.Programs == nil {
		t.Fatalf("null slices: %+v", answer)
	}
	if len(answer.Programs) != len(sharedPrograms) {
		t.Fatalf("programs %+v", answer.Programs)
	}
}

func TestGPUGates(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	allowed := true
	h := g.Handler(func(net.Addr) bool { return allowed }, gamesPort)
	ask := func(method, host, header string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "http://"+host+"/gpu", nil)
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	const here = "127.0.0.1:47812"
	if got := ask("GET", here, "1").Code; got != 200 {
		t.Fatalf("allowed GET: %d", got)
	}
	if got := ask("GET", here, "").Code; got != 403 {
		t.Fatalf("missing header: %d", got)
	}
	if got := ask("GET", "evil.example:47812", "1").Code; got != 403 {
		t.Fatalf("wrong host: %d", got)
	}
	allowed = false
	if got := ask("GET", here, "1").Code; got != 403 {
		t.Fatalf("not allowed: %d", got)
	}
	allowed = true
	if got := ask("POST", here, "1").Code; got != http.StatusMethodNotAllowed {
		t.Fatalf("POST: %d", got)
	}
}

func TestJSONNeverNull(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	g.Registry = func() ([]gpuRegEntry, error) {
		return []gpuRegEntry{{DriverDesc: "NVIDIA RTX 4090", QwMemory: gpuPtr(uint64(25769803776))}}, nil
	}
	h := g.Handler(func(net.Addr) bool { return true }, gamesPort)
	r := httptest.NewRequest("GET", "http://127.0.0.1:47812/gpu", nil)
	r.Header.Set(gamesHeader, "1")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 200 {
		t.Fatalf("status %d: %s", w.Code, w.Body.String())
	}
	body := w.Body.String()
	if !strings.Contains(body, `"usedMB":null`) || !strings.Contains(body, `"busyPercent":null`) {
		t.Errorf("unknown values not null: %s", body)
	}
	if strings.Contains(body, `"models":null`) || strings.Contains(body, `"gpus":null`) {
		t.Errorf("null list in %s", body)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if _, ok := raw["gpus"]; !ok {
		t.Fatal("no gpus")
	}
	if _, ok := raw["programs"]; !ok {
		t.Fatal("no programs")
	}

	// With no cards at all, gpus is an empty list, not null.
	empty := testGPU(clk)
	h2 := empty.Handler(func(net.Addr) bool { return true }, gamesPort)
	r2 := httptest.NewRequest("GET", "http://127.0.0.1:47812/gpu", nil)
	r2.Header.Set(gamesHeader, "1")
	w2 := httptest.NewRecorder()
	h2.ServeHTTP(w2, r2)
	if !strings.Contains(w2.Body.String(), `"gpus":[]`) {
		t.Errorf("empty gpus not []: %s", w2.Body.String())
	}
}

func TestGPUCache(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		return []byte("NVIDIA RTX 4090, 24576, 100, 5\n"), nil
	}
	var dials atomic.Int64
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		dials.Add(1)
		return nil, errors.New("closed")
	}
	first := g.Status(context.Background())
	if len(first.GPUs) != 1 || first.GPUs[0].UsedMB == nil || *first.GPUs[0].UsedMB != 100 {
		t.Fatalf("first %+v", first.GPUs)
	}
	baseDials := dials.Load()
	if baseDials != int64(len(sharedPrograms)) {
		t.Fatalf("dials %d", baseDials)
	}

	// Right away: nothing runs again.
	g.Status(context.Background())
	if got := dials.Load(); got != baseDials {
		t.Fatalf("cached look dialled again: %d", got)
	}

	// After 2 s the changing numbers and programs are read again, but the
	// card's name and memory are still the remembered ones.
	clk.advance(3 * time.Second)
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		return []byte("NVIDIA RTX 4090, 16000, 700, 33\n"), nil
	}
	second := g.Status(context.Background())
	if got := dials.Load(); got != 2*baseDials {
		t.Fatalf("after 3 s dials %d", got)
	}
	card := second.GPUs[0]
	if card.Name != "NVIDIA RTX 4090" || card.MemoryMB != 24576 {
		t.Errorf("static values changed: %+v", card)
	}
	if card.UsedMB == nil || *card.UsedMB != 700 || card.BusyPercent == nil || *card.BusyPercent != 33 {
		t.Errorf("changing values not refreshed: %+v", card)
	}

	// When nvidia-smi fails for a moment, the remembered card stays and the
	// changing values become null.
	clk.advance(3 * time.Second)
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		return nil, errors.New("failed")
	}
	third := g.Status(context.Background())
	if len(third.GPUs) != 1 || third.GPUs[0].Name != "NVIDIA RTX 4090" || third.GPUs[0].MemoryMB != 24576 ||
		third.GPUs[0].UsedMB != nil || third.GPUs[0].BusyPercent != nil {
		t.Errorf("after smi failure: %+v", third.GPUs)
	}

	// After 10 minutes even the name and memory are read again.
	clk.advance(11 * time.Minute)
	regCalls := 0
	g.Registry = func() ([]gpuRegEntry, error) {
		regCalls++
		return []gpuRegEntry{{DriverDesc: "Card From Registry", QwMemory: gpuPtr(uint64(8589934592))}}, nil
	}
	fourth := g.Status(context.Background())
	if regCalls != 1 {
		t.Fatalf("registry calls %d", regCalls)
	}
	if len(fourth.GPUs) != 1 || fourth.GPUs[0].Name != "Card From Registry" || fourth.GPUs[0].MemoryMB != 8192 {
		t.Fatalf("after 10 min: %+v", fourth.GPUs)
	}
}

func TestRegistryCacheAndStaticNames(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	var regCalls atomic.Int64
	g.Registry = func() ([]gpuRegEntry, error) {
		regCalls.Add(1)
		return []gpuRegEntry{{DriverDesc: "Card A", QwMemory: gpuPtr(uint64(25769803776))}}, nil
	}
	var dials atomic.Int64
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		dials.Add(1)
		return nil, errors.New("closed")
	}
	g.Status(context.Background())
	if regCalls.Load() != 1 {
		t.Fatalf("registry calls %d", regCalls.Load())
	}
	clk.advance(3 * time.Second)
	answer := g.Status(context.Background())
	if regCalls.Load() != 1 {
		t.Fatalf("registry re-read within 10 min: %d", regCalls.Load())
	}
	if dials.Load() != 2*int64(len(sharedPrograms)) {
		t.Fatalf("programs not re-probed: %d", dials.Load())
	}
	if len(answer.GPUs) != 1 || answer.GPUs[0].Name != "Card A" || answer.GPUs[0].UsedMB != nil {
		t.Fatalf("cards %+v", answer.GPUs)
	}
	clk.advance(11 * time.Minute)
	g.Status(context.Background())
	if regCalls.Load() != 2 {
		t.Fatalf("registry not re-read after 10 min: %d", regCalls.Load())
	}
}

func TestConcurrentRequestsShareOneLook(t *testing.T) {
	clk := newFakeClock()
	g := testGPU(clk)
	entered := make(chan struct{})
	release := make(chan struct{})
	var runs atomic.Int64
	g.Run = func(ctx context.Context, exe string, args ...string) ([]byte, error) {
		if runs.Add(1) == 1 {
			close(entered)
		}
		select {
		case <-release:
		case <-ctx.Done():
		}
		return []byte("NVIDIA RTX 4090, 24576, 100, 5\n"), nil
	}
	var dials atomic.Int64
	g.Dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		dials.Add(1)
		return nil, errors.New("closed")
	}

	type result struct {
		answer GPUAnswer
		err    error
	}
	results := make(chan result, 5)
	var wg sync.WaitGroup
	first := make(chan struct{})
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		answer := g.Status(ctx)
		results <- result{answer: answer}
		close(first)
	}()
	<-entered
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			results <- result{answer: g.Status(ctx)}
		}()
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()
	<-first
	close(results)
	for r := range results {
		if len(r.answer.GPUs) != 1 || r.answer.GPUs[0].Name != "NVIDIA RTX 4090" {
			t.Errorf("answer %+v", r.answer.GPUs)
		}
	}
	if got := runs.Load(); got != 1 {
		t.Errorf("nvidia-smi ran %d times", got)
	}
	if got := dials.Load(); got != int64(len(sharedPrograms)) {
		t.Errorf("dials %d, want one look", got)
	}
}

func TestGPUThroughHostHandler(t *testing.T) {
	h := hostHandler(&Link{Logf: t.Logf}, func(net.Addr) bool { return true }, gamesPort)
	ask := func(method, header string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "http://127.0.0.1:47812/gpu", nil)
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	if got := ask("GET", "").Code; got != 403 {
		t.Fatalf("missing header through host: %d", got)
	}
	w := ask("GET", "1")
	if w.Code != 200 {
		t.Fatalf("GET /gpu: %d %s", w.Code, w.Body.String())
	}
	var answer GPUAnswer
	if err := json.Unmarshal(w.Body.Bytes(), &answer); err != nil {
		t.Fatal(err)
	}
	if answer.GPUs == nil || len(answer.Programs) != len(sharedPrograms) {
		t.Fatalf("answer %+v", answer)
	}
	if got := ask("POST", "1").Code; got != http.StatusMethodNotAllowed {
		t.Fatalf("POST through host: %d", got)
	}
}
