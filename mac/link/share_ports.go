package main

// The programs on the cloud PC whose local port the private link may carry when
// the owner switched on "Use my PC's graphics card". Nothing else is ever opened:
// a port that is not in this list can't be reached through the link.
type sharedProgram struct {
	ID   string // short name, the same on both sides
	Name string // what the owner reads
	Port int    // where the program listens on the cloud PC, on 127.0.0.1
	// Spare is used on the Mac when Port is taken there, for example by the
	// owner's own Ollama.
	Spare int
	Web   bool // has a page of its own to open in the browser
}

var sharedPrograms = []sharedProgram{
	{ID: "ollama", Name: "Ollama", Port: 11434, Spare: 21434},
	{ID: "lmstudio", Name: "LM Studio", Port: 1234, Spare: 21234},
	{ID: "comfyui", Name: "ComfyUI", Port: 8188, Spare: 28188, Web: true},
	{ID: "webui", Name: "Stable Diffusion WebUI", Port: 7860, Spare: 27860, Web: true},
	{ID: "jupyter", Name: "Jupyter", Port: 8888, Spare: 28888, Web: true},
}
